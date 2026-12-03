import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';

import '../models/models.dart';
import 'auth_service.dart';
import 'settlement.dart';
import 'share_service.dart';
import 'team_repository.dart';
import 'zalo_bot_service.dart';
import 'zalo_vote_sync.dart';

/// Giữ toàn bộ dữ liệu realtime của nhóm và các giá trị tính toán
/// (số dư từng người, quỹ chung, người sắp hết tiền...).
class TeamStore extends ChangeNotifier {
  TeamStore(this.repo, {AuthService? auth}) : auth = auth ?? AuthService.none() {
    _subs = [
      // Đổi trạng thái đăng nhập (mở/khoá quản trị) → vẽ lại giao diện.
      this.auth.changes.listen((_) {
        notifyListeners();
        _processInbox();
      }),
      repo.watchSettings().listen((v) {
        settings = v;
        _loaded.add('settings');
        notifyListeners();
        if (_moneyMarks == null) _watchClosedSessions();
      }, onError: _onError),
      repo.watchPlayers().listen((v) {
        players = v;
        _loaded.add('players');
        notifyListeners();
        if (_moneyMarks == null) _watchClosedSessions();
      }, onError: _onError),
      repo.watchLedger().listen((v) {
        ledger = v;
        _loaded.add('ledger');
        notifyListeners();
        _watchClosedSessions();
      }, onError: _onError),
      repo.watchDrinkTypes().listen((v) {
        drinkTypes = v;
        _loaded.add('drinks');
        notifyListeners();
        _backfillDrinkCodes();
        if (_moneyMarks == null) _watchClosedSessions();
      }, onError: _onError),
      repo.watchSessions().listen((v) {
        sessions = v;
        // Lần sửa đã vào bộ nhớ máy thì bản vừa về đã có nó: thôi áp thêm.
        _dropSentEdits();
        _loaded.add('sessions');
        notifyListeners();
        _processInbox();
        _autoCloseExpiredVotes();
        _backfillSessionCodes();
        _watchClosedSessions();
      }, onError: _onError),
      repo.watchExpenses().listen((v) {
        expenses = v;
        _loaded.add('expenses');
        notifyListeners();
        if (_moneyMarks == null) _watchClosedSessions();
      }, onError: _onError),
      // Hộp thư Zalo do webhook (Cloudflare Worker) ghi vào: xử lý ngay khi có.
      repo.watchZaloInbox().listen((docs) {
        _pendingInbox = docs;
        if (_processingInbox) {
          _inboxDirty = true; // có tin mới trong lúc đang xử lý → xử lý lại sau
        } else {
          _processInbox();
        }
      }, onError: (_) {}),
      // Lần xoá người chơi trên máy này xong: buổi để chờ nó giờ mới kiểm tiền.
      repo.playerDeletesDone.listen((_) => _watchClosedSessions()),
    ];
    // Hạn vote trôi qua mà dữ liệu không đổi → kiểm tra định kỳ để tự chốt.
    // Cũng kiểm lại tiền buổi đã chốt chưa kiểm được lúc mất mạng: có mạng lại
    // mà dữ liệu không đổi thì Firestore không báo gì.
    _deadlineTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _autoCloseExpiredVotes();
      _watchClosedSessions();
    });
  }

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _pendingInbox = [];
  bool _processingInbox = false;
  bool _inboxDirty = false;

  // ------------------------------------------------ tự chốt khi hết hạn vote
  final Set<String> _closing = {};
  Timer? _deadlineTimer;

  /// Buổi đang vote mà đã quá hạn → tự chốt danh sách (lấy người vote "đi",
  /// cắt theo giới hạn nếu có). Chỉ máy quản trị mới ghi được.
  Future<void> _autoCloseExpiredVotes() async {
    if (!isAdmin) return;
    // Tin còn trong hộp thư (vote của người mới, vote webhook chưa ghi được)
    // phải vào buổi TRƯỚC khi chốt, nếu không người đó được bot báo "đã nhận"
    // mà không có tên trong danh sách. Hộp thư xử lý xong sẽ gọi lại hàm này;
    // hộp thư kẹt (mất mạng) thì không chờ quá 30 phút sau hạn vote.
    final inboxBusy = _processingInbox || _pendingInbox.isNotEmpty;
    for (final s in sessions) {
      if (s.status != SessionStatus.voting || !s.voteExpired) continue;
      if (inboxBusy &&
          DateTime.now().isBefore(s.effectiveVoteDeadline.add(const Duration(minutes: 30)))) {
        continue;
      }
      if (_closing.contains(s.id)) continue;
      _closing.add(s.id);
      try {
        // Ưu tiên người vote trước khi phải cắt theo giới hạn (Session.asClosed,
        // cùng phép tính với số dự kiến đã hiện trong lúc vote). Chốt trên bản
        // MỚI NHẤT ở máy chủ: chốt từ bản chụp thì người vừa vote "đi" ngay
        // trước lúc chốt không có tên. Máy khác đã chốt rồi thì thôi.
        // Kiểm lại hạn vote trên bản mới nhất: lần gia hạn vừa lưu (ở máy này,
        // còn xếp hàng trước, hay ở máy khác) thì không chốt. Chỉ đọc được bản
        // trong máy (mất mạng) thì chưa chốt: danh sách vote có thể thiếu vote
        // Zalo vừa về máy chủ, chốt lúc đó là cắt mất người đã được bot báo đi.
        final closed = await repo.editSessionFresh(
            s.id,
            (fresh) => fresh.status == SessionStatus.voting && fresh.voteExpired
                ? fresh.asClosed()
                : null,
            serverOnly: true);
        if (closed == null) continue;
        lastZaloInboxSummary = 'Đã tự chốt "${s.title.isEmpty ? 'buổi chơi' : s.title}" khi hết hạn vote';
        notifyListeners();
        // Báo kết quả lên nhóm. Có webhook thì cron của webhook tự báo (và nhắc bỏ
        // ghim); chỉ gửi từ app khi không có webhook, và chỉ khi vote đã gửi qua bot.
        final st = settings;
        if (!st.zaloWebhookMode && st.hasZaloBot && st.zaloGroupId.isNotEmpty &&
            s.zaloVoteMessageId.isNotEmpty) {
          try {
            // Báo theo danh sách đã chốt thật (bản trên máy chủ), không theo bản
            // chụp lúc bắt đầu chốt.
            await ZaloBotService.forTeam(st, repo.teamId)
                .sendMessage(st.zaloGroupId, ShareService.voteResultText(this, closed));
            await repo.markVoteAnnounced(s.id, seats: closed.seatsTaken);
          } catch (_) {
            // Không gửi được thì thôi, danh sách đã chốt.
          }
        }
      } catch (_) {
        // Thử lại ở lần kiểm tra sau.
      } finally {
        _closing.remove(s.id);
        // Bản vừa chốt về máy trong lúc đang chốt thì chưa được kiểm tiền.
        _watchClosedSessions();
      }
    }
  }
  String? lastZaloInboxSummary;

  // ------------------------------------- buổi đã chốt lệch tiền: tính lại
  /// Dấu tiền ([_moneyMark]) của từng buổi đã chốt ở lần kiểm gần nhất; null =
  /// chưa đọc xong lần đầu.
  Map<String, String>? _moneyMarks;
  final Set<String> _repairing = {};
  final Map<String, int> _repairs = {};

  /// Buổi mà lần sửa gần nhất hỏng (máy chủ từ chối, lỗi mạng).
  final Set<String> _repairFailed = {};

  /// Buổi đã chốt từng nhắc tới người chơi máy này đang xoá: để chính lần xoá gỡ
  /// họ ra và tính lại, lần xoá xong mới kiểm.
  final Set<String> _heldForDelete = {};

  /// Số lần sửa liền nhau tối đa của máy này cho một buổi mà buổi không khớp lại.
  static const _maxRepairs = 3;

  /// Buổi đã chốt vừa đổi về tiền (danh sách, nước, tiền đã lưu...) hay đổi
  /// dòng sổ quỹ mà hai bên không khớp nhau, hoặc còn nhắc tới người chơi đã bị
  /// xoá → nhờ [TeamRepository.repairClosedSession] kiểm lại trên máy chủ và
  /// tính lại. Chỉ máy quản trị (người thường không ghi được).
  ///
  /// Hai máy quản trị cùng lưu một buổi, lệnh của một máy tới máy chủ muộn
  /// (sóng yếu ở sân) thì buổi lệch mà không ai hay: nước không bị trừ tiền,
  /// Tổng kết khác số dư, người không có tên vẫn bị trừ tiền sân.
  ///
  /// Lần đọc đầu chỉ làm mốc: buổi cũ (bản app cũ ghi) không bị tính lại ngầm,
  /// chỉ buổi đổi trong lúc app chạy mới được kiểm. Máy mở app thường đọc bản
  /// trong máy trước, bản mới trên máy chủ về sau là một lần đổi, nên lệnh muộn
  /// tới lúc không ai mở app vẫn được kiểm ở lần mở sau.
  ///
  /// Buổi còn lần sửa chưa lưu xong trên máy này, đang tự chốt, đang được sửa
  /// hay nhắc tới người chơi máy này đang xoá (tới khi lần xoá xong) thì chưa
  /// kiểm (chưa coi là đã kiểm): lệnh của máy kia tới đúng lúc đó vẫn được kiểm
  /// khi xong. Sổ quỹ và buổi về máy không cùng lúc nên có lúc lệch chốc lát:
  /// lần kiểm trên máy chủ thấy khớp thì không ghi gì, chỉ tốn vài lần đọc (không
  /// xếp hàng, lần bấm của người dùng không phải chờ). Chưa kiểm được trên máy
  /// chủ (mất mạng...) thì kiểm lại ở lần cập nhật sau hay ở lượt kiểm mỗi phút.
  ///
  /// Sửa rồi mà buổi vẫn không khớp lại (máy chủ từ chối...) thì mỗi buổi chỉ
  /// sửa liền tối đa [_maxRepairs] lần, không sửa mãi. Buổi khớp lại thì đếm lại
  /// từ đầu, kể cả khi máy chỉ thấy khớp lúc còn đang lưu lần bấm của chính máy
  /// này: một tối hai máy cùng ghi nước có thể lệch nhiều lần, lần nào cũng phải
  /// được sửa.
  void _watchClosedSessions() {
    if (_disposed || !isReady) return;
    final rowsOf = <String, List<LedgerEntry>>{};
    for (final e in ledger) {
      final ref = e.refId;
      if (ref != null) (rowsOf[ref] ??= []).add(e);
    }
    final marks = <String, String>{
      for (final s in sessions)
        if (s.status == SessionStatus.closed) s.id: _moneyMark(s, rowsOf[s.id] ?? const []),
    };
    final checked = _moneyMarks;
    if (checked == null || !isAdmin) {
      _moneyMarks = marks;
      return;
    }
    checked.removeWhere((id, _) => !marks.containsKey(id));
    if (!repo.isDeletingAnyPlayer) _heldForDelete.clear();
    final known = {for (final p in players) p.id};
    for (final s in sessions) {
      final mark = marks[s.id];
      if (mark == null) continue;
      final mentioned = Settlement.playersMentioned(s);
      // Buổi nhắc tới người máy này đang xoá: dòng sổ quỹ của họ đã xoá, bước gỡ
      // họ khỏi buổi còn xếp hàng. Để yên tới khi lần xoá xong, kể cả lúc bước đó
      // đã ghi (buổi và sổ quỹ về máy không cùng lúc): kiểm lúc này chỉ đọc thừa,
      // làm chậm chính lần xoá.
      if (mentioned.any(repo.isDeletingPlayer)) _heldForDelete.add(s.id);
      if (checked[s.id] == mark) continue;
      if (_closing.contains(s.id) || _repairing.contains(s.id) || _heldForDelete.contains(s.id)) {
        continue;
      }
      bool matches() =>
          mentioned.every(known.contains) &&
          Settlement.closedSessionMatches(session: s, rows: rowsOf[s.id] ?? const []);
      if (_pendingEdits.containsKey(s.id) || _unsavedEdits.containsKey(s.id)) {
        // Chỉ đang bận vì lần sửa của chính máy này: chưa kiểm (xong mới kiểm),
        // nhưng buổi đã khớp thì vẫn đếm lại số lần sửa từ đầu. Người ở sân bấm
        // tiếp trước khi lần sửa ngầm xong thì máy chỉ thấy buổi khớp lúc đang
        // bận: không đếm lại thì sau 3 lần lệch là thôi sửa, chai nước ghi ở lần
        // lệch cuối tối đó không bị trừ tiền. Mỗi lần đếm lại cần một lần bấm thật.
        if (!_repairFailed.contains(s.id) && matches()) _repairs.remove(s.id);
        continue;
      }
      checked[s.id] = mark;
      if (matches()) {
        // Trừ khi lần sửa gần nhất hỏng: lệnh bị máy chủ từ chối vẫn trông khớp
        // trong máy tới lúc bị trả lại, đếm lại từ đầu lúc đó là sửa mãi.
        if (!_repairFailed.contains(s.id)) _repairs.remove(s.id);
        continue;
      }
      unawaited(_repair(s.id, mark));
    }
  }

  /// Nhờ máy chủ kiểm lại và sửa buổi [id] ([mark]: dấu tiền lúc thấy lệch).
  Future<void> _repair(String id, String mark) async {
    if ((_repairs[id] ?? 0) >= _maxRepairs) return;
    _repairing.add(id);
    var retry = false;
    try {
      switch (await repo.repairClosedSession(id)) {
        case RepairResult.wrote:
          _repairs[id] = (_repairs[id] ?? 0) + 1;
          _repairFailed.remove(id);
        case RepairResult.consistent:
          // Trên máy chủ đã khớp (lệch chốc lát, hay máy khác vừa sửa): không
          // tính là một lần sửa.
          _repairFailed.remove(id);
        case RepairResult.skipped:
          retry = true;
      }
    } catch (_) {
      // Mạng hỏng, máy chủ từ chối...: lần đổi sau của buổi sẽ kiểm lại.
      _repairs[id] = (_repairs[id] ?? 0) + 1;
      _repairFailed.add(id);
    } finally {
      _repairing.remove(id);
      // Bản về máy trong lúc đang sửa chưa được kiểm.
      _watchClosedSessions();
      // Chưa kiểm được (chỉ đọc được bản trong máy...): bỏ dấu đã kiểm để lần
      // cập nhật sau, hay lượt kiểm mỗi phút, kiểm lại. Không kiểm lại ngay: mất
      // mạng thì kiểm mãi không xong.
      if (retry && _moneyMarks?[id] == mark) _moneyMarks?.remove(id);
    }
  }

  /// Những gì quyết định tiền của buổi đã chốt [s] (danh sách, người đính kèm,
  /// khách, tiền sân, nước, giá nước, người được nhắc tới, tiền đã lưu) cùng các
  /// dòng sổ quỹ của nó [rows] (mã, loại, người, số tiền; không tính ngày, ghi
  /// chú), gộp thành một chuỗi: khác chuỗi lần trước là buổi vừa đổi về tiền.
  static String _moneyMark(Session s, List<LedgerEntry> rows) {
    String sorted(Map<String, Object?> m) =>
        [for (final k in m.keys.toList()..sort()) '$k=${m[k]}'].join(',');
    final st = s.settlement;
    return [
      s.playerIds.join(','),
      sorted(s.companions),
      '${s.guestCount}/${s.courtFee}',
      sorted({for (final e in s.drinks.entries) e.key: '(${sorted(e.value)})'}),
      sorted(s.drinkPrices),
      (Settlement.playersMentioned(s).toList()..sort()).join(','),
      '${st.participants}/${st.perHead}/${st.guestCash}/${st.commonUsed}',
      sorted(st.courtPerPlayer),
      sorted(st.drinkPerPlayer),
      ([for (final e in rows) '${e.id}:${e.type.key}:${e.playerId}:${e.amount}']..sort())
          .join(','),
    ].join('|');
  }

  /// Biến các tin trong zaloInbox thành vote rồi xoá khỏi hộp thư.
  Future<void> _processInbox() async {
    if (_processingInbox || _pendingInbox.isEmpty) return;
    // Cần đủ dữ liệu (người chơi, buổi chơi) mới khớp được.
    if (!_loaded.contains('players') || !_loaded.contains('sessions') ||
        !_loaded.contains('settings')) {
      return;
    }
    // Xử lý hộp thư ghi vào players/sessions/settings → chỉ máy đang ở chế độ
    // quản trị mới làm (rules từ chối người thường). Tin vẫn nằm chờ trong hộp thư.
    if (!isAdmin) return;
    _processingInbox = true;
    try {
      final docs = _pendingInbox;
      final updates = <ZaloUpdate>[];
      for (final d in docs) {
        final u = ZaloUpdate.fromInboxDoc(d.id, d.data());
        if (u != null) updates.add(u);
      }
      if (updates.isNotEmpty) {
        final r = await ZaloVoteSync.apply(this, updates);
        if (r.appliedNames.isNotEmpty) {
          lastZaloInboxSummary = 'Đã nhận vote từ Zalo: ${r.appliedNames.join(', ')}'
              '${r.createdNames.isNotEmpty ? ' · tự thêm: ${r.createdNames.join(', ')}' : ''}';
        }
      }
      // Tin đã xử lý (kể cả tin bị bỏ qua vì chưa có buổi / gửi trước khi tạo buổi) → xoá.
      _pendingInbox = [];
      await repo.deleteZaloInbox(docs.map((d) => d.id));
      notifyListeners();
    } catch (_) {
      // Lỗi mạng: tin vẫn còn trong hộp thư, lần sau xử lý lại.
    } finally {
      _processingInbox = false;
      if (_inboxDirty) {
        _inboxDirty = false;
        _processInbox();
      } else {
        // Buổi hết hạn vote có thể đang chờ hộp thư xử lý xong mới chốt.
        _autoCloseExpiredVotes();
      }
    }
  }

  final TeamRepository repo;
  final AuthService auth;
  late final List<StreamSubscription> _subs;
  final Set<String> _loaded = {};

  /// Đang ở chế độ quản trị (được sửa dữ liệu) hay chỉ xem/vote.
  bool get isAdmin => auth.isAdminOf(settings.adminUid);

  TeamSettings settings = const TeamSettings(id: '', name: 'Team Pickleball');
  List<Player> players = [];
  List<LedgerEntry> ledger = [];
  List<DrinkType> drinkTypes = [];
  List<Session> sessions = [];
  List<Expense> expenses = [];
  Object? error;

  bool get isReady => _loaded.length >= 6;

  void _onError(Object e) {
    error = e;
    notifyListeners();
  }

  // -------------------------------------------------------------- derived
  List<Player> get activePlayers => players.where((p) => p.active).toList();

  Player? playerById(String id) {
    for (final p in players) {
      if (p.id == id) return p;
    }
    return null;
  }

  String playerName(String id) {
    // Người đính kèm: "<hostId>#n" → "Tên host đính kèm n".
    if (Session.isCompanionId(id)) {
      final host = playerById(Session.hostOf(id))?.name ?? '(đã xoá)';
      return '$host đính kèm ${Session.companionIndex(id)}';
    }
    return playerById(id)?.name ?? '(đã xoá)';
  }

  DrinkType? drinkTypeById(String id) {
    for (final d in drinkTypes) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// Số dư từng người (tính từ sổ quỹ).
  Map<String, int> get balances {
    final m = <String, int>{for (final p in players) p.id: 0};
    for (final e in ledger) {
      if (e.playerId == null) continue;
      m[e.playerId!] = (m[e.playerId!] ?? 0) + e.amount;
    }
    return m;
  }

  int balanceOf(String playerId) => balances[playerId] ?? 0;

  /// Số dư của một người SAU buổi [s] (xem [Settlement.balanceAfter]).
  int balanceAfter(Session s, String playerId) {
    if (_isUnsavedClosedView(s)) {
      final st = settlementOf(s);
      final others = ledger
          .where((e) => e.playerId == playerId && e.refId != s.id)
          .fold(0, (a, e) => a + e.amount);
      return others - (st.courtPerPlayer[playerId] ?? 0) - (st.drinkPerPlayer[playerId] ?? 0);
    }
    return s.status == SessionStatus.closed
        ? balanceOf(playerId)
        : Settlement.balanceAfter(
            session: s, playerId: playerId, sessions: sessions, ledger: ledger);
  }

  /// Số dư quỹ chung.
  int get commonFund =>
      ledger.where((e) => e.isCommonFund).fold(0, (a, e) => a + e.amount);

  /// Quỹ chung nếu bỏ qua các dòng thuộc một buổi / chi phí (để tính lại).
  int commonFundExcluding(String refId) => ledger
      .where((e) => e.isCommonFund && e.refId != refId)
      .fold(0, (a, e) => a + e.amount);

  /// Quỹ chung dành cho buổi [s] (xem [Settlement.commonFundFor]).
  int commonFundFor(Session s) =>
      Settlement.commonFundFor(session: s, sessions: sessions, ledger: ledger);

  /// [s] là bản [sessionView] của một buổi ĐÃ CHỐT còn lần sửa chưa ghi xong:
  /// tiền lưu trong buổi và sổ quỹ là của trước lần sửa, phải tính lại (cùng
  /// phép tính với lúc lưu), không thì màn hình / tin gửi nhóm lẫn danh sách
  /// mới với tiền cũ.
  bool _isUnsavedClosedView(Session s) =>
      s.status == SessionStatus.closed &&
      (_pendingEdits[s.id]?.any((e) => e.settles) ?? false) &&
      !identical(sessions.where((x) => x.id == s.id).firstOrNull, s);

  /// Tiền của một buổi để hiển thị: đã chốt thì đúng số đã trừ vào quỹ, đang
  /// vote thì số dự kiến theo danh sách hiện tại ([Settlement.estimate]).
  SessionSettlement settlementOf(Session s) => _isUnsavedClosedView(s)
      ? Settlement.computeSession(
          session: s.pruneCompanionDrinks(), commonFundAvailable: commonFundExcluding(s.id))
      : Settlement.estimate(session: s, sessions: sessions, ledger: ledger);

  /// Tổng quỹ cá nhân của mọi người.
  int get totalPlayerBalance =>
      balances.values.fold(0, (a, b) => a + b);

  /// Người sắp hết tiền (< ngưỡng cảnh báo).
  List<Player> get lowBalancePlayers {
    final b = balances;
    final list = activePlayers
        .where((p) => (b[p.id] ?? 0) < settings.lowBalanceThreshold)
        .toList()
      ..sort((x, y) => (b[x.id] ?? 0).compareTo(b[y.id] ?? 0));
    return list;
  }

  List<LedgerEntry> ledgerOf(String playerId) =>
      ledger.where((e) => e.playerId == playerId).toList();

  List<LedgerEntry> get commonFundLedger =>
      ledger.where((e) => e.isCommonFund).toList();

  /// Mã ngắn kế tiếp cho loại nước mới (N1, N2...).
  int get nextDrinkCode =>
      drinkTypes.fold<int>(0, (m, d) => d.code > m ? d.code : m) + 1;

  /// Mã ngắn kế tiếp cho buổi mới (xem [Session.nextCode]).
  int get nextSessionCode => Session.nextCode(sessions);

  /// Mã cho buổi được mở lại vote (xem [Session.codeForReopen]).
  int codeForReopen(Session s) => Session.codeForReopen(sessions, s);

  bool _backfillingSessionCodes = false;

  /// Gán mã ngắn cho các buổi còn mở vote mà chưa có mã hoặc trùng mã với
  /// buổi khác (chỉ máy quản trị ghi được; quy tắc ở [Session.codeFixes]).
  /// Thiếu mã thì vote trống vẫn áp cho buổi gần nhất, nhưng không nhắn được
  /// đúng buổi khi nhiều buổi cùng mở.
  Future<void> _backfillSessionCodes() async {
    if (_backfillingSessionCodes || !isAdmin) return;
    final fixes = Session.codeFixes(sessions);
    if (fixes.isEmpty) return;
    _backfillingSessionCodes = true;
    try {
      for (final e in fixes.entries) {
        await repo.updateSessionFields(e.key, {'code': e.value});
      }
    } catch (_) {
      // Lần cập nhật sau sẽ thử lại.
    } finally {
      _backfillingSessionCodes = false;
    }
  }

  bool _backfillingCodes = false;

  /// Gán mã ngắn cho các loại nước cũ chưa có mã (chỉ máy quản trị ghi được).
  Future<void> _backfillDrinkCodes() async {
    if (_backfillingCodes || !isAdmin) return;
    final missing = drinkTypes.where((d) => d.code <= 0).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (missing.isEmpty) return;
    _backfillingCodes = true;
    try {
      var next = nextDrinkCode;
      for (final d in missing) {
        await repo.updateDrinkType(d, code: next++);
      }
    } catch (_) {
      // Lần cập nhật sau sẽ thử lại.
    } finally {
      _backfillingCodes = false;
    }
  }

  // ------------------------------------------------- sửa buổi: hiện ngay
  final Map<String, List<_PendingEdit>> _pendingEdits = {};
  final Map<String, int> _unsavedEdits = {};
  bool _disposed = false;

  /// Buổi [id] như đang hiện trên màn: bản trong Firestore cộng các lần sửa
  /// bấm rồi mà chưa ghi vào bộ nhớ máy (lưu phải đọc máy chủ vài lượt, mạng
  /// yếu mất vài giây). Giữ ở đây chứ không ở từng màn: rời màn rồi mở lại
  /// trong lúc đang lưu vẫn thấy đúng những gì vừa bấm, không tưởng mất mà
  /// nhập lại thành hai lần. Tính lại mỗi lần đọc nên vote từ máy khác vẫn
  /// hiện ngay, không bị một bản chụp cũ che mất.
  Session? sessionView(String id) {
    final live = sessions.where((s) => s.id == id).firstOrNull;
    final edits = _pendingEdits[id];
    if (live == null || edits == null) return live;
    var view = live;
    for (final e in edits) {
      view = e.update(view) ?? view;
    }
    return view;
  }

  /// Còn lần sửa buổi [id] chưa được máy chủ xác nhận (mất mạng thì tới khi có
  /// mạng lại; lần sửa đã nằm trong bộ nhớ máy, không mất).
  bool isSavingSession(String id) => _unsavedEdits.containsKey(id);

  /// Còn lần sửa buổi [id] chưa gửi đi (chưa vào bộ nhớ máy): mạng yếu, hàng
  /// đợi còn đọc dữ liệu. Tắt app lúc này là mất lần sửa đó, nên chưa được báo
  /// "đã lưu trên máy".
  bool hasUnsentEdits(String id) => _pendingEdits[id]?.any((e) => !e.sent) ?? false;

  /// Xong khi mọi lần sửa buổi [id] đang có đã gửi đi (đã vào bộ nhớ máy) hoặc
  /// đã bị bỏ (lỗi, buổi không còn).
  Future<void> editsSent(String id) {
    if (!hasUnsentEdits(id)) return Future<void>.value();
    return (_sentWaiters[id] ??= Completer<void>()).future;
  }

  final Map<String, Completer<void>> _sentWaiters = {};

  void _wakeSentWaiters() {
    _sentWaiters.removeWhere((id, waiter) {
      if (hasUnsentEdits(id)) return false;
      waiter.complete();
      return true;
    });
  }

  /// Sửa buổi [id]: hiện ngay ở [sessionView], còn lưu thì áp [update] lên
  /// bản MỚI NHẤT ở máy chủ, lần lượt theo thứ tự bấm
  /// ([TeamRepository.editSessionFresh]). Không phụ thuộc màn hình: rời màn
  /// thì lần sửa vẫn lưu tiếp.
  ///
  /// Xong khi máy chủ xác nhận: true = đã lưu; false = buổi không còn hoặc
  /// [update] trả null. Lưu hỏng thì ném lỗi (vd. [SessionChangedElsewhere])
  /// và chỉ bỏ đúng lần sửa đó khỏi màn, các lần khác đang chờ vẫn hiện.
  ///
  /// [settle] = false cho lần sửa không đụng tới tiền (tin Zalo chờ gán): không
  /// tính lại tiền buổi ([TeamRepository.editSessionFieldsFresh]).
  Future<bool> editSession(String id, Session? Function(Session latest) update,
      {bool keepRemoteVotes = true, bool settle = true}) async {
    final edit = _PendingEdit(update, settles: settle);
    (_pendingEdits[id] ??= []).add(edit);
    _unsavedEdits[id] = (_unsavedEdits[id] ?? 0) + 1;
    notifyListeners();
    void sent() {
      edit.sent = true;
      _wakeSentWaiters();
    }

    try {
      final out = settle
          ? await repo.editSessionFresh(id, update, keepRemoteVotes: keepRemoteVotes, onSent: sent)
          : await repo.editSessionFieldsFresh(id, update, onSent: sent);
      return out != null;
    } finally {
      final edits = _pendingEdits[id];
      if (edits != null && edits.remove(edit) && edits.isEmpty) _pendingEdits.remove(id);
      _wakeSentWaiters();
      final left = (_unsavedEdits[id] ?? 1) - 1;
      if (left > 0) {
        _unsavedEdits[id] = left;
      } else {
        _unsavedEdits.remove(id);
      }
      if (!_disposed) notifyListeners();
      // Lệnh của máy khác tới trong lúc lần sửa này chờ máy chủ: giờ mới kiểm
      // buổi (lần sửa này có thể đã tính trên bản cũ).
      _watchClosedSessions();
    }
  }

  void _dropSentEdits() {
    _pendingEdits.removeWhere((_, edits) {
      edits.removeWhere((e) => e.sent);
      return edits.isEmpty;
    });
  }

  /// Giá nước mặc định cho một ngày (theo lần sửa gần nhất trước ngày đó).
  Map<String, int> defaultDrinkPrices(DateTime day) => {
        for (final d in drinkTypes.where((d) => d.active))
          d.id: d.priceOn(day),
      };

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _deadlineTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

/// Một lần sửa buổi đang chờ lưu (xem [TeamStore.editSession]).
class _PendingEdit {
  _PendingEdit(this.update, {this.settles = true});
  final Session? Function(Session latest) update;

  /// Lần sửa có tính lại tiền không (bỏ qua tin Zalo thì không).
  final bool settles;

  /// Đã gửi lệnh ghi: lần cập nhật buổi kế tiếp từ Firestore đã có nó.
  bool sent = false;
}

/// Cung cấp [TeamStore] cho cây widget.
class TeamScope extends InheritedNotifier<TeamStore> {
  const TeamScope({super.key, required TeamStore store, required super.child})
      : super(notifier: store);

  static TeamStore of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<TeamScope>();
    assert(scope != null, 'TeamScope không có trong cây widget');
    return scope!.notifier!;
  }
}
