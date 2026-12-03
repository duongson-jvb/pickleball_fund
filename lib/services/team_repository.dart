import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;

import '../models/models.dart';
import 'settlement.dart';

/// Buổi chơi vừa được chốt / mở lại ở máy khác trong lúc màn hình này còn cầm
/// bản cũ. Lưu đè lúc đó sẽ mở lại (hoặc chốt) buổi ngoài ý muốn và làm sai sổ
/// quỹ, nên dừng lại để người dùng xem lại.
class SessionChangedElsewhere implements Exception {
  const SessionChangedElsewhere();

  @override
  String toString() =>
      'Buổi vừa được chốt hoặc mở lại ở máy khác. Màn hình đã cập nhật, kiểm tra rồi làm lại nếu cần.';
}

/// Một lệnh ghi đã gửi: [applied] xong khi lệnh đã vào bộ nhớ máy, [acked]
/// xong khi máy chủ xác nhận (mất mạng là chờ mãi).
typedef SentWrite = ({Future<void> applied, Future<void> acked});

/// Buổi bị xoá (ở máy khác) giữa lúc đọc và lúc ghi một lần sửa.
class _SessionGone implements Exception {
  const _SessionGone();
}

/// Kết quả một lần kiểm lại buổi đã chốt ([TeamRepository.repairClosedSession]).
enum RepairResult {
  /// Buổi lệch, đã tính lại; máy chủ đã nhận.
  wrote,

  /// Trên máy chủ không có gì phải sửa: buổi khớp, không còn, hay không còn chốt.
  consistent,

  /// Chưa kiểm được: chỉ đọc được bản trong máy (mất mạng), máy này đang xoá một
  /// người buổi còn nhắc tới, buổi vừa được mở lại / bị xoá / được lưu lại ở máy
  /// khác giữa chừng. Phải kiểm lại sau.
  skipped,
}

/// Một lần kiểm buổi đã chốt trên máy chủ: [done] khác null là thôi, không sửa
/// (xem [RepairResult]); còn không thì [session] lệch, phải gỡ những người [gone]
/// (đã bị xoá) rồi tính lại. [stored]: dữ liệu của [session] đúng như đọc từ máy
/// chủ.
typedef _ClosedCheck = ({
  RepairResult? done,
  Session? session,
  Map<String, dynamic>? stored,
  List<String> gone,
});

/// Những gì một lần lưu buổi phải ghi: chỉ các mục (trường, từng vote / mốc
/// vote / người đính kèm / chai nước của từng người...) mà lần sửa này đổi so
/// với bản nó đã đọc ([base] → [updated]), bỏ các mục bản mới nhất trên máy
/// chủ ([latest]) đã có đúng giá trị đó.
///
/// Ghi đè cả tài liệu bằng bản đã đọc từ trước sẽ xoá mất những gì máy khác /
/// webhook / chính máy này ghi vào buổi trong lúc chờ: vote Zalo bot đã xác
/// nhận "ĐI", tin chờ vừa bỏ qua, mã tin vote... nhất là khi lần sửa làm lúc
/// mất mạng, tới lúc có mạng mới lên máy chủ.
///
/// Mục lồng ghi và xoá từng mục lá (`drinks.<người>.<loại nước>`), kể cả khi
/// cả nhóm mới có hay vừa hết: Firestore THAY cả nhóm khi ghi một nhóm, nên
/// ghi `drinks.<người> = {...}` là xoá chai máy khác vừa ghi cho người đó.
/// Khoá của mục lồng là [FieldPath] (id người chơi có thể chứa ký tự đặc
/// biệt); mục bị bỏ là [FieldValue.delete]. Danh sách (playerIds, zaloPending)
/// ghi cả danh sách.
///
/// Tiền ([Session.settlement]): buổi đang vote không ghi (chỉ buổi đã chốt mới
/// dùng số lưu sẵn, đang vote thì luôn tính lại). Buổi đã chốt thì ghi trạng
/// thái và ghi lại CẢ phần tiền bằng [updated]: cùng lần ghi này các dòng sổ
/// quỹ được ghi lại theo đúng số đó, buổi và sổ quỹ phải khớp nhau kể cả khi
/// máy khác vừa chốt / mở lại / sửa buổi. Không ghi từng mục khác bản đã đọc:
/// lệnh tới máy chủ muộn (sóng yếu ở sân) sẽ bỏ qua các mục trùng bản cũ của
/// máy này mà giữ số máy kia vừa ghi, Tổng kết hiện tiền sân khác số đã trừ
/// vào số dư. Tiền là số tính ra từ buổi, ghi cả phần không làm mất gì của máy
/// khác (buổi còn lệch thì máy quản trị tính lại, xem `repairClosedSession`).
/// [settle] = false (lần sửa không tính lại tiền, xem `editSessionFieldsFresh`):
/// không ghi tiền, trạng thái.
@visibleForTesting
Map<Object, Object?> sessionChanges(Session base, Session updated,
    {Session? latest, bool settle = true}) {
  final out = <Object, Object?>{};
  final latestMap = latest?.toMap();
  void add(List<String> path, Object? value) {
    if (latestMap != null) {
      final (found, current) = _valueAt(latestMap, path);
      if (value is FieldValue ? !found : found && _same(current, value)) return;
    }
    // Trường cấp ngoài cùng (tên không có dấu chấm) ghi bằng tên; mục lồng
    // bên trong ghi bằng FieldPath.
    out[path.length == 1 ? path.first : FieldPath(path)] = value;
  }

  void diff(List<String> path, Object? before, Object? after) {
    if (identical(after, _absent)) {
      if (before is Map) {
        for (final e in before.entries) {
          diff([...path, '${e.key}'], e.value, _absent);
        }
      } else if (!identical(before, _absent)) {
        add(path, FieldValue.delete());
      }
      return;
    }
    if (after is Map && (before is Map || identical(before, _absent) || before == null)) {
      final old = before is Map ? before : const <Object?, Object?>{};
      for (final e in after.entries) {
        diff([...path, '${e.key}'], old.containsKey(e.key) ? old[e.key] : _absent, e.value);
      }
      for (final e in old.entries) {
        if (!after.containsKey(e.key)) diff([...path, '${e.key}'], e.value, _absent);
      }
      return;
    }
    if (identical(before, _absent) || !_same(before, after)) add(path, after);
  }

  final before = base.toMap()..remove('settlement');
  final after = updated.toMap()..remove('settlement');
  diff(const [], before, after);
  if (settle && updated.status == SessionStatus.closed) {
    out['status'] = SessionStatus.closed.name;
    out['settlement'] = updated.settlement.toMap();
  }
  return out;
}

/// Mục không có (khác mục có giá trị null).
const Object _absent = _Absent();

class _Absent {
  const _Absent();
}

/// Giá trị ở [path] trong [map]: (có mục đó không, giá trị).
(bool, Object?) _valueAt(Map<String, dynamic> map, List<String> path) {
  Object? node = map;
  for (final key in path) {
    if (node is! Map || !node.containsKey(key)) return (false, null);
    node = node[key];
  }
  return (true, node);
}

bool _same(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.entries.every((e) => b.containsKey(e.key) && _same(e.value, b[e.key]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Truy cập Firestore cho một nhóm: teams/{teamId}/...
class TeamRepository {
  TeamRepository(this.teamId, {FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  final String teamId;
  final FirebaseFirestore _db;

  /// Hàng đợi tính tiền: MỌI lần tính tiền (buổi chơi lẫn chi phí) chạy tuần
  /// tự với nhau, không chỉ riêng từng buổi. Lý do: tất cả đều tiêu chung một
  /// số dư quỹ chung, nếu chạy song song thì hai bên cùng thấy số dư cũ và
  /// quỹ chung bị trừ hai lần (có thể âm).
  Future<void> _settleQueue = Future<void>.value();

  /// Gửi một lệnh ghi. Firestore ghi ngay vào bộ nhớ máy (mọi lần đọc sau đều
  /// thấy nó, kể cả lúc mất mạng), còn Future của commit() chỉ xong khi máy
  /// chủ xác nhận: mất mạng là chờ mãi.
  ///
  /// [SentWrite.applied]: chờ máy chủ xác nhận nhưng không quá [_localApplyWait].
  /// Trên iOS / web lệnh đọc gửi sau luôn thấy lệnh ghi gửi trước; bản Android
  /// của plugin chạy mỗi lệnh trên một luồng riêng nên lệnh đọc có thể tới
  /// trước, chờ một chút là chắc chắn lệnh ghi đã vào bộ nhớ máy.
  ///
  /// Test thay hàm này: Firestore giả ghi từng lệnh qua nhiều nhịp nên phải
  /// chờ nó ghi xong; giả mất mạng thì cho [SentWrite.acked] chưa xong.
  @visibleForTesting
  SentWrite Function(WriteBatch batch) sendBatch = (batch) {
    final acked = batch.commit();
    final applied = _readsFollowWrites
        ? Future<void>.value()
        : Future.any<void>([
            acked.then<void>((_) {}, onError: (Object _) {}),
            Future<void>.delayed(_localApplyWait),
          ]);
    return (applied: applied, acked: acked);
  };

  static const _localApplyWait = Duration(seconds: 1);

  /// iOS / web: plugin chuyển lệnh cho Firestore đúng thứ tự gửi, lệnh đọc gửi
  /// sau luôn thấy lệnh ghi gửi trước, không cần chờ. Chờ 1 giây mỗi lệnh thì
  /// lúc mất mạng bấm liền 10 lần mất 10 giây mới vào hết bộ nhớ máy.
  static bool get _readsFollowWrites =>
      kIsWeb || defaultTargetPlatform != TargetPlatform.android;

  /// Chạy [job] (đọc, tính rồi gửi lệnh ghi) sau mọi việc đã xếp trước nó.
  ///
  /// Việc sau bắt đầu khi lệnh ghi của việc trước đã vào bộ nhớ máy
  /// ([SentWrite.applied]), KHÔNG chờ tới khi máy chủ xác nhận. Chờ thì lúc mất
  /// mạng cả hàng đợi đứng yên: các lần sửa sau không vào được cả bộ nhớ máy,
  /// tắt app là mất, mở lại màn không thấy nên nhập lại thành hai lần. Việc
  /// sau vẫn tính đúng trên kết quả việc trước vì Firestore đọc ra đã gồm cả
  /// lệnh đang chờ gửi.
  ///
  /// Future trả về xong khi máy chủ xác nhận lệnh ghi, hoặc báo lỗi.
  Future<void> _chained(Future<SentWrite?> Function() job) => _enqueue(job).acked;

  /// Như [_chained], trả thêm mốc lệnh ghi của [job] đã vào bộ nhớ máy
  /// (`applied`, hoặc [job] không ghi gì): việc nào cần đọc thấy kết quả của
  /// [job] mà không được đứng chờ máy chủ thì chờ mốc này. Cả hai báo lỗi nếu
  /// [job] hỏng.
  SentWrite _enqueue(Future<SentWrite?> Function() job) {
    final applied = Completer<void>();
    final acked = Completer<void>();
    void fail(Object e, StackTrace st) {
      if (!acked.isCompleted) acked.completeError(e, st);
      if (!applied.isCompleted) applied.completeError(e, st);
    }

    _settleQueue = _settleQueue.then((_) async {
      try {
        final sent = await job();
        if (sent == null) {
          acked.complete();
          applied.complete();
          return;
        }
        sent.acked.then((_) {
          if (!acked.isCompleted) acked.complete();
        }, onError: fail);
        await sent.applied;
        if (!applied.isCompleted) applied.complete();
      } catch (e, st) {
        fail(e, st);
      }
    });
    // Lỗi tới cả hai mốc; người gọi chỉ chờ máy chủ nhận ([acked]) thì lỗi ở
    // mốc vào máy không được thành lỗi "không ai bắt" (báo hai lần).
    applied.future.then<void>((_) {}, onError: (Object _) {});
    return (applied: applied.future, acked: acked.future);
  }

  DocumentReference<Map<String, dynamic>> get teamDoc =>
      _db.collection('teams').doc(teamId);
  CollectionReference<Map<String, dynamic>> get players =>
      teamDoc.collection('players');
  CollectionReference<Map<String, dynamic>> get ledger =>
      teamDoc.collection('ledger');
  CollectionReference<Map<String, dynamic>> get drinkTypes =>
      teamDoc.collection('drinkTypes');
  CollectionReference<Map<String, dynamic>> get sessions =>
      teamDoc.collection('sessions');
  CollectionReference<Map<String, dynamic>> get expenses =>
      teamDoc.collection('expenses');
  /// Hộp thư tin Zalo do Cloudflare Worker (webhook) ghi vào.
  CollectionReference<Map<String, dynamic>> get zaloInbox =>
      teamDoc.collection('zaloInbox');

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> watchZaloInbox() =>
      zaloInbox.orderBy('date').limit(200).snapshots().map((s) => s.docs);

  /// Dấu "đã báo kết quả vote" của một buổi (webhook cron cũng ghi vào đây).
  Future<void> markVoteAnnounced(String sessionId, {required int seats}) =>
      teamDoc.collection('zaloVoteState').doc(sessionId).set({
        'announcedAt': FieldValue.serverTimestamp(),
        'seats': seats,
      }, SetOptions(merge: true));

  Future<void> deleteZaloInbox(Iterable<String> ids) async {
    if (ids.isEmpty) return;
    final batch = _db.batch();
    for (final id in ids) {
      batch.delete(zaloInbox.doc(id));
    }
    await batch.commit();
  }

  // ---------------------------------------------------------------- streams
  Stream<TeamSettings> watchSettings() =>
      teamDoc.snapshots().map(TeamSettings.fromDoc);

  Stream<List<Player>> watchPlayers() => players
      .orderBy('createdAt')
      .snapshots()
      .map((s) => s.docs.map(Player.fromDoc).toList());

  Stream<List<LedgerEntry>> watchLedger() => ledger
      .orderBy('date', descending: true)
      .snapshots()
      .map((s) => s.docs.map(LedgerEntry.fromDoc).toList());

  Stream<List<DrinkType>> watchDrinkTypes() => drinkTypes
      .orderBy('name')
      .snapshots()
      .map((s) => s.docs.map(DrinkType.fromDoc).toList());

  Stream<List<Session>> watchSessions() => sessions
      .orderBy('date', descending: true)
      .snapshots()
      .map((s) => s.docs.map(Session.fromDoc).toList());

  Stream<List<Expense>> watchExpenses() => expenses
      .orderBy('date', descending: true)
      .snapshots()
      .map((s) => s.docs.map(Expense.fromDoc).toList());

  // ------------------------------------------------------------------- team
  Future<void> ensureTeam(String name) async {
    final snap = await teamDoc.get();
    if (!snap.exists) {
      await teamDoc.set({
        'name': name,
        'lowBalanceThreshold': 50000,
        'bankInfo': '',
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
  }

  Future<void> updateSettings(Map<String, dynamic> data) =>
      teamDoc.set(data, SetOptions(merge: true));

  /// Ghi uid tài khoản quản trị vào nhóm (đặt mã bảo mật lần đầu).
  Future<void> claimAdmin(String uid) => teamDoc.set({'adminUid': uid}, SetOptions(merge: true));

  /// Người thường (không phải quản trị) chỉ được đổi vote của buổi đang mở vote.
  Future<void> setVote(String sessionId, String playerId, bool vote, {int companions = 0}) =>
      sessions.doc(sessionId).update({
        'votes.$playerId': vote,
        // Mốc thời gian vote để khi đủ người thì ưu tiên ai vote trước.
        'voteTimes.$playerId': Timestamp.fromDate(DateTime.now()),
        // Người đính kèm đi cùng (chỉ khi vote "đi").
        'companions.$playerId': (vote && companions > 0) ? companions : FieldValue.delete(),
      });

  // -------------------------------------------- số liệu gốc lúc tính tiền
  /// Số dư quỹ chung đọc THẲNG từ Firestore, bỏ qua các dòng của
  /// [excludeRefId] (buổi / chi phí đang được tính lại).
  ///
  /// Phải đọc tại đây thay vì nhận từ màn hình: số dư màn hình giữ có thể đã
  /// cũ, và hai lần lưu gần nhau sẽ cùng tiêu một số dư.
  ///
  /// [onRead] nhận thông tin lần đọc (đọc từ máy chủ hay chỉ từ bản trong máy).
  Future<int> _commonFundExcluding(String? excludeRefId,
      {void Function(SnapshotMetadata read)? onRead}) async {
    final snap = await ledger.where('type', whereIn: [
      LedgerType.commonIn.key,
      LedgerType.commonOut.key,
      LedgerType.adjust.key,
    ]).get();
    onRead?.call(snap.metadata);
    var sum = 0;
    for (final d in snap.docs) {
      final data = d.data();
      if (data['playerId'] != null) continue; // chỉ tính dòng của quỹ chung
      if (excludeRefId != null && data['refId'] == excludeRefId) continue;
      final a = data['amount'];
      sum += a is int ? a : (a is num ? a.round() : 0);
    }
    return sum;
  }

  /// Danh sách người chơi đang hoạt động, đọc thẳng từ Firestore.
  Future<List<String>> _activePlayerIds() async {
    final snap = await players.orderBy('createdAt').get();
    return [
      for (final d in snap.docs)
        if (d.data()['active'] != false) d.id,
    ];
  }

  // ---------------------------------------------------------------- players
  Future<void> addPlayer(String name, {String phone = '', String note = ''}) =>
      players.add({
        'name': name.trim(),
        'phone': phone.trim(),
        'note': note.trim(),
        'active': true,
        'createdAt': FieldValue.serverTimestamp(),
      });

  Future<void> updatePlayer(String id, Map<String, dynamic> data) =>
      players.doc(id).update(data);

  /// Tự tạo người chơi từ người reply trên Zalo (chưa có trong danh sách).
  /// Trả về id người chơi mới.
  Future<String> addPlayerFromZalo({
    required String zaloId,
    required String zaloName,
  }) async {
    final name = zaloName.trim().isEmpty
        ? 'Zalo ${zaloId.length > 4 ? zaloId.substring(zaloId.length - 4) : zaloId}'
        : zaloName.trim();
    final ref = await players.add({
      'name': name,
      'phone': '',
      'note': 'Tự thêm từ Zalo',
      'active': true,
      'zaloId': zaloId,
      'zaloName': zaloName,
      'createdAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Xoá người chơi: xoá chính người đó, mọi giao dịch của họ, và gỡ sạch dấu
  /// vết của họ khỏi các buổi chơi / chi phí rồi tính lại tiền những mục đó.
  ///
  /// "Dấu vết" gồm cả nước của NGƯỜI ĐÍNH KÈM đi cùng họ (id ảo `<id>#1`):
  /// tiền nước đó tính vào người vote, bỏ sót thì lần lưu sau lại sinh dòng sổ
  /// quỹ cho người đã xoá.
  ///
  /// Không gỡ khỏi buổi chơi thì lần sau buổi đó được lưu lại (sửa tiền sân,
  /// ghi nước qua Zalo, tự chốt khi hết hạn vote...) sẽ sinh lại dòng sổ quỹ
  /// cho người đã xoá - tiền "ma" cộng vào tổng quỹ mà không màn hình nào hiện.
  ///
  /// Phần tiền sân / chi phí người bị xoá đang gánh sẽ được chia lại cho
  /// những người còn lại trong buổi đó.
  ///
  /// Mọi bước đều vào bộ nhớ máy ngay cả lúc mất mạng (đi qua hàng đợi lưu,
  /// không bước nào đứng chờ máy chủ): chờ thì người đã bị xoá mà các buổi /
  /// chi phí chưa được gỡ, tắt app lúc đó là còn nguyên tiền "ma" như trên.
  /// Future trả về xong khi máy chủ nhận hết.
  Future<void> deletePlayer(String id) => queuePlayerDelete(id).acked;

  /// Như [deletePlayer], trả cả mốc mọi bước đã vào bộ nhớ máy (`applied`):
  /// mất mạng thì máy chủ chờ mãi nhưng lúc này đã có thể báo "đã xoá trên máy".
  SentWrite queuePlayerDelete(String id) {
    final applied = Completer<void>();
    final acked = Completer<void>();
    // Lỗi tới cả hai mốc; người gọi chỉ chờ máy chủ nhận thì lỗi ở mốc vào máy
    // không được thành lỗi "không ai bắt".
    applied.future.then<void>((_) {}, onError: (Object _) {});
    // Tới khi máy chủ nhận hết các bước (hay lần xoá hỏng), buổi còn nhắc tới
    // người này là đang chờ chính lần xoá gỡ ra (xem [repairClosedSession]).
    _deletingPlayers[id] = (_deletingPlayers[id] ?? 0) + 1;
    void done() {
      final left = (_deletingPlayers[id] ?? 1) - 1;
      if (left > 0) {
        _deletingPlayers[id] = left;
      } else {
        _deletingPlayers.remove(id);
      }
      _playerDeletesDone.add(id);
    }
    acked.future.then<void>((_) => done(), onError: (Object _) => done());
    unawaited(_deletePlayerSteps(id, applied, acked));
    return (applied: applied.future, acked: acked.future);
  }

  /// Người chơi đang được xoá trên máy này (số lần xoá chưa xong của từng người:
  /// xoá lại lúc lần trước chưa xong vẫn tính là đang xoá).
  final Map<String, int> _deletingPlayers = {};

  /// Người chơi [id] đang được xoá trên máy này (máy chủ chưa nhận hết các bước
  /// xoá): buổi còn nhắc tới họ là đang chờ chính lần xoá gỡ ra và tính lại.
  bool isDeletingPlayer(String id) => _deletingPlayers.containsKey(id);

  /// Máy này còn lần xoá người chơi nào chưa xong.
  bool get isDeletingAnyPlayer => _deletingPlayers.isNotEmpty;

  /// Id người chơi mỗi khi một lần xoá trên máy này xong (máy chủ đã nhận hết,
  /// hay lần xoá hỏng): buổi để chờ lần xoá đó giờ mới kiểm tiền.
  Stream<String> get playerDeletesDone => _playerDeletesDone.stream;
  final _playerDeletesDone = StreamController<String>.broadcast();

  Future<void> _deletePlayerSteps(String id, Completer<void> applied, Completer<void> acked) async {
    void fail(Object e, StackTrace st) {
      if (!applied.isCompleted) applied.completeError(e, st);
      if (!acked.isCompleted) acked.completeError(e, st);
    }

    final steps = <SentWrite>[];
    try {
      // 1. Xoá người và giao dịch của họ TRƯỚC, để các bước tính lại bên dưới
      //    không còn coi họ là người chơi đang hoạt động.
      final removed = _enqueue(() async {
        final batch = _db.batch();
        final entries = await ledger.where('playerId', isEqualTo: id).get();
        for (final d in entries.docs) {
          batch.delete(d.reference);
        }
        batch.delete(players.doc(id));
        return sendBatch(batch);
      });
      steps.add(removed);
      await removed.applied;

      // 2. Gỡ khỏi các buổi chơi (danh sách chơi, vote, nước) rồi tính lại.
      final sessionDocs = await sessions.get();
      for (final d in sessionDocs.docs) {
        if (!Session.fromDoc(d).mentions(id)) continue;
        // Xoá người chơi là cố ý bỏ vote của họ → không gộp lại từ máy chủ.
        steps.add(_enqueue(_sessionEditJob(
            d.id, (fresh) => fresh.mentions(id) ? fresh.withoutPlayer(id) : null,
            keepRemoteVotes: false)));
      }

      // 3. Gỡ khỏi các chi phí có chọn người rồi tính lại.
      final expenseDocs = await expenses.get();
      for (final d in expenseDocs.docs) {
        final e = Expense.fromDoc(d);
        if (!e.playerIds.contains(id) && !e.perPlayer.containsKey(id)) continue;
        final remaining = e.playerIds.where((p) => p != id).toList();
        // Chi phí chỉ chọn mình người bị xoá: để danh sách rỗng sẽ thành "chia
        // cho tất cả", nên xoá hẳn chi phí đó thay vì bắt cả nhóm gánh.
        steps.add(!e.isForEveryone && remaining.isEmpty
            ? queueExpenseDelete(e.id)
            : queueExpenseSave(e.copyWith(playerIds: remaining)));
      }
    } catch (e, st) {
      for (final step in steps) {
        step.acked.then<void>((_) {}, onError: (Object _) {});
      }
      fail(e, st);
      return;
    }
    // Hàng đợi chạy lần lượt, mỗi bước xong là lệnh ghi của nó đã vào máy.
    Future.wait([for (final step in steps) step.applied], eagerError: true).then((_) {
      if (!applied.isCompleted) applied.complete();
    }, onError: fail);
    // Chờ máy chủ nhận hết các bước; bước nào hỏng thì báo lỗi đó.
    Future.wait([for (final step in steps) step.acked], eagerError: true).then((_) {
      if (!acked.isCompleted) acked.complete();
    }, onError: fail);
  }

  // ----------------------------------------------------------------- ledger
  /// Nộp quỹ cho một người.
  Future<void> deposit({
    required String playerId,
    required int amount,
    String note = '',
    DateTime? date,
  }) =>
      ledger.add(LedgerEntry(
        id: '',
        playerId: playerId,
        amount: amount,
        type: LedgerType.deposit,
        note: note,
        date: date ?? DateTime.now(),
        createdAt: DateTime.now(),
      ).toMap());

  /// Nộp quỹ cho tất cả: chia đều theo đầu người.
  Future<void> depositForAll({
    required int amount,
    required List<String> playerIds,
    String note = '',
    DateTime? date,
  }) async {
    final shares = Settlement.splitEqually(amount, playerIds);
    final batch = _db.batch();
    final now = DateTime.now();
    shares.forEach((pid, share) {
      batch.set(
        ledger.doc(),
        LedgerEntry(
          id: '',
          playerId: pid,
          amount: share,
          type: LedgerType.deposit,
          note: note.isEmpty ? 'Nộp chung, chia đều' : note,
          date: date ?? now,
          createdAt: now,
        ).toMap(),
      );
    });
    await batch.commit();
  }

  /// Điều chỉnh thủ công số dư (dương/âm).
  Future<void> adjust({
    required String? playerId,
    required int amount,
    String note = '',
  }) =>
      ledger.add(LedgerEntry(
        id: '',
        playerId: playerId,
        amount: amount,
        type: LedgerType.adjust,
        note: note,
        date: DateTime.now(),
        createdAt: DateTime.now(),
      ).toMap());

  /// Nộp vào quỹ chung.
  Future<void> addCommonFund({
    required int amount,
    String note = '',
    DateTime? date,
  }) =>
      ledger.add(LedgerEntry(
        id: '',
        playerId: null,
        amount: amount,
        type: LedgerType.commonIn,
        note: note,
        date: date ?? DateTime.now(),
        createdAt: DateTime.now(),
      ).toMap());

  Future<void> deleteLedgerEntry(String id) => ledger.doc(id).delete();

  // ------------------------------------------------------------ drink types
  Future<void> addDrinkType(String name, int price, {int code = 0}) => drinkTypes.add({
        'name': name.trim(),
        'active': true,
        'code': code,
        'prices': [
          DrinkPrice(date: DateTime.now(), price: price).toMap(),
        ],
      });

  Future<void> updateDrinkType(DrinkType type,
      {String? name, bool? active, int? code}) =>
      drinkTypes.doc(type.id).update({
        'name': ?name?.trim(),
        'active': ?active,
        'code': ?code,
      });

  /// Thêm / sửa giá nước hiệu lực từ một ngày.
  ///
  /// [replacing]: ngày của mốc giá đang sửa. Đổi "Áp dụng từ ngày" khi sửa
  /// một mốc thì mốc cũ phải mất đi, không thì thành hai mốc (mốc sai vẫn áp
  /// cho các buổi ở giữa).
  Future<void> setDrinkPrice(DrinkType type, DateTime date, int price,
      {DateTime? replacing}) {
    final day = _dayOf(date);
    final old = replacing == null ? null : _dayOf(replacing);
    final list = type.prices.where((p) {
      final d = _dayOf(p.date);
      return d != day && d != old;
    }).toList()
      ..add(DrinkPrice(date: day, price: price))
      ..sort((a, b) => a.date.compareTo(b.date));
    return drinkTypes
        .doc(type.id)
        .update({'prices': list.map((e) => e.toMap()).toList()});
  }

  /// Xoá một mốc giá (nhập nhầm). Không xoá được mốc giá cuối cùng còn lại.
  Future<void> deleteDrinkPrice(DrinkType type, DateTime date) async {
    final day = _dayOf(date);
    final list = type.prices.where((p) => _dayOf(p.date) != day).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    if (list.isEmpty) {
      throw ArgumentError('Loại nước phải còn ít nhất một mốc giá');
    }
    await drinkTypes
        .doc(type.id)
        .update({'prices': list.map((e) => e.toMap()).toList()});
  }

  static DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

  Future<void> deleteDrinkType(String id) => drinkTypes.doc(id).delete();

  // --------------------------------------------------------------- sessions
  /// Mã cho buổi chơi mới, lấy trước khi ghi (để chuyển sang màn chi tiết
  /// ngay cả khi mạng chậm: Firestore đã có buổi trên máy).
  String newSessionId() => sessions.doc().id;

  Future<String> createSession(Session s, {String? id}) async {
    final ref = id == null ? sessions.doc() : sessions.doc(id);
    await ref.set(s.toMap());
    return ref.id;
  }

  /// Cập nhật một vài trường của buổi chơi mà không tính lại tiền
  /// (dùng cho vote, tin Zalo đang chờ...).
  Future<void> updateSessionFields(String id, Map<String, dynamic> data) =>
      sessions.doc(id).update(data);

  /// Ghi vote vào buổi CHỈ KHI buổi còn đang vote (đọc và ghi trong cùng một
  /// giao dịch). Trả false nếu buổi đã chốt. Máy quản trị không bị rules chặn
  /// như webhook, nên không kiểm thì vote xử lý muộn (tin trong hộp thư) vẫn
  /// được ghi vào buổi vừa chốt: bot báo "ĐI" mà người đó không có tên.
  Future<bool> updateVotingSessionFields(String id, Map<String, dynamic> data) =>
      _db.runTransaction((tx) async {
        final snap = await tx.get(sessions.doc(id));
        if (!snap.exists || snap.data()?['status'] == 'closed') return false;
        tx.update(sessions.doc(id), data);
        return true;
      });

  /// Sửa một buổi trên bản MỚI NHẤT ở máy chủ rồi lưu + tính lại tiền, trả về
  /// bản đã lưu (null nếu buổi không còn hoặc [edit] trả null = không đổi).
  ///
  /// MỌI thao tác sửa buổi đi qua đây, không lưu bản chụp của màn hình: bản
  /// chụp có thể đã cũ (máy khác vừa chốt, vừa tích thêm người, webhook vừa
  /// ghi vote...) và lưu đè cả buổi sẽ làm mất các thay đổi đó - buổi vừa chốt
  /// bị mở lại, người vừa được thêm biến mất, nước vừa ghi bị xoá.
  /// [keepRemoteVotes] = false khi người gọi CỐ Ý bỏ vote (xoá người chơi).
  ///
  /// [onSent] được gọi ngay trước khi gửi lệnh ghi: từ lần cập nhật buổi kế
  /// tiếp, dữ liệu Firestore trên máy đã có lần sửa này. Future trả về thì chờ
  /// máy chủ xác nhận.
  ///
  /// [serverOnly]: bỏ qua (trả null) khi chỉ đọc được bản trong máy (mất
  /// mạng) - cho việc máy tự làm như tự chốt, không được quyết trên danh sách
  /// vote có thể đã cũ.
  Future<Session?> editSessionFresh(String id, Session? Function(Session fresh) edit,
      {bool keepRemoteVotes = true, void Function()? onSent, bool serverOnly = false}) async {
    Session? out;
    await _enqueue(_sessionEditJob(id, edit,
            keepRemoteVotes: keepRemoteVotes,
            onSent: onSent,
            serverOnly: serverOnly,
            result: (s) => out = s))
        .acked;
    return out;
  }

  /// Việc sửa buổi cho hàng đợi lưu (xem [editSessionFresh]). [result] nhận bản
  /// đã lưu, null = không lưu gì (buổi không còn, [edit] không đổi gì).
  Future<SentWrite?> Function() _sessionEditJob(
          String id, Session? Function(Session fresh) edit,
          {bool keepRemoteVotes = true,
          void Function()? onSent,
          bool serverOnly = false,
          void Function(Session? saved)? result}) =>
      () async {
        for (var attempt = 0;; attempt++) {
          final snap = await sessions.doc(id).get();
          if (!snap.exists || (serverOnly && snap.metadata.isFromCache)) {
            result?.call(null);
            return null;
          }
          final fresh = Session.fromDoc(snap);
          final out = edit(fresh);
          result?.call(out);
          if (out == null) return null;
          try {
            return await _settleSession(out, keepRemoteVotes, fresh.status,
                base: fresh, beforeSend: onSent);
          } on SessionChangedElsewhere {
            // Vừa đổi trạng thái giữa lúc đọc và lúc ghi: đọc lại một lần.
            if (attempt >= 1) rethrow;
          } on _SessionGone {
            result?.call(null);
            return null;
          }
        }
      };

  /// Như [editSessionFresh] cho lần sửa KHÔNG đụng tới tiền (tin Zalo chờ gán,
  /// mã tin vote...): cùng hàng đợi, sửa trên bản mới nhất, chỉ ghi những mục
  /// đổi; không tính lại tiền, không ghi sổ quỹ. Tính lại một buổi đã chốt lúc
  /// này là dùng số dư quỹ chung HIỆN TẠI: tiền giữa quỹ chung và người chơi tự
  /// dịch chuyển chỉ vì bỏ qua một tin rác. [edit] không được đổi danh sách,
  /// vote, nước... (những thứ đó phải tính lại tiền).
  Future<Session?> editSessionFieldsFresh(String id, Session? Function(Session fresh) edit,
      {void Function()? onSent}) async {
    Session? out;
    await _chained(() async {
      final snap = await sessions.doc(id).get();
      if (!snap.exists) {
        out = null;
        return null;
      }
      final fresh = Session.fromDoc(snap);
      out = edit(fresh);
      if (out == null) return null;
      final changes = sessionChanges(fresh, out!, settle: false);
      if (changes.isEmpty) return null;
      final batch = _db.batch()..update(sessions.doc(id), changes);
      onSent?.call();
      return sendBatch(batch);
    });
    return out;
  }

  /// Kiểm lại buổi ĐÃ CHỐT [id] trên dữ liệu máy chủ, lệch thì tính lại tiền.
  ///
  /// Hai máy quản trị cùng lưu một buổi mà lệnh của một máy tới máy chủ muộn
  /// (sóng yếu, mất mạng ở sân) thì lệnh đó tính trên bản cũ của máy đó: nước
  /// ghi vào buổi máy kia vừa chốt mà không ai bị trừ tiền, Tổng kết khác số đã
  /// trừ vào số dư, người máy kia vừa thêm vẫn bị trừ tiền dù không còn trong
  /// danh sách, dòng trừ tiền của người vừa bị xoá quay lại. Lệnh ghi lúc mất
  /// mạng không kèm điều kiện về nội dung được, nên phải sửa sau khi lệnh tới.
  ///
  /// Chỉ sửa khi đọc được từ máy chủ (bản trong máy có thể chưa có lệnh của máy
  /// kia), buổi còn và đã chốt, và: tiền lưu trong buổi / sổ quỹ không khớp
  /// ([Settlement.closedSessionMatches]) hoặc buổi còn nhắc tới người chơi đã
  /// bị xoá. Sửa như một lần sửa buổi bình thường: gỡ người đã bị xoá, tính lại
  /// tiền, ghi lại tiền cùng các dòng sổ quỹ, xoá dòng thừa. Buổi vừa được mở
  /// lại / bị xoá / được lưu lại ở máy khác giữa lúc kiểm và lúc ghi, hay mạng
  /// mất giữa chừng, thì thôi (lần cập nhật sau của buổi sẽ được kiểm lại).
  ///
  /// Đọc để kiểm NGOÀI hàng đợi lưu: máy khác lưu một buổi đã chốt là máy quản
  /// trị nào đang mở app cũng kiểm lại (buổi và sổ quỹ về máy không cùng lúc nên
  /// trông như lệch); xếp hàng thì lần bấm kế tiếp của người dùng ở sân (sóng
  /// yếu) phải chờ mấy lần đọc đó mới vào được bộ nhớ máy. Chỉ khi máy chủ cũng
  /// lệch mới xếp việc tính lại vào hàng; việc đó đọc và kiểm lại một lần nữa
  /// trước khi ghi (lần sửa đứng trước trong hàng, hay máy quản trị khác, có thể
  /// đã làm buổi khớp rồi).
  ///
  /// Quỹ chung: tính lại với không quá số buổi đang dùng, lần sửa ngầm chỉ trả
  /// bớt tiền về quỹ chung chứ không lấy thêm. Máy đang xoá một người chơi tính
  /// lại lần lượt các buổi của họ, máy quản trị khác thấy các buổi đó lệch cũng
  /// tính lại; hai bên đọc "quỹ chung trừ buổi này" của hai buổi KHÁC nhau trước
  /// khi lệnh của bên kia tới là cùng tiêu một khoản: quỹ chung âm mà buổi nào
  /// cũng khớp, không ai hay. Lần sửa buổi bình thường sau đó tính lại với cả
  /// quỹ chung đang có, và lần sửa ngầm đã kiểm trước lần sửa đó không ghi đè
  /// lên nó (xem [_settleSession]).
  ///
  /// Xong khi máy chủ xác nhận lần ghi (nếu có): [RepairResult.wrote] = đã tính
  /// lại; [RepairResult.consistent] = trên máy chủ không có gì phải sửa;
  /// [RepairResult.skipped] = chưa kiểm được, phải kiểm lại sau.
  Future<RepairResult> repairClosedSession(String id) async {
    final first = await _checkClosedSession(id);
    if (first.done != null) return first.done!;
    var result = RepairResult.consistent;
    await _chained(() async {
      final check = await _checkClosedSession(id);
      final fresh = check.session;
      if (fresh == null) {
        result = check.done ?? RepairResult.consistent;
        return null;
      }
      var fixed = fresh;
      for (final pid in check.gone) {
        fixed = fixed.withoutPlayer(pid);
      }
      try {
        // Gỡ người đã bị xoá là cố ý bỏ vote của họ: không gộp lại từ máy chủ.
        final sent = await _settleSession(fixed, check.gone.isEmpty, SessionStatus.closed,
            base: fresh, maxCommonFund: fresh.settlement.commonUsed, checked: check.stored);
        result = RepairResult.wrote;
        return sent;
      } on SessionChangedElsewhere {
        result = RepairResult.skipped;
        return null;
      } on _SessionGone {
        result = RepairResult.skipped;
        return null;
      }
    });
    return result;
  }

  /// Đọc buổi đã chốt [id], các dòng sổ quỹ của nó và danh sách người chơi từ
  /// máy chủ rồi kiểm (xem [repairClosedSession]).
  Future<_ClosedCheck> _checkClosedSession(String id) async {
    const none = <String>[];
    _ClosedCheck stop(RepairResult r) => (done: r, session: null, stored: null, gone: none);
    final snap = await sessions.doc(id).get();
    if (snap.metadata.isFromCache) return stop(RepairResult.skipped);
    if (!snap.exists) return stop(RepairResult.consistent);
    final fresh = Session.fromDoc(snap);
    if (fresh.status != SessionStatus.closed) return stop(RepairResult.consistent);
    final mentioned = Settlement.playersMentioned(fresh);
    // Máy này đang xoá một người buổi còn nhắc tới (dòng sổ quỹ của họ đã xoá,
    // bước gỡ họ khỏi buổi còn xếp hàng): để chính lần xoá gỡ và tính lại,
    // "đã xoá" chỉ báo khi máy chủ nhận cả phần đó. Lần ghi đó sẽ được kiểm lại.
    if (mentioned.any(isDeletingPlayer)) return stop(RepairResult.skipped);
    final rows = await ledger.where('refId', isEqualTo: id).get();
    if (rows.metadata.isFromCache) return stop(RepairResult.skipped);
    final known = await players.get();
    if (known.metadata.isFromCache) return stop(RepairResult.skipped);
    final ids = {for (final d in known.docs) d.id};
    final gone = [
      for (final pid in mentioned)
        if (!ids.contains(pid)) pid,
    ];
    if (gone.isEmpty &&
        Settlement.closedSessionMatches(
            session: fresh, rows: rows.docs.map(LedgerEntry.fromDoc))) {
      return stop(RepairResult.consistent);
    }
    return (done: null, session: fresh, stored: snap.data(), gone: gone);
  }

  /// Xoá buổi cùng các dòng sổ quỹ của nó. Xếp chung hàng đợi với các lần sửa
  /// buổi: lần sửa bấm trước vẫn ghi trước, không ghi lại buổi vừa xoá.
  Future<void> deleteSession(String id) => queueSessionDelete(id).acked;

  /// Như [deleteSession], trả cả mốc lệnh xoá đã vào bộ nhớ máy: chỉ báo "đã
  /// xoá trên máy" sau mốc đó (mạng yếu thì lệnh còn xếp hàng sau các lần sửa).
  SentWrite queueSessionDelete(String id) => _enqueue(() async {
        final batch = _db.batch();
        final entries = await ledger.where('refId', isEqualTo: id).get();
        for (final d in entries.docs) {
          batch.delete(d.reference);
        }
        batch.delete(sessions.doc(id));
        return sendBatch(batch);
      });

  /// Lưu buổi chơi và tính lại toàn bộ tiền (sân, nước, quỹ chung).
  ///
  /// Lưu đè CẢ buổi bằng [session]: chỉ dùng khi [session] chắc chắn là bản
  /// mới nhất. Thao tác sửa từ màn hình / Zalo phải đi qua [editSessionFresh].
  ///
  /// Cách làm: xoá các dòng sổ quỹ cũ của buổi này rồi ghi lại dòng mới,
  /// nên có thể gọi lại bao nhiêu lần cũng được (idempotent).
  /// Số dư quỹ chung được đọc lại từ Firestore ngay lúc tính, màn hình không
  /// cần (và không được) truyền vào.
  /// [keepRemoteVotes] = false khi người gọi CỐ Ý bỏ vote (xoá người chơi).
  /// Mặc định true: giữ lại vote mà webhook vừa ghi trong lúc màn hình đang
  /// cầm bản chụp cũ.
  ///
  /// [from] là trạng thái của bản mà người gọi đã dựa vào để sửa (đang vote /
  /// đã chốt). Trên máy chủ khác trạng thái đó nghĩa là máy khác vừa chốt hoặc
  /// mở lại: báo [SessionChangedElsewhere] thay vì lưu đè bằng bản cũ.
  Future<void> saveAndSettleSession(Session session,
          {bool keepRemoteVotes = true, SessionStatus? from}) =>
      _chained(() => _settleSession(session, keepRemoteVotes, from));

  /// [base]: bản [raw] được sửa từ đó. Có thì chỉ ghi những mục lần sửa đổi
  /// (xem [sessionChanges]); không có (tạo buổi, lưu bản chắc chắn mới nhất)
  /// thì ghi cả buổi.
  ///
  /// [maxCommonFund]: buổi dùng quỹ chung không quá số này (lần sửa ngầm của
  /// [repairClosedSession]); không có thì dùng cả quỹ chung đang có.
  ///
  /// [checked]: dữ liệu buổi (đúng như đọc từ máy chủ) mà lần sửa ngầm đã kiểm
  /// và tính trên đó ([base]). Buổi đọc lại khác dữ liệu đó, hay có lần đọc chỉ
  /// ra bản trong máy, thì báo [SessionChangedElsewhere], không ghi.
  Future<SentWrite> _settleSession(Session raw, bool keepRemoteVotes, SessionStatus? from,
      {Session? base,
      void Function()? beforeSend,
      int? maxCommonFund,
      Map<String, dynamic>? checked}) async {
    // Lần sửa ngầm ([checked]) chỉ quyết trên dữ liệu máy chủ, như lúc kiểm. Mạng
    // vừa mất thì Firestore trả bản trong máy: bản đó không có lần lưu máy khác
    // vừa làm, lệnh ghi nằm chờ rồi tới máy chủ lúc có mạng lại, đè mọi lần lưu
    // trong lúc mất mạng. Thôi, có mạng lại thì kiểm lại; lần lưu bình thường vẫn
    // tính trên bản trong máy. Còn hở, đã chấp nhận: lần lưu của máy khác tới máy
    // chủ giữa lần đọc lại buổi và lúc lệnh này tới vẫn bị đè (chặn phải dùng giao
    // dịch Firestore, mất mạng là hỏng).
    void serverOnly(SnapshotMetadata read) {
      if (checked != null && read.isFromCache) throw const SessionChangedElsewhere();
    }

    // Đọc sổ quỹ (các dòng cũ của buổi, quỹ chung) TRƯỚC khi đọc lại buổi. Máy
    // khác chốt / mở lại buổi thì ghi trạng thái cùng các dòng sổ quỹ trong một
    // lần: đọc theo thứ tự này là hoặc thấy cả hai (trạng thái đổi → làm lại
    // trên bản mới), hoặc không thấy gì (không xoá nhầm dòng của lần chốt đó).
    final old = await ledger.where('refId', isEqualTo: raw.id).get();
    serverOnly(old.metadata);
    final fund = await _commonFundExcluding(raw.id, onRead: serverOnly);
    final commonFund = maxCommonFund != null && maxCommonFund < fund ? maxCommonFund : fund;
    // Vote do webhook ghi thẳng vào Firestore có thể tới SAU lúc màn hình chụp
    // bản này: gộp lại để tính tiền (và chốt) theo cả những vote đó.
    var merged = raw;
    Session? remote;
    if (keepRemoteVotes || from != null || base != null) {
      final current = await sessions.doc(raw.id).get();
      serverOnly(current.metadata);
      if (current.exists) {
        // Lần sửa ngầm tính trên bản nó đã kiểm. Buổi đã đổi từ lúc kiểm (máy quản
        // trị khác vừa lưu, máy đang xoá người chơi vừa tính lại) thì thôi: ghi là
        // đè số máy kia vừa tính bằng số tính trên bản cũ, với quỹ chung cũ. Người
        // chơi trả phần tiền sân quỹ chung đã trả, quỹ chung còn dư, mà buổi vẫn
        // khớp nên không ai sửa lại. Lần kiểm sau đọc bản mới rồi mới quyết.
        // So dữ liệu đúng như lưu, không so bản đã đọc ra Session: ngày thiếu hay
        // sai kiểu đọc ra giờ hiện tại, hai lần đọc một buổi không đổi cũng khác
        // nhau, buổi đó không bao giờ được sửa.
        if (checked != null && !_same(current.data(), checked)) {
          throw const SessionChangedElsewhere();
        }
        remote = Session.fromDoc(current);
        if (from != null && remote.status != from) throw const SessionChangedElsewhere();
        if (keepRemoteVotes) merged = raw.mergeNewerVotes(remote);
      } else if (base != null) {
        // Máy khác vừa xoá buổi: không ghi lại (cập nhật một buổi đã xoá).
        throw const _SessionGone();
      }
    }
    // Dọn nước của người đính kèm đã bị bỏ trước khi tính: nếu không, người
    // vote vẫn bị trừ tiền nước của một người không còn đi buổi này.
    final session = merged.pruneCompanionDrinks();
    final settlement =
        Settlement.computeSession(session: session, commonFundAvailable: commonFund);
    final updated = session.copyWith(settlement: settlement);

    // Đang vote thì danh sách còn đổi liên tục: webhook ghi vote thẳng vào
    // buổi mà không tính lại tiền, nên nếu trừ quỹ lúc này thì chỉ những ai
    // có mặt ở lần lưu gần nhất bị trừ (có khi một người gánh cả tiền sân).
    // Sổ quỹ chỉ giữ tiền của buổi ĐÃ CHỐT; chốt (tự chốt lúc hết hạn vote)
    // mới ghi. Mở lại vote cũng vậy: số đã trừ ở lần chốt trước được hoàn lại
    // cho tới khi chốt lại - nếu giữ, người mở lại rồi báo không đi vẫn thấy
    // mình bị trừ tiền của buổi họ không còn đi.
    final rows = session.status == SessionStatus.closed
        ? _sessionRows(session, settlement)
        : const <String, LedgerEntry>{};
    final batch = _db.batch();
    for (final d in old.docs) {
      if (!rows.containsKey(d.id)) batch.delete(d.reference);
    }
    if (base == null) {
      batch.set(sessions.doc(session.id), updated.toMap());
    } else {
      final changes = sessionChanges(base, updated, latest: remote);
      if (changes.containsKey('settlement')) {
        // Phần tiền ghi lại cả nhóm (xem [sessionChanges]). Firestore thay cả
        // nhóm khi ghi một trường dạng nhóm; xoá trắng trước trong cùng lệnh để
        // mục cũ (người máy khác vừa thêm mà máy này chưa thấy) chắc chắn không
        // sót lại, cả với bản Firestore gộp nhóm thay vì thay (Firestore giả
        // trong test).
        batch.update(sessions.doc(session.id), {'settlement': null});
      }
      if (changes.isNotEmpty) batch.update(sessions.doc(session.id), changes);
    }
    rows.forEach((docId, entry) => batch.set(ledger.doc(docId), entry.toMap()));
    beforeSend?.call();
    return sendBatch(batch);
  }

  /// Các dòng sổ quỹ của buổi đã chốt, theo mã CỐ ĐỊNH (buổi + loại + người):
  /// hai máy quản trị cùng lưu một buổi (cùng tự chốt lúc hết hạn vote, cùng
  /// ghi nước) thì ghi đè đúng các dòng đó, không thành hai bộ dòng trừ tiền.
  Map<String, LedgerEntry> _sessionRows(Session session, SessionSettlement settlement) {
    final now = DateTime.now();
    final label = session.title.isEmpty ? 'Buổi chơi' : session.title;
    LedgerEntry row(String? pid, int amount, LedgerType type, String note) => LedgerEntry(
          id: '',
          playerId: pid,
          amount: amount,
          type: type,
          refType: 'session',
          refId: session.id,
          note: note,
          date: session.date,
          createdAt: now,
        );
    return {
      if (settlement.commonUsed > 0)
        '${session.id}_common':
            row(null, -settlement.commonUsed, LedgerType.commonOut, 'Tiền sân – $label'),
      for (final e in settlement.courtPerPlayer.entries)
        if (e.value > 0)
          '${session.id}_court_${e.key}':
              row(e.key, -e.value, LedgerType.court, 'Tiền sân – $label'),
      for (final e in settlement.drinkPerPlayer.entries)
        if (e.value > 0)
          '${session.id}_drink_${e.key}':
              row(e.key, -e.value, LedgerType.drink, 'Tiền nước – $label'),
    };
  }

  // --------------------------------------------------------------- expenses
  /// Mã cho chi phí mới, lấy một lần lúc mở form: lưu lại sau khi lần đầu
  /// tưởng lỗi (mạng chậm) thì ghi đè đúng chi phí đó, không thành hai chi phí
  /// trừ tiền hai lần.
  String newExpenseId() => expenses.doc().id;

  /// Lưu chi phí và tính lại tiền. Danh sách người chơi đang hoạt động và số
  /// dư quỹ chung đều được đọc lại từ Firestore ngay lúc tính. Future xong khi
  /// máy chủ xác nhận (mất mạng: đã ghi vào máy, chờ mãi - xem [_chained]).
  Future<void> saveAndSettleExpense(Expense expense) => queueExpenseSave(expense).acked;

  /// Như [saveAndSettleExpense], trả cả mốc chi phí đã vào bộ nhớ máy: form
  /// chỉ đóng và báo "đã lưu trên máy" sau mốc đó.
  SentWrite queueExpenseSave(Expense expense) {
    final id = expense.id.isEmpty ? expenses.doc().id : expense.id;
    return _enqueue(() => _settleExpense(expense, id));
  }

  Future<SentWrite> _settleExpense(Expense expense, String id) async {
    final result = Settlement.computeExpense(
      expense: expense,
      allActivePlayerIds: await _activePlayerIds(),
      commonFundAvailable: await _commonFundExcluding(id),
    );
    final updated = Expense(
      id: id,
      title: expense.title,
      amount: expense.amount,
      date: expense.date,
      playerIds: expense.playerIds,
      note: expense.note,
      commonUsed: result.commonUsed,
      perPlayer: result.perPlayer,
      createdAt: expense.createdAt,
    );

    // Mã dòng cố định (chi phí + người) như dòng của buổi chơi: hai lần lưu
    // gối nhau không thành hai bộ dòng trừ tiền.
    final now = DateTime.now();
    LedgerEntry row(String? pid, int amount, LedgerType type) => LedgerEntry(
          id: '',
          playerId: pid,
          amount: amount,
          type: type,
          refType: 'expense',
          refId: id,
          note: expense.title,
          date: expense.date,
          createdAt: now,
        );
    final rows = <String, LedgerEntry>{
      if (result.commonUsed > 0)
        '${id}_common': row(null, -result.commonUsed, LedgerType.commonOut),
      for (final e in result.perPlayer.entries)
        if (e.value > 0) '${id}_p_${e.key}': row(e.key, -e.value, LedgerType.expense),
    };
    final old = await ledger.where('refId', isEqualTo: id).get();
    final batch = _db.batch();
    for (final d in old.docs) {
      if (!rows.containsKey(d.id)) batch.delete(d.reference);
    }
    batch.set(expenses.doc(id), updated.toMap());
    rows.forEach((docId, entry) => batch.set(ledger.doc(docId), entry.toMap()));
    return sendBatch(batch);
  }

  /// Xoá chi phí cùng các dòng sổ quỹ của nó. Đi qua hàng đợi lưu như
  /// [deleteSession]: một lần sửa chi phí này còn xếp hàng (mạng chậm) sẽ ghi
  /// trước, không ghi lại chi phí cùng tiền đã trừ sau khi đã xoá.
  Future<void> deleteExpense(String id) => queueExpenseDelete(id).acked;

  /// Như [deleteExpense], trả cả mốc lệnh xoá đã vào bộ nhớ máy.
  SentWrite queueExpenseDelete(String id) => _enqueue(() async {
        final batch = _db.batch();
        final entries = await ledger.where('refId', isEqualTo: id).get();
        for (final d in entries.docs) {
          batch.delete(d.reference);
        }
        batch.delete(expenses.doc(id));
        return sendBatch(batch);
      });
}
