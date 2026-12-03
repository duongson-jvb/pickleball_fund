// Máy quản trị đang mở app tự sửa buổi đã chốt bị lệch tiền (lệnh của máy sóng
// yếu tới máy chủ muộn). Bốn điều người dùng không được gặp:
// - một tối hai máy cùng ghi nước, lần lệch thứ tư trở đi không ai sửa (giới
//   hạn số lần sửa bị các lần lệch bình thường dùng hết);
// - xoá người chơi lúc máy quản trị khác đang mở app, quỹ chung bị tiêu hai lần
//   (âm) mà không ai hay;
// - lần kiểm gặp lúc mất mạng (chỉ đọc được bản trong máy) không bao giờ được
//   kiểm lại;
// - lần kiểm xếp chung hàng đợi lưu: lần bấm kế tiếp ở sân phải chờ, lần xoá
//   người chơi chậm hơn vì những lần đọc thừa.
// ignore_for_file: subtype_of_sealed_class
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/services/settlement.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';

import 'support/harness.dart';

// ------------------------------------------------ máy chủ ghi cả lệnh một lần
/// Firestore thật ghi cả một lệnh (batch) một lần; Firestore giả ghi từng mục
/// qua nhiều nhịp. Lần đọc của mọi máy chờ tới khi không còn lệnh nào đang ghi
/// dở: không máy nào đọc phải nửa lệnh (máy chủ thật không có lúc đó).
class _Atomic {
  int _busy = 0;
  Completer<void>? _idle;

  void begin() => _busy++;

  void end() {
    if (--_busy == 0) {
      _idle?.complete();
      _idle = null;
    }
  }

  Future<void> idle() async {
    while (_busy > 0) {
      await (_idle ??= Completer<void>()).future;
    }
  }
}

var _atomic = _Atomic();

/// Đánh dấu vùng chạy của một lần kiểm lại ([_Phone.repairClosedSession]).
const _inCheck = #lanKiemLai;

/// Một lần đọc của máy [phone]: chậm [_Phone.readDelay] (sóng yếu); lần đọc của
/// lần kiểm lại chờ [_Phone.checkGate]; mất mạng thì chỉ ra bản trong máy.
Future<T> _read<T>(
    _Phone phone, Future<T> Function(GetOptions? options) get, GetOptions? options) async {
  if (phone.readDelay > Duration.zero) await Future<void>.delayed(phone.readDelay);
  final gate = phone.checkGate;
  if (gate != null && Zone.current[_inCheck] == true) {
    phone.gatedReads++;
    await gate.future;
  }
  phone.reads++;
  await _atomic.idle();
  return get(phone.offline ? const GetOptions(source: Source.cache) : options);
}

class _ADoc implements DocumentReference<Map<String, dynamic>> {
  _ADoc(this.inner, this.phone);
  final DocumentReference<Map<String, dynamic>> inner;
  final _Phone phone;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      _read(phone, inner.get, options);

  @override
  String get path => inner.path;
  @override
  String get id => inner.id;
  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) => inner.set(data, options);
  @override
  Future<void> update(Map<Object, Object?> data) => inner.update(data);
  @override
  Future<void> delete() => inner.delete();
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _AQuery implements Query<Map<String, dynamic>> {
  _AQuery(this.inner, this.phone);
  final Query<Map<String, dynamic>> inner;
  final _Phone phone;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      _read(phone, inner.get, options);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _ACol implements CollectionReference<Map<String, dynamic>> {
  _ACol(this.inner, this.phone);
  final CollectionReference<Map<String, dynamic>> inner;
  final _Phone phone;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) => _ADoc(inner.doc(path), phone);

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      _read(phone, inner.get, options);

  @override
  Query<Map<String, dynamic>> orderBy(Object field, {bool descending = false}) =>
      inner.orderBy(field, descending: descending);

  @override
  Query<Map<String, dynamic>> where(Object field,
          {Object? isEqualTo,
          Object? isNotEqualTo,
          Object? isLessThan,
          Object? isLessThanOrEqualTo,
          Object? isGreaterThan,
          Object? isGreaterThanOrEqualTo,
          Object? arrayContains,
          Iterable<Object?>? arrayContainsAny,
          Iterable<Object?>? whereIn,
          Iterable<Object?>? whereNotIn,
          bool? isNull}) =>
      _AQuery(
          inner.where(field,
              isEqualTo: isEqualTo,
              isNotEqualTo: isNotEqualTo,
              isLessThan: isLessThan,
              isLessThanOrEqualTo: isLessThanOrEqualTo,
              isGreaterThan: isGreaterThan,
              isGreaterThanOrEqualTo: isGreaterThanOrEqualTo,
              arrayContains: arrayContains,
              arrayContainsAny: arrayContainsAny,
              whereIn: whereIn,
              whereNotIn: whereNotIn,
              isNull: isNull),
          phone);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

/// Firestore giả có lỗi: tài liệu bị xoá rồi ghi lại qua tham chiếu tạo TRƯỚC
/// lúc xoá có dữ liệu nhưng không hiện trong truy vấn; máy chủ thật vẫn hiện.
/// Gọi lại `.doc()` đúng các tài liệu lệnh ghi, trước khi ghi.
void _retouch(FirebaseFirestore db, WriteBatch batch) {
  for (final task in (batch as dynamic).tasks as List) {
    db.doc((task.document as DocumentReference).path);
  }
}

/// Mã buổi chơi mà lệnh [batch] ghi vào (null: lệnh không ghi buổi nào).
String? _sessionOf(WriteBatch batch) {
  for (final task in (batch as dynamic).tasks as List) {
    final path = (task.document as DocumentReference).path;
    if (path.contains('/sessions/')) return path.split('/').last;
  }
  return null;
}

/// Một máy quản trị: kho dữ liệu riêng trên cùng máy chủ giả, đếm lần đọc / ghi
/// / kiểm lại, giả được sóng yếu, mất mạng, máy chủ chậm xác nhận.
class _Phone extends TeamRepository {
  _Phone(this.db, this.name) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = _send;
  }
  final FirebaseFirestore db;
  final String name;

  int writes = 0;
  int reads = 0;
  int gatedReads = 0;

  /// Lần kiểm lại ([repairClosedSession]): số lần gọi, số lần gọi lúc máy này
  /// đang xoá người chơi, kết quả theo thứ tự xong.
  int checks = 0;
  int checksWhileDeleting = 0;
  final results = <RepairResult>[];

  Duration readDelay = Duration.zero;

  /// Mất mạng: đọc chỉ ra bản trong máy.
  bool offline = false;

  /// Lần đọc của lần kiểm lại chờ cổng này mở.
  Completer<void>? checkGate;

  /// Sóng yếu ở sân: lệnh ghi KẾ TIẾP vào bộ nhớ máy ngay (hàng đợi đi tiếp),
  /// tới máy chủ khi cổng này mở; [lateBuilt] xong khi lệnh đó đã dựng xong.
  Completer<void>? lateFirst;
  Completer<void>? lateBuilt;

  /// Máy chủ chưa xác nhận lệnh nào tới khi cổng này mở (lệnh đã vào máy).
  Completer<void>? ackGate;

  /// Chạy ngay trước khi lệnh ghi buổi [session] tới máy chủ.
  Future<void> Function(String? session)? beforeCommit;

  /// Chạy trước lần kiểm lại buổi [id].
  Future<void> Function(String id)? beforeCheck;

  SentWrite _send(WriteBatch batch) {
    writes++;
    final session = _sessionOf(batch);
    Future<void> commit() async {
      await beforeCommit?.call(session);
      _atomic.begin();
      try {
        await batch.commit();
      } finally {
        _atomic.end();
      }
    }

    final late = lateFirst;
    if (late != null) {
      lateFirst = null;
      lateBuilt?.complete();
      final acked = late.future.then((_) {
        _retouch(db, batch);
        return commit();
      });
      return (applied: Future<void>.value(), acked: acked);
    }
    final done = commit();
    final gate = ackGate;
    return (applied: done, acked: gate == null ? done : done.then((_) => gate.future));
  }

  @override
  CollectionReference<Map<String, dynamic>> get ledger => _ACol(super.ledger, this);
  @override
  CollectionReference<Map<String, dynamic>> get sessions => _ACol(super.sessions, this);
  @override
  CollectionReference<Map<String, dynamic>> get players => _ACol(super.players, this);

  @override
  Future<RepairResult> repairClosedSession(String id) async {
    checks++;
    if (isDeletingAnyPlayer) checksWhileDeleting++;
    await beforeCheck?.call(id);
    final r = await runZoned(() => super.repairClosedSession(id), zoneValues: {_inCheck: true});
    results.add(r);
    return r;
  }
}

/// Máy mà máy chủ từ chối mọi lệnh ghi: lệnh vào bộ nhớ máy (màn hình thấy như
/// đã lưu), lỗi về sau, rồi bản trong máy mới bị trả lại như cũ.
class _RejectedPhone extends _Phone {
  _RejectedPhone(super.db, super.name);

  @override
  SentWrite _send(WriteBatch batch) {
    writes++;
    final paths = {
      for (final task in (batch as dynamic).tasks as List)
        (task.document as DocumentReference).path,
    };
    final applied = () async {
      final before = <String, Map<String, dynamic>?>{};
      for (final p in paths) {
        before[p] = (await db.doc(p).get()).data();
      }
      _atomic.begin();
      try {
        await batch.commit();
      } finally {
        _atomic.end();
      }
      return before;
    }();
    final acked = applied.then<void>((before) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      unawaited(Future<void>.delayed(const Duration(milliseconds: 50), () async {
        for (final e in before.entries) {
          final ref = db.doc(e.key);
          if (e.value == null) {
            await ref.delete();
          } else {
            await ref.set(e.value!);
          }
        }
      }));
      throw StateError('PERMISSION_DENIED');
    });
    return (applied: applied.then((_) {}), acked: acked);
  }
}

/// Máy mà sổ quỹ không về thêm sau lần đọc đầu (sổ quỹ về chậm hơn buổi): mỗi
/// lần máy khác lưu buổi, máy này thấy buổi mới với sổ quỹ cũ, trông như lệch.
class _LaggingLedgerPhone extends _Phone {
  _LaggingLedgerPhone(super.db, super.name);

  @override
  Stream<List<LedgerEntry>> watchLedger() => super.watchLedger().take(1);
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// Một máy mở app trên kho [repo] (gọi trong `t.runAsync`; nhớ dispose).
Future<TeamStore> _open(TeamRepository repo, {bool admin = true}) async {
  final store = TeamStore(repo, auth: FakeAuth(admin: admin));
  for (var i = 0; i < 100 && !store.isReady; i++) {
    await _wait(10);
  }
  await _wait(50);
  return store;
}

/// Như [_open], kèm lượt kiểm mỗi phút của app để test tự gọi (đợi đồng hồ thật
/// một phút thì quá lâu).
Future<(TeamStore, void Function())> _openWithTick(TeamRepository repo) async {
  void Function()? tick;
  final store = runZoned(() => TeamStore(repo, auth: FakeAuth()),
      zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, period, f) {
        final timer = parent.createPeriodicTimer(zone, period, f);
        if (period == const Duration(minutes: 1)) tick = () => f(timer);
        return timer;
      }));
  for (var i = 0; i < 100 && !store.isReady; i++) {
    await _wait(10);
  }
  await _wait(50);
  return (store, tick!);
}

/// Như nút "+" ở tab Nước (thêm 1 chai).
Session? Function(Session) _plusOne(String pid, String drink, int price) => (l) {
      final drinks = {for (final e in l.drinks.entries) e.key: {...e.value}};
      final m = drinks.putIfAbsent(pid, () => {});
      m[drink] = (m[drink] ?? 0) + 1;
      final prices =
          l.drinkPrices.containsKey(drink) ? l.drinkPrices : {...l.drinkPrices, drink: price};
      return l.copyWith(drinks: drinks, drinkPrices: prices);
    };

/// Quản lý tích / bỏ tích một người ở tab Người đi.
Session? Function(Session) _tick(String pid, bool going) =>
    (l) => l.withAdminAnswer(pid, going, DateTime.now());

/// Cùng phép chốt với TeamStore._autoCloseExpiredVotes.
Session? _autoClose(Session fresh) =>
    fresh.status == SessionStatus.voting && fresh.voteExpired ? fresh.asClosed() : null;

/// Hạn vote của s1 đã qua (dùng làm `extra` của FakeTeam.create).
Future<void> _s1Expired(Object? _, DocumentReference<Map<String, dynamic>> teamDoc) =>
    teamDoc.collection('sessions').doc('s1').update({
      'voteDeadline': Timestamp.fromDate(DateTime.now().subtract(const Duration(seconds: 5))),
    });

/// Lệnh muộn của máy khác: ghi thêm nước vào buổi mà không tính lại tiền.
Future<void> _lateDrink(FakeTeam team, String sessionId, String pid, String drink) =>
    team.teamDoc.collection('sessions').doc(sessionId).update({
      FieldPath(['drinks', pid, drink]): 1,
    });

/// Các dòng sổ quỹ của [refId] trên máy chủ (gọi lại `.doc()` mọi mã dòng cố
/// định có thể có trước khi hỏi, xem [_retouch]).
Future<List<LedgerEntry>> _rows(WidgetTester t, FakeTeam team, String refId) async {
  final rows = await t.runAsync(() async {
    final col = team.teamDoc.collection('ledger');
    col.doc('${refId}_common');
    for (var i = 0; i < kPlayerNames.length; i++) {
      col.doc('${refId}_court_p$i');
      col.doc('${refId}_drink_p$i');
    }
    final snap = await col.where('refId', isEqualTo: refId).get();
    return snap.docs.map(LedgerEntry.fromDoc).toList();
  });
  return rows!;
}

/// Quỹ chung trên máy chủ (nộp vào trừ mọi khoản đã chi), bỏ qua dòng của
/// [excluding] nếu có. [refIds]: các buổi có thể có dòng quỹ chung (xem [_retouch]).
Future<int> _fund(FakeTeam team, Iterable<String> refIds, {String? excluding}) async {
  final col = team.teamDoc.collection('ledger');
  for (final id in refIds) {
    col.doc('${id}_common');
  }
  final snap = await col.get();
  var sum = 0;
  for (final d in snap.docs) {
    final m = d.data();
    if (m['playerId'] != null || (excluding != null && m['refId'] == excluding)) continue;
    if (!['commonIn', 'commonOut', 'adjust'].contains(m['type'])) continue;
    sum += (m['amount'] as num).toInt();
  }
  return sum;
}

int _sum(Iterable<int> xs) => xs.fold(0, (a, b) => a + b);

/// Tiền đã trừ vào số dư theo từng người, loại [type] (cộng dồn các dòng).
Map<String, int> _charged(List<LedgerEntry> rows, LedgerType type) {
  final m = <String, int>{};
  for (final e in rows.where((e) => e.type == type)) {
    m[e.playerId!] = (m[e.playerId!] ?? 0) - e.amount;
  }
  return m;
}

Map<String, int> _nonZero(Map<String, int> m) => {
      for (final e in m.entries)
        if (e.value != 0) e.key: e.value,
    };

/// Buổi đã chốt [s] và sổ quỹ khớp nhau đúng như người dùng đọc: Tổng kết tính
/// đúng từ danh sách và nước đã ghi; "Sân" / "Nước" từng người = số đã trừ vào
/// số dư; người chơi + quỹ chung + khách trả đúng tiền sân.
void _expectSettled(Session s, List<LedgerEntry> rows, {String at = ''}) {
  expect(s.status, SessionStatus.closed, reason: at);
  final st = s.settlement;
  final again = Settlement.computeSession(
      session: s.pruneCompanionDrinks(), commonFundAvailable: st.commonUsed);
  expect(_nonZero(st.courtPerPlayer), _nonZero(again.courtPerPlayer),
      reason: '$at tiền sân lưu trong buổi theo đúng danh sách');
  expect(_nonZero(st.drinkPerPlayer), _nonZero(again.drinkPerPlayer),
      reason: '$at tiền nước lưu trong buổi theo đúng nước đã ghi');
  expect(_charged(rows, LedgerType.court), _nonZero(st.courtPerPlayer),
      reason: '$at Tổng kết "Sân" = số đã trừ vào số dư');
  expect(_charged(rows, LedgerType.drink), _nonZero(st.drinkPerPlayer),
      reason: '$at Tổng kết "Nước" = số đã trừ vào số dư');
  final common = -_sum(rows.where((e) => e.type == LedgerType.commonOut).map((e) => e.amount));
  expect(common, st.commonUsed, reason: '$at quỹ chung chi đúng một lần');
  expect(_sum(_charged(rows, LedgerType.court).values) + common + st.guestCash, s.courtFee,
      reason: '$at người chơi + quỹ chung + khách trả đúng tiền sân');
}

/// Tiền cả nhóm như người dùng đọc: quỹ chung không âm (lúc đầu không âm) và
/// từng buổi đã chốt [ids] khớp sổ quỹ ([_expectSettled]).
Future<void> _expectMoney(WidgetTester t, FakeTeam team, List<String> ids,
    {String at = ''}) async {
  final fund = (await t.runAsync(() => _fund(team, ids)))!;
  expect(fund, greaterThanOrEqualTo(0), reason: '$at quỹ chung không bị tiêu hai lần');
  for (final id in ids) {
    _expectSettled(await team.session(t, id), await _rows(t, team, id), at: '$at $id:');
  }
}

/// Hai máy quản trị lưu cùng buổi [id]: lệnh [court] của máy ở sân tới máy chủ
/// SAU việc [home] của máy kia. Không máy nào mở app (máy của harness chỉ xem).
Future<void> _race(WidgetTester t, FakeTeam team, String id, Session? Function(Session) court,
    Future<void> Function() home) async {
  await t.runAsync(() async {
    final phone = _Phone(team.db, 'SÂN');
    final atServer = Completer<void>();
    final built = Completer<void>();
    phone
      ..lateFirst = atServer
      ..lateBuilt = built;
    final save = phone.editSessionFresh(id, court);
    await built.future;
    await home();
    atServer.complete();
    expect(await save, isNotNull);
    await _wait(50);
  });
  await team.settle(t);
}

/// Bảy buổi cũ đã chốt Đức có chơi (cùng s0 là tám buổi).
Future<void> _eightSessionsWithDuc(WidgetTester t, FakeTeam team) async {
  final base = (await team.session(t, 's0')).date;
  await t.runAsync(() async {
    for (var i = 0; i < 7; i++) {
      final d = base.subtract(Duration(days: 7 * (i + 1)));
      await team.repo.saveAndSettleSession(Session(
        id: 'h$i',
        title: 'Buổi cũ $i',
        date: d,
        status: SessionStatus.closed,
        courtFee: 300000,
        playerIds: const ['p0', 'p1', 'p5', 'p6'],
        votes: const {'p0': true, 'p1': true, 'p5': true, 'p6': true},
        createdAt: d,
      ));
    }
  });
  await team.settle(t, rounds: 5);
}

void main() {
  setUp(() => _atomic = _Atomic());

  group('giới hạn số lần sửa chỉ chặn lần sửa không làm buổi khớp lại', () {
    testWidgets('một tối hai máy quản trị cùng ghi nước vào buổi đã chốt, lệnh của máy ở sân tới '
        'muộn mỗi lượt: lượt nào cũng được sửa, tiền khớp tới lượt cuối', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone court, home;
      late TeamStore courtStore, homeStore;
      await t.runAsync(() async {
        court = _Phone(team.db, 'SÂN');
        home = _Phone(team.db, 'NHÀ');
        courtStore = await _open(court);
        homeStore = await _open(home);
      });
      addTearDown(() {
        courtStore.dispose();
        homeStore.dispose();
      });
      for (var round = 1; round <= 10; round++) {
        await t.runAsync(() async {
          final atServer = Completer<void>();
          final built = Completer<void>();
          court
            ..lateFirst = atServer
            ..lateBuilt = built;
          // Máy ở sân +1 Revive (lệnh còn trên đường), máy ở nhà +1 nước suối.
          final save = courtStore.editSession('s0', _plusOne('p${round % 3}', 'd1', 12000));
          await built.future;
          expect(await homeStore.editSession('s0', _plusOne('p${3 + round % 3}', 'd2', 8000)),
              isTrue);
          atServer.complete();
          expect(await save, isTrue);
          await _wait(400);
        });
        await _expectMoney(t, team, ['s0'], at: 'lượt $round:');
      }
      expect(court.results.where((r) => r == RepairResult.wrote).length +
              home.results.where((r) => r == RepairResult.wrote).length,
          greaterThanOrEqualTo(10),
          reason: 'mỗi lượt lệch đều được sửa');
    }, variant: ios);

    testWidgets('lần kiểm trên máy chủ thấy đã khớp (sổ quỹ về máy chậm hơn buổi) không tính là '
        'một lần sửa: sau nhiều lần như vậy, lần lệch thật vẫn được sửa', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _LaggingLedgerPhone phone;
      late TeamStore store;
      await t.runAsync(() async {
        phone = _LaggingLedgerPhone(team.db, 'QUẢN LÝ');
        store = await _open(phone);
        final other = _Phone(team.db, 'MÁY KHÁC');
        // Máy khác lưu buổi bình thường bốn lần: máy chủ khớp, máy này trông lệch.
        for (var i = 0; i < 4; i++) {
          expect(await other.editSessionFresh('s0', _plusOne('p$i', 'd2', 8000)), isNotNull);
          await _wait(150);
        }
      });
      addTearDown(store.dispose);
      expect(phone.results.length, greaterThanOrEqualTo(4));
      expect(phone.results, everyElement(RepairResult.consistent));
      expect(phone.writes, 0);
      // Lần lệch thật: lệnh muộn ghi thêm Revive cho Cường mà không tính lại tiền.
      await t.runAsync(() async {
        await _lateDrink(team, 's0', 'p2', 'd1');
        await _wait(400);
      });
      expect(phone.results, contains(RepairResult.wrote));
      expect(phone.writes, 1);
      final s0 = await team.session(t, 's0');
      expect(s0.settlement.drinkPerPlayer['p2'], 12000 + 8000, reason: 'Revive + nước suối');
      await _expectMoney(t, team, ['s0']);
    }, variant: ios);

    testWidgets('máy chủ từ chối lần sửa thật (bản trong máy trông đã khớp tới lúc bị trả lại): '
        'vẫn chỉ sửa 3 lần, không sửa mãi', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _RejectedPhone phone;
      late TeamStore store;
      await t.runAsync(() async {
        phone = _RejectedPhone(team.db, 'QUẢN LÝ');
        store = await _open(phone);
        await _lateDrink(team, 's0', 'p2', 'd1');
        await _wait(2000);
      });
      addTearDown(store.dispose);
      expect(phone.writes, 3);
    }, variant: ios);
  });

  group('lần sửa ngầm không tiêu quỹ chung hai lần', () {
    for (var run = 1; run <= 3; run++) {
      testWidgets('xoá Đức (chơi s0 và buổi B mới hơn) lúc máy quản trị khác đang mở app, hai máy '
          'cùng đọc quỹ chung trước khi lệnh của bên kia tới (lần $run): quỹ chung không âm',
          (t) async {
        final team = await FakeTeam.create(t, admin: false);
        final s0 = await team.session(t, 's0');
        await t.runAsync(() async {
          await team.repo.saveAndSettleSession(Session(
            id: 'zz',
            title: 'Buổi B',
            date: s0.date.add(const Duration(days: 3)),
            status: SessionStatus.closed,
            courtFee: 300000,
            playerIds: const ['p0', 'p5', 'p6', 'p8'],
            votes: const {'p0': true, 'p5': true, 'p6': true, 'p8': true},
            createdAt: s0.date,
          ));
          // Nộp thêm quỹ chung SAU khi các buổi đã tính: s0 dùng 300.000đ / 400.000đ,
          // B không dùng gì, quỹ chung còn 100.000đ.
          await team.repo.addCommonFund(amount: 100000, note: 'nộp thêm');
        });
        await team.settle(t, rounds: 5);
        expect((await team.session(t, 'zz')).settlement.commonUsed, 0);
        expect(await t.runAsync(() => _fund(team, ['s0', 'zz'])), 100000);
        late _Phone deleting, observer;
        late TeamStore observerStore;
        var overlap = true;
        await t.runAsync(() async {
          deleting = _Phone(team.db, 'ĐANG XOÁ');
          observer = _Phone(team.db, 'MÁY KHÁC');
          observerStore = await _open(observer);
          // Mạng chậm: mỗi máy đã đọc quỹ chung và dựng xong lệnh (máy xoá: s0, máy
          // kia: B) trước khi lệnh của bên kia tới máy chủ. Máy kia kiểm B trước
          // (buổi mới hơn), s0 sau.
          final deletingBuilt = Completer<void>();
          final observerBuilt = Completer<void>();
          Future<void> both(Completer<void> mine, Completer<void> other) async {
            if (mine.isCompleted) return;
            mine.complete();
            await other.future.timeout(const Duration(seconds: 1), onTimeout: () {
              overlap = false;
            });
          }

          deleting.beforeCommit = (s) async {
            if (s == 's0') await both(deletingBuilt, observerBuilt);
          };
          observer
            ..beforeCommit = (s) async {
              if (s == 'zz') await both(observerBuilt, deletingBuilt);
            }
            ..beforeCheck = (id) async {
              if (id == 's0') {
                await observerBuilt.future.timeout(const Duration(seconds: 1), onTimeout: () {});
              }
            };
          await deleting.queuePlayerDelete('p5').acked;
          await _wait(600);
        });
        addTearDown(observerStore.dispose);
        expect(overlap, isTrue, reason: 'hai máy cùng đọc quỹ chung trước khi ghi');
        expect(observer.results, contains(RepairResult.wrote),
            reason: 'máy kia đã tính lại B cùng lúc');
        await _expectMoney(t, team, ['s0', 'zz']);
        expect((await team.session(t, 's0')).mentions('p5'), isFalse);
        expect((await team.session(t, 'zz')).mentions('p5'), isFalse);
      }, variant: ios);
    }

    testWidgets('lần sửa ngầm giữ số quỹ chung buổi đang dùng (chỉ trả bớt, không lấy thêm), lần '
        'sửa buổi bình thường sau đó mới dùng cả quỹ chung đang có', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      expect((await team.session(t, 's0')).settlement.commonUsed, 300000);
      await t.runAsync(() async {
        await team.repo.addCommonFund(amount: 100000, note: 'nộp thêm');
        await _lateDrink(team, 's0', 'p2', 'd1');
      });
      expect(await t.runAsync(() => _Phone(team.db, 'QUẢN LÝ').repairClosedSession('s0')),
          RepairResult.wrote);
      var s0 = await team.session(t, 's0');
      expect(s0.settlement.drinkPerPlayer['p2'], 12000);
      expect(s0.settlement.commonUsed, 300000, reason: 'không lấy thêm 100.000đ vừa nộp');
      expect(await t.runAsync(() => _fund(team, ['s0'])), 100000);
      await _expectMoney(t, team, ['s0']);
      // Quản lý sửa buổi (thêm 1 nước suối): tính lại với cả quỹ chung đang có.
      expect(await t.runAsync(() => _Phone(team.db, 'QUẢN LÝ')
          .editSessionFresh('s0', _plusOne('p3', 'd2', 8000))), isNotNull);
      s0 = await team.session(t, 's0');
      expect(s0.settlement.commonUsed, 400000);
      expect(await t.runAsync(() => _fund(team, ['s0'])), 0);
      await _expectMoney(t, team, ['s0']);
    }, variant: ios);

    /// Tiền buổi [id] sau khi sửa đúng bằng số tính lại với cả quỹ chung đang có
    /// (như trước khi giới hạn quỹ chung của lần sửa ngầm): giới hạn không đổi gì.
    Future<void> expectUncapped(WidgetTester t, FakeTeam team, String id) async {
      final s = await team.session(t, id);
      final fund = (await t.runAsync(() => _fund(team, ['s0', 's1', 's2'], excluding: id)))!;
      final again =
          Settlement.computeSession(session: s.pruneCompanionDrinks(), commonFundAvailable: fund);
      expect(s.settlement.commonUsed, again.commonUsed);
      expect(_nonZero(s.settlement.courtPerPlayer), _nonZero(again.courtPerPlayer));
      expect(_nonZero(s.settlement.drinkPerPlayer), _nonZero(again.drinkPerPlayer));
      await _expectMoney(t, team, [id]);
    }

    Future<void> repaired(WidgetTester t, FakeTeam team, String id) async {
      expect(await t.runAsync(() => _Phone(team.db, 'QUẢN LÝ').repairClosedSession(id)),
          RepairResult.wrote);
      await team.settle(t);
    }

    testWidgets('các lần lệch đã biết vẫn được sửa ra đúng số như trước: R3 (chai ghi lúc còn '
        '"đang vote", máy khác tự chốt)', (t) async {
      final team = await FakeTeam.create(t, admin: false, extra: _s1Expired);
      final anBefore = team.store.balanceOf('p0');
      await _race(t, team, 's1', _plusOne('p0', 'd1', 12000), () async {
        expect(await _Phone(team.db, 'NHÀ').editSessionFresh('s1', _autoClose, serverOnly: true),
            isNotNull);
      });
      await repaired(t, team, 's1');
      await expectUncapped(t, team, 's1');
      expect(team.store.balanceOf('p0'), anBefore - 90000 - 12000);
    }, variant: ios);

    testWidgets('... R1b (máy kia tích thêm Ánh): 7 người chia 100.000đ', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p0', 'd1', 12000), () async {
        expect(await _Phone(team.db, 'NHÀ').editSessionFresh('s0', _tick('p6', true)),
            isNotNull);
      });
      await repaired(t, team, 's0');
      await expectUncapped(t, team, 's0');
      final st = (await team.session(t, 's0')).settlement;
      expect(st.commonUsed, 300000);
      expect(_nonZero(st.courtPerPlayer), {
        for (final p in ['p0', 'p1', 'p2', 'p3', 'p4']) p: 14286,
        'p5': 14285,
        'p6': 14285,
      });
      expect(st.drinkPerPlayer['p0'], 36000);
    }, variant: ios);

    testWidgets('... R1b biến thể (máy kia sửa số khách = 1)', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p0', 'd1', 12000), () async {
        expect(await _Phone(team.db, 'NHÀ')
            .editSessionFresh('s0', (l) => l.copyWith(guestCount: 1)), isNotNull);
      });
      await repaired(t, team, 's0');
      await expectUncapped(t, team, 's0');
      expect((await team.session(t, 's0')).settlement.guestCash, 57143);
    }, variant: ios);

    testWidgets('... R1 (máy ở sân bỏ tích Đức, máy kia tích Ánh): Ánh không bị trừ tiền',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _tick('p5', false), () async {
        expect(await _Phone(team.db, 'NHÀ').editSessionFresh('s0', _tick('p6', true)),
            isNotNull);
      });
      await repaired(t, team, 's0');
      await expectUncapped(t, team, 's0');
      expect(team.store.balanceOf('p6'), 500000);
    }, variant: ios);

    testWidgets('... R4 (máy kia xoá Đức lúc lệnh của máy ở sân còn trên đường)', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p0', 'd1', 12000), () async {
        await _Phone(team.db, 'NHÀ').queuePlayerDelete('p5').acked;
      });
      await repaired(t, team, 's0');
      await expectUncapped(t, team, 's0');
      expect((await _rows(t, team, 's0')).where((e) => e.playerId == 'p5'), isEmpty);
    }, variant: ios);
  });

  group('lần kiểm chưa đọc được máy chủ (mất mạng) được kiểm lại', () {
    testWidgets('máy quản trị mất mạng đúng lúc lệnh muộn ghi nước vào buổi đã chốt: không ghi gì, '
        'không kiểm liên tục, không tốn lần sửa; có mạng lại thì lượt kiểm mỗi phút sửa buổi',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone phone;
      late TeamStore store;
      late void Function() tick;
      await t.runAsync(() async {
        phone = _Phone(team.db, 'QUẢN LÝ');
        (store, tick) = await _openWithTick(phone);
        phone
          ..offline = true
          ..readDelay = const Duration(milliseconds: 5); // đọc bản trong máy cũng mất vài ms
        await _lateDrink(team, 's0', 'p2', 'd1');
        await _wait(300);
        expect(phone.results, [RepairResult.skipped], reason: 'kiểm một lần, không lặp');
        // Vẫn mất mạng: mỗi lượt kiểm một lần, chỉ đọc bản trong máy.
        for (var i = 0; i < 4; i++) {
          tick();
          await _wait(100);
        }
        expect(phone.results, List.filled(5, RepairResult.skipped));
        expect(phone.writes, 0);
        // Có mạng lại, dữ liệu không đổi: Firestore không báo gì.
        phone.offline = false;
        await _wait(300);
        expect(phone.results.length, 5);
        tick();
        await _wait(300);
      });
      addTearDown(store.dispose);
      expect(phone.results.last, RepairResult.wrote);
      expect(phone.writes, 1);
      final s0 = await team.session(t, 's0');
      expect(s0.settlement.drinkPerPlayer['p2'], 12000, reason: 'Revive của Cường bị trừ tiền');
      await _expectMoney(t, team, ['s0']);
    }, variant: ios);

    testWidgets('... có mạng lại: lần cập nhật kế tiếp của sổ quỹ (nộp quỹ) cũng kiểm lại buổi đó',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone phone;
      late TeamStore store;
      await t.runAsync(() async {
        phone = _Phone(team.db, 'QUẢN LÝ');
        store = await _open(phone);
        phone
          ..offline = true
          ..readDelay = const Duration(milliseconds: 5);
        await _lateDrink(team, 's0', 'p2', 'd1');
        await _wait(300);
        expect(phone.results, [RepairResult.skipped]);
        phone.offline = false;
        await _wait(200);
        expect(phone.results.length, 1);
        await team.repo.deposit(playerId: 'p8', amount: 100000);
        await _wait(300);
      });
      addTearDown(store.dispose);
      expect(phone.results.last, RepairResult.wrote);
      expect((await team.session(t, 's0')).settlement.drinkPerPlayer['p2'], 12000);
      await _expectMoney(t, team, ['s0']);
    }, variant: ios);
  });

  group('lần kiểm không làm chậm lần bấm, không đọc thừa lúc xoá người chơi', () {
    testWidgets('máy ở nhà ghi nước vào buổi đã chốt; máy ở sân (sóng yếu) kiểm lại buổi đó trên '
        'máy chủ nhưng lần bấm +1 kế tiếp vẫn vào bộ nhớ máy ngay, không chờ các lần đọc đó',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone court;
      late TeamStore courtStore, homeStore;
      late Completer<void> gate;
      await t.runAsync(() async {
        court = _Phone(team.db, 'SÂN');
        gate = Completer<void>();
        court.checkGate = gate;
        courtStore = await _open(court);
        homeStore = await _open(_Phone(team.db, 'NHÀ'));
        expect(await homeStore.editSession('s0', _plusOne('p1', 'd2', 8000)), isTrue);
        // Buổi về máy trước sổ quỹ, trông như lệch: máy ở sân kiểm lại, các lần đọc
        // của lần kiểm còn chờ (mạng chậm).
        for (var i = 0; i < 100 && court.gatedReads == 0; i++) {
          await _wait(10);
        }
        expect(court.gatedReads, greaterThan(0));
        final tap = courtStore.editSession('s0', _plusOne('p0', 'd1', 12000));
        await courtStore.editsSent('s0').timeout(const Duration(seconds: 5));
        expect(gate.isCompleted, isFalse, reason: 'lần kiểm vẫn đang chờ đọc');
        gate.complete();
        expect(await tap, isTrue);
        await _wait(300);
      });
      addTearDown(() {
        courtStore.dispose();
        homeStore.dispose();
      });
      expect(court.results, isNotEmpty);
      expect(court.results, everyElement(RepairResult.consistent));
      final s0 = await team.session(t, 's0');
      expect(s0.drinks['p1'], {'d2': 1});
      expect(s0.drinks['p0'], {'d1': 3});
      await _expectMoney(t, team, ['s0']);
    }, variant: ios);

    testWidgets('xoá Đức (đã chơi 8 buổi đã chốt) trên máy quản trị đang mở app: không kiểm lại '
        'buổi nào trong lúc xoá, số lần đọc như máy không tự sửa', (t) async {
      Future<({int reads, int checks, int whileDeleting})> deleteDuc(bool admin) async {
        final team = await FakeTeam.create(t, admin: false);
        await _eightSessionsWithDuc(t, team);
        late _Phone phone;
        late TeamStore store;
        late int reads;
        await t.runAsync(() async {
          phone = _Phone(team.db, 'ĐANG XOÁ');
          store = await _open(phone, admin: admin);
          phone.readDelay = const Duration(milliseconds: 20);
          final before = phone.reads;
          await phone.queuePlayerDelete('p5').acked;
          await _wait(500);
          reads = phone.reads - before;
          phone.readDelay = Duration.zero;
        });
        addTearDown(store.dispose);
        await _expectMoney(t, team, ['s0', for (var i = 0; i < 7; i++) 'h$i']);
        return (reads: reads, checks: phone.checks, whileDeleting: phone.checksWhileDeleting);
      }

      final plain = await deleteDuc(false);
      final admin = await deleteDuc(true);
      expect(plain.checks, 0);
      expect(admin.whileDeleting, 0, reason: 'không kiểm buổi nào trong lúc xoá');
      expect(admin.checks, lessThanOrEqualTo(1));
      expect(admin.reads, lessThanOrEqualTo(plain.reads + 3),
          reason: 'không đọc thừa (tối đa một lần kiểm)');
    }, variant: ios);

    testWidgets('lệnh muộn của máy khác ghi lại nước của Đức vào buổi đã chốt lúc máy này còn đang '
        'xoá Đức (máy chủ chưa nhận hết): xoá xong là máy này kiểm và gỡ ngay', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone phone;
      late TeamStore store;
      await t.runAsync(() async {
        phone = _Phone(team.db, 'ĐANG XOÁ');
        store = await _open(phone);
        final acks = Completer<void>();
        phone.ackGate = acks; // mạng yếu: các bước xoá đã vào máy, máy chủ chưa nhận
        final delete = phone.queuePlayerDelete('p5');
        await delete.applied;
        await _wait(100);
        await _lateDrink(team, 's0', 'p5', 'd1');
        await _wait(300);
        expect(phone.checks, 0, reason: 'đang xoá: để chính lần xoá lo');
        phone.ackGate = null;
        acks.complete();
        await delete.acked;
        await _wait(300);
      });
      addTearDown(store.dispose);
      expect(phone.results, contains(RepairResult.wrote));
      final s0 = await team.session(t, 's0');
      expect(s0.mentions('p5'), isFalse);
      expect((await _rows(t, team, 's0')).where((e) => e.playerId == 'p5'), isEmpty);
      await _expectMoney(t, team, ['s0']);
    }, variant: ios);

    testWidgets('xoá lại Đức lúc lần xoá trước chưa được máy chủ nhận: tới khi cả hai lần xong mới '
        'thôi coi là đang xoá', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await t.runAsync(() async {
        final phone = _Phone(team.db, 'ĐANG XOÁ');
        final first = Completer<void>();
        final second = Completer<void>();
        phone.ackGate = first;
        final a = phone.queuePlayerDelete('p5');
        await a.applied;
        phone.ackGate = second;
        final b = phone.queuePlayerDelete('p5');
        await b.applied;
        first.complete();
        await a.acked;
        await _wait(20);
        expect(phone.isDeletingPlayer('p5'), isTrue, reason: 'lần xoá thứ hai chưa xong');
        second.complete();
        await b.acked;
        await _wait(20);
        expect(phone.isDeletingPlayer('p5'), isFalse);
        expect(phone.isDeletingAnyPlayer, isFalse);
      });
    }, variant: ios);
  });
}
