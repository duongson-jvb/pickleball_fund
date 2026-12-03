// Máy quản trị đang mở app tự sửa buổi đã chốt bị lệch tiền (lệnh của máy sóng
// yếu tới máy chủ muộn). Hai điều người dùng không được gặp nữa:
// - lần sửa ngầm kiểm buổi TRƯỚC lần lưu bình thường của máy quản trị khác (hay
//   lần tính lại lúc xoá người chơi) mà ghi SAU nó: đè số máy kia vừa tính bằng
//   số tính trên bản cũ, với quỹ chung cũ. Người chơi trả phần tiền sân quỹ chung
//   đã trả, quỹ chung còn dư, buổi vẫn khớp nên không ai sửa lại;
// - máy ở sân sửa một mình, người dùng bấm tiếp trước khi lần sửa xong: máy chỉ
//   thấy buổi khớp lúc đang bận, sau 3 lần lệch là thôi sửa, chai nước ghi ở lần
//   lệch cuối tối đó không bị trừ tiền.
// ignore_for_file: subtype_of_sealed_class
import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/services/settlement.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';

import 'support/harness.dart';

// ------------------------------------------------ máy chủ ghi cả lệnh một lần
/// Máy chủ giả trên Firestore giả, giống máy chủ thật ở hai chỗ:
/// - một lệnh (batch) ghi cả một lần: không lần đọc nào gặp lệnh ghi dở, các
///   lệnh ghi lần lượt (Firestore giả ghi từng mục qua nhiều nhịp);
/// - mọi tài liệu lệnh ghi được gọi lại `.doc()` trước khi ghi: Firestore giả
///   giấu khỏi truy vấn tài liệu bị xoá rồi ghi lại qua tham chiếu tạo trước lúc
///   xoá, máy chủ thật vẫn hiện.
class _Server {
  _Server(this.db);
  final FirebaseFirestore db;
  int _readers = 0;
  bool _writing = false;
  final _waiters = <Completer<void>>[];

  Future<void> _turn() {
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  void _wake() {
    final waiters = List.of(_waiters);
    _waiters.clear();
    for (final c in waiters) {
      c.complete();
    }
  }

  Future<T> read<T>(Future<T> Function() get) async {
    while (_writing) {
      await _turn();
    }
    _readers++;
    try {
      return await get();
    } finally {
      _readers--;
      _wake();
    }
  }

  Future<void> commit(WriteBatch batch) async {
    while (_writing || _readers > 0) {
      await _turn();
    }
    _writing = true;
    try {
      for (final task in (batch as dynamic).tasks as List) {
        db.doc((task.document as DocumentReference).path);
      }
      await batch.commit();
    } finally {
      _writing = false;
      _wake();
    }
  }
}

/// Mã buổi đang được kiểm lại / sửa ngầm ([_Phone.repairClosedSession]) ở vùng
/// chạy hiện tại.
const _repairOf = #buoiDangSuaNgam;

class _Doc implements DocumentReference<Map<String, dynamic>> {
  _Doc(this.inner, this.phone);
  final DocumentReference<Map<String, dynamic>> inner;
  final _Phone phone;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      phone._read('doc ${inner.id}', () => inner.get(options));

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

class _Query implements Query<Map<String, dynamic>> {
  _Query(this.inner, this.phone, this.what);
  final Query<Map<String, dynamic>> inner;
  final _Phone phone;
  final String what;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      phone._read(what, () => inner.get(options));

  @override
  Stream<QuerySnapshot<Map<String, dynamic>>> snapshots(
          {bool includeMetadataChanges = false,
          ListenSource source = ListenSource.defaultSource}) =>
      inner.snapshots(includeMetadataChanges: includeMetadataChanges, source: source);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _Col implements CollectionReference<Map<String, dynamic>> {
  _Col(this.inner, this.phone, this.kind);
  final CollectionReference<Map<String, dynamic>> inner;
  final _Phone phone;
  final String kind;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) => _Doc(inner.doc(path), phone);

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      phone._read('all $kind', () => inner.get(options));

  @override
  Query<Map<String, dynamic>> orderBy(Object field, {bool descending = false}) =>
      _Query(inner.orderBy(field, descending: descending), phone, '$kind by $field');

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
      bool? isNull}) {
    final q = inner.where(field,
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
        isNull: isNull);
    // Truy vấn theo loại dòng chỉ có một: số dư quỹ chung lúc tính tiền.
    return _Query(q, phone, field == 'type' ? 'fund' : '$kind $field=$isEqualTo');
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

/// Mã buổi chơi mà lệnh [batch] ghi vào (null: lệnh không ghi buổi nào).
String? _sessionOf(WriteBatch batch) {
  for (final task in (batch as dynamic).tasks as List) {
    final path = (task.document as DocumentReference).path;
    if (path.contains('/sessions/')) return path.split('/').last;
  }
  return null;
}

/// Một máy quản trị: kho dữ liệu riêng trên cùng máy chủ giả, đếm lần ghi / lần
/// kiểm lại, giả được sóng yếu, máy chủ xác nhận chậm, máy chủ từ chối lần sửa.
class _Phone extends TeamRepository {
  _Phone(this.server, this.name, {int? seed})
      : rnd = seed == null ? null : Random(seed),
        super(FakeTeam.teamId, firestore: server.db) {
    sendBatch = _send;
  }
  final _Server server;
  final String name;
  final Random? rnd;

  /// Số lệnh ghi đã gửi; trong đó số lệnh của lần sửa ngầm.
  int writes = 0;
  int repairWrites = 0;

  /// Kết quả các lần kiểm lại, theo thứ tự xong.
  final results = <RepairResult>[];

  /// Sóng yếu: mỗi lần đọc chậm thêm 0..[jitterMs] ms (theo [rnd]).
  int jitterMs = 0;

  /// Chạy trước một lần đọc ([what] = 'fund': số dư quỹ chung lúc tính tiền).
  Future<void> Function(String what)? beforeRead;

  /// Chạy ngay trước / ngay sau khi lệnh ghi buổi [session] tới máy chủ.
  Future<void> Function(String? session)? beforeCommit;
  void Function(String? session)? afterCommit;

  /// Sóng yếu ở sân: lần lưu bình thường KẾ TIẾP vào bộ nhớ máy ngay (hàng đợi
  /// đi tiếp), tới máy chủ khi cổng này mở; [lateBuilt] xong khi lệnh đó đã dựng.
  Completer<void>? lateGate;
  Completer<void>? lateBuilt;

  /// Máy chủ xác nhận lần lưu bình thường chậm chừng này (lệnh đã vào máy).
  Duration ackDelay = Duration.zero;

  /// Máy chủ xác nhận lần sửa ngầm khi cổng này mở (lệnh đã vào máy).
  Completer<void>? repairAckGate;

  /// Máy chủ từ chối mọi lần sửa ngầm: lệnh vào máy, lỗi về sau, rồi bản trong
  /// máy mới bị trả lại như cũ.
  bool rejectRepairs = false;

  Future<T> _read<T>(String what, Future<T> Function() get) async {
    await beforeRead?.call(what);
    final r = rnd;
    if (r != null && jitterMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: r.nextInt(jitterMs + 1)));
    }
    return server.read(get);
  }

  SentWrite _send(WriteBatch batch) {
    writes++;
    final session = _sessionOf(batch);
    final repair = Zone.current[_repairOf] != null;
    if (repair) repairWrites++;
    if (repair && rejectRepairs) return _rejected(batch);
    Future<void> commit() async {
      await beforeCommit?.call(session);
      await server.commit(batch);
      afterCommit?.call(session);
    }

    final late = lateGate;
    if (late != null && !repair) {
      lateGate = null;
      lateBuilt?.complete();
      return (applied: Future<void>.value(), acked: late.future.then((_) => commit()));
    }
    final done = commit();
    final gate = repair ? repairAckGate : null;
    final delay = repair ? Duration.zero : ackDelay;
    final acked = gate != null
        ? done.then((_) => gate.future)
        : delay > Duration.zero
            ? done.then((_) => Future<void>.delayed(delay))
            : done;
    return (applied: done, acked: acked);
  }

  SentWrite _rejected(WriteBatch batch) {
    final paths = {
      for (final task in (batch as dynamic).tasks as List)
        (task.document as DocumentReference).path,
    };
    final applied = () async {
      final before = <String, Map<String, dynamic>?>{};
      for (final p in paths) {
        before[p] = (await server.db.doc(p).get()).data();
      }
      await server.commit(batch);
      return before;
    }();
    final acked = applied.then<void>((before) async {
      await _wait(50);
      unawaited(Future<void>.delayed(const Duration(milliseconds: 30), () async {
        for (final e in before.entries) {
          final ref = server.db.doc(e.key);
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

  @override
  CollectionReference<Map<String, dynamic>> get ledger => _Col(super.ledger, this, 'ledger');
  @override
  CollectionReference<Map<String, dynamic>> get sessions => _Col(super.sessions, this, 'sessions');
  @override
  CollectionReference<Map<String, dynamic>> get players => _Col(super.players, this, 'players');

  @override
  Future<RepairResult> repairClosedSession(String id) async {
    final r = await runZoned(() => super.repairClosedSession(id), zoneValues: {_repairOf: id});
    results.add(r);
    return r;
  }

  int count(RepairResult r) => results.where((x) => x == r).length;
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// Chờ tới khi [done] đúng, tối đa [ms] ms; trả về [done] lúc thôi chờ.
Future<bool> _until(bool Function() done, {int ms = 2000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!done() && DateTime.now().isBefore(end)) {
    await _wait(5);
  }
  return done();
}

/// Một máy mở app trên kho [repo] (gọi trong `t.runAsync`; nhớ dispose).
Future<TeamStore> _open(TeamRepository repo) async {
  final store = TeamStore(repo, auth: FakeAuth());
  for (var i = 0; i < 200 && !store.isReady; i++) {
    await _wait(10);
  }
  await _wait(50);
  return store;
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

/// Lệnh muộn của máy khác: ghi thêm nước vào buổi mà không tính lại tiền.
Future<void> _lateDrink(FakeTeam team, String sessionId, String pid, String drink) =>
    team.teamDoc.collection('sessions').doc(sessionId).update({
      FieldPath(['drinks', pid, drink]): 1,
    });

// ------------------------------------------------- tiền như người dùng đọc
Future<Session> _session(FakeTeam team, String id) async =>
    Session.fromDoc(await team.teamDoc.collection('sessions').doc(id).get());

/// Các dòng sổ quỹ của [refId] trên máy chủ (gọi lại `.doc()` mọi mã dòng cố
/// định có thể có trước khi hỏi, xem [_Server]).
Future<List<LedgerEntry>> _rows(FakeTeam team, String refId) async {
  final col = team.teamDoc.collection('ledger');
  col.doc('${refId}_common');
  for (var i = 0; i < kPlayerNames.length; i++) {
    col.doc('${refId}_court_p$i');
    col.doc('${refId}_drink_p$i');
  }
  final snap = await col.where('refId', isEqualTo: refId).get();
  return snap.docs.map(LedgerEntry.fromDoc).toList();
}

/// Quỹ chung trên máy chủ (nộp vào trừ mọi khoản đã chi). [refIds]: các buổi có
/// thể có dòng quỹ chung (xem [_rows]).
Future<int> _fund(FakeTeam team, Iterable<String> refIds) async {
  final col = team.teamDoc.collection('ledger');
  for (final id in refIds) {
    col.doc('${id}_common');
  }
  final snap = await col.get();
  var sum = 0;
  for (final d in snap.docs) {
    final m = d.data();
    if (m['playerId'] != null) continue;
    if (!['commonIn', 'commonOut', 'adjust'].contains(m['type'])) continue;
    sum += (m['amount'] as num).toInt();
  }
  return sum;
}

Map<String, int> _nonZero(Map<String, int> m) => {
      for (final e in m.entries)
        if (e.value != 0) e.key: e.value,
    };

bool _sameAmounts(Map<String, int> a, Map<String, int> b) {
  final x = _nonZero(a), y = _nonZero(b);
  return x.length == y.length && x.entries.every((e) => y[e.key] == e.value);
}

/// Mọi chỗ lệch tiền người dùng thấy được ở buổi đã chốt [id] (dữ liệu máy chủ):
/// Tổng kết tính đúng từ danh sách và nước đã ghi; "Sân" / "Nước" từng người =
/// số đã trừ vào số dư; không ai bị trừ tiền sân mà không có tên; người chơi +
/// quỹ chung + khách trả đúng tiền sân.
Future<List<String>> _problems(FakeTeam team, String id) async {
  final s = await _session(team, id);
  if (s.status != SessionStatus.closed) return [];
  final st = s.settlement;
  final out = <String>[];
  final court = <String, int>{};
  final drink = <String, int>{};
  var common = 0;
  for (final e in await _rows(team, id)) {
    final pid = e.playerId;
    if (e.type == LedgerType.commonOut && pid == null) {
      common -= e.amount;
    } else if (e.type == LedgerType.court && pid != null) {
      court[pid] = (court[pid] ?? 0) - e.amount;
    } else if (e.type == LedgerType.drink && pid != null) {
      drink[pid] = (drink[pid] ?? 0) - e.amount;
    } else {
      out.add('$id: dòng lạ ${e.id}');
    }
  }
  final again = Settlement.computeSession(
      session: s.pruneCompanionDrinks(), commonFundAvailable: st.commonUsed);
  if (again.commonUsed != st.commonUsed) out.add('$id: quỹ chung đã dùng không tính lại được');
  if (!_sameAmounts(again.courtPerPlayer, st.courtPerPlayer)) {
    out.add('$id: Tổng kết Sân ${_nonZero(st.courtPerPlayer)} '
        '!= theo danh sách ${_nonZero(again.courtPerPlayer)}');
  }
  if (!_sameAmounts(again.drinkPerPlayer, st.drinkPerPlayer)) {
    out.add('$id: Tổng kết Nước ${_nonZero(st.drinkPerPlayer)} '
        '!= nước đã ghi ${_nonZero(again.drinkPerPlayer)}');
  }
  if (!_sameAmounts(court, st.courtPerPlayer)) {
    out.add('$id: tiền sân đã trừ ${_nonZero(court)} != Tổng kết ${_nonZero(st.courtPerPlayer)}');
  }
  if (!_sameAmounts(drink, again.drinkPerPlayer)) {
    out.add('$id: tiền nước đã trừ ${_nonZero(drink)} != nước đã ghi '
        '${_nonZero(again.drinkPerPlayer)}');
  }
  if (common != st.commonUsed) out.add('$id: quỹ chung chi $common != đã dùng ${st.commonUsed}');
  final listed = s.seatHolders.toSet();
  for (final pid in _nonZero(court).keys) {
    if (!listed.contains(pid)) out.add('$id: $pid bị trừ tiền sân mà không có tên');
  }
  if (s.courtFee > 0 && st.participants > 0) {
    final paid = court.values.fold(0, (a, b) => a + b) + common + st.guestCash;
    if (paid != s.courtFee) out.add('$id: thu $paid != tiền sân ${s.courtFee}');
  }
  return out;
}

/// Như [_problems] cho các buổi [ids], thêm: quỹ chung không âm.
Future<List<String>> _allProblems(FakeTeam team, List<String> ids) async {
  final out = <String>[];
  for (final id in ids) {
    out.addAll(await _problems(team, id));
  }
  final fund = await _fund(team, ids);
  if (fund < 0) out.add('quỹ chung âm: $fund');
  return out;
}

void main() {
  group('lần sửa ngầm không ghi đè lần lưu mới hơn của máy khác', () {
    testWidgets('máy quản trị khác đang sửa ngầm s0 (lệnh muộn để chai Revive của Cường chưa trừ '
        'tiền), đã kiểm buổi mà chưa ghi, thì máy A lưu s0 bình thường (+1 nước suối cho Bình, '
        'sau khi nộp thêm quỹ chung): lần sửa ngầm thôi, quỹ chung trả hết tiền sân', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone observer;
      late TeamStore observerStore;
      await t.runAsync(() async {
        // Quỹ chung còn 100.000đ: s0 đang dùng 300.000đ trên 400.000đ tiền sân.
        await team.repo.addCommonFund(amount: 100000, note: 'nộp thêm');
        await _wait(50);
        final server = _Server(team.db);
        observer = _Phone(server, 'MÁY KHÁC');
        final a = _Phone(server, 'A');
        observerStore = await _open(observer);
        final checked = Completer<void>();
        final release = Completer<void>();
        observer.beforeRead = (what) async {
          if (what == 'fund' && Zone.current[_repairOf] == 's0' && !checked.isCompleted) {
            checked.complete();
            await release.future;
          }
        };
        await _lateDrink(team, 's0', 'p2', 'd1');
        // Lần sửa ngầm đã kiểm s0 (thấy lệch) trong hàng đợi, đang đọc quỹ chung.
        await checked.future.timeout(const Duration(seconds: 3));
        expect(await a.editSessionFresh('s0', _plusOne('p1', 'd2', 8000)), isNotNull);
        final saved = await _session(team, 's0');
        expect(saved.settlement.commonUsed, 400000, reason: 'lần lưu của A dùng cả quỹ chung');
        expect(await _problems(team, 's0'), isEmpty);
        release.complete();
        await _wait(600);
      });
      addTearDown(observerStore.dispose);
      expect(observer.repairWrites, 0, reason: 'không ghi đè lần lưu của A');
      expect(observer.count(RepairResult.skipped), 1, reason: 'thôi một lần, không kiểm lặp');
      final s0 = await team.session(t, 's0');
      expect(s0.settlement.commonUsed, 400000);
      expect(_nonZero(s0.settlement.courtPerPlayer), isEmpty,
          reason: 'không ai phải trả tiền sân quỹ chung đã trả');
      expect(s0.settlement.drinkPerPlayer['p2'], 12000, reason: 'Revive của Cường');
      expect(s0.settlement.drinkPerPlayer['p1'], 8000, reason: 'nước suối của Bình');
      expect(await t.runAsync(() => _fund(team, ['s0'])), 0);
      expect(await t.runAsync(() => _allProblems(team, ['s0'])), isEmpty);
    }, variant: ios);

    testWidgets('xoá Đức lúc máy quản trị khác đang mở app: máy kia kiểm s0 (còn Đức) rồi mới tới '
        'lượt ghi, sau khi máy xoá đã tính lại s0 với cả quỹ chung: không ghi đè, quỹ chung trả '
        'hết tiền sân', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone deleting, observer;
      late TeamStore observerStore;
      late Completer<void> observerChecked;
      await t.runAsync(() async {
        await team.repo.addCommonFund(amount: 100000, note: 'nộp thêm');
        await _wait(50);
        final server = _Server(team.db);
        deleting = _Phone(server, 'ĐANG XOÁ');
        observer = _Phone(server, 'MÁY KHÁC');
        observerStore = await _open(observer);
        // Mạng chậm: lần sửa ngầm của máy kia đã kiểm s0 (Đức đã bị xoá mà s0 còn
        // nhắc tới) trước khi lệnh tính lại s0 của máy xoá tới máy chủ, và đọc lại
        // s0 sau khi lệnh đó tới.
        observerChecked = Completer<void>();
        final deletingWrote = Completer<void>();
        observer.beforeRead = (what) async {
          if (what == 'fund' && Zone.current[_repairOf] == 's0' && !observerChecked.isCompleted) {
            observerChecked.complete();
            await deletingWrote.future.timeout(const Duration(seconds: 2), onTimeout: () {});
          }
        };
        deleting
          ..beforeCommit = (s) async {
            if (s == 's0' && !deletingWrote.isCompleted) {
              await observerChecked.future.timeout(const Duration(seconds: 2), onTimeout: () {});
            }
          }
          ..afterCommit = (s) {
            if (s == 's0' && !deletingWrote.isCompleted) deletingWrote.complete();
          };
        await deleting.queuePlayerDelete('p5').acked;
        await _wait(600);
      });
      addTearDown(observerStore.dispose);
      expect(observerChecked.isCompleted, isTrue, reason: 'máy kia đã kiểm s0 trước lần tính lại');
      expect(observer.repairWrites, 0, reason: 'không ghi đè lần tính lại của máy xoá');
      final s0 = await team.session(t, 's0');
      expect(s0.mentions('p5'), isFalse);
      expect(s0.settlement.commonUsed, 400000, reason: 'như máy xoá tính: dùng cả quỹ chung');
      expect(await t.runAsync(() => _fund(team, ['s0'])), 0);
      expect((await t.runAsync(() => _rows(team, 's0')))!.where((e) => e.playerId == 'p5'),
          isEmpty);
      expect(await t.runAsync(() => _allProblems(team, ['s0'])), isEmpty);
    }, variant: ios);

    // Bốn buổi đã chốt Đức có chơi; quỹ chung còn 250.000đ (s0 đã dùng 300.000đ, các buổi
    // khác chưa dùng gì), buổi nào cũng cần nhiều hơn thế.
    Future<void> fourSessionsWithDuc(FakeTeam team) async {
      final s0 = await _session(team, 's0');
      Future<void> closed(String id, int daysAgo, List<String> ids, int fee, {int guests = 0}) =>
          team.repo.saveAndSettleSession(Session(
            id: id,
            title: 'Buổi $id',
            date: s0.date.subtract(Duration(days: daysAgo)),
            status: SessionStatus.closed,
            courtFee: fee,
            guestCount: guests,
            playerIds: ids,
            votes: {for (final p in ids) p: true},
            createdAt: s0.date,
          ));
      await closed('zz', -3, const ['p0', 'p5', 'p6', 'p8'], 300000);
      await closed('h1', 7, const ['p1', 'p5', 'p6'], 240000, guests: 1);
      await closed('h2', 14, const ['p2', 'p5', 'p8', 'p9'], 360000);
      await team.repo.addCommonFund(amount: 250000, note: 'nộp thêm');
      await _wait(80);
    }

    // Không đòi quỹ chung dùng hết ở đây: máy khác gỡ Đức khỏi một buổi trước khi máy
    // xoá tới buổi đó thì lần sửa ngầm không lấy thêm quỹ chung (đã chấp nhận), và lệnh
    // của máy xoá tới máy chủ đúng giữa lúc lần sửa ngầm đọc lại buổi và lúc nó ghi thì
    // vẫn bị đè (chỉ giao dịch Firestore mới chặn được). Lần lưu tới trước lúc đọc lại
    // thì không bị đè: xem hai test đầu. Ở đây: lần sửa bị bỏ vẫn được kiểm lại sau.
    for (var seed = 1; seed <= 4; seed++) {
      testWidgets('xoá Đức (4 buổi đã chốt) lúc 3 máy quản trị cùng mở app, mạng chậm ngẫu nhiên '
          '(lần $seed): quỹ chung không âm, buổi nào cũng khớp, không còn Đức', (t) async {
        final team = await FakeTeam.create(t, admin: false);
        const ids = ['s0', 'zz', 'h1', 'h2'];
        final stores = <TeamStore>[];
        await t.runAsync(() async {
          await fourSessionsWithDuc(team);
          final server = _Server(team.db);
          final deleting = _Phone(server, 'ĐANG XOÁ', seed: seed * 7)..jitterMs = 25;
          for (final phone in [
            deleting,
            _Phone(server, 'MÁY 1', seed: seed * 7 + 1)..jitterMs = 25,
            _Phone(server, 'MÁY 2', seed: seed * 7 + 2)..jitterMs = 25,
          ]) {
            stores.add(await _open(phone));
          }
          await deleting.queuePlayerDelete('p5').acked;
          await _wait(2000);
        });
        addTearDown(() {
          for (final s in stores) {
            s.dispose();
          }
        });
        expect(await t.runAsync(() => _allProblems(team, ids)), isEmpty);
        for (final id in ids) {
          expect((await team.session(t, id)).mentions('p5'), isFalse, reason: id);
          expect((await t.runAsync(() => _rows(team, id)))!.where((e) => e.playerId == 'p5'),
              isEmpty,
              reason: id);
        }
      }, variant: ios);
    }

    testWidgets('buổi đã chốt lưu từ bản cũ, thiếu ngày tạo (đọc ra giờ hiện tại, mỗi lần một '
        'khác): bị lệch thì vẫn được sửa, không bị bỏ qua mãi', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone phone;
      late TeamStore store;
      await t.runAsync(() async {
        await team.teamDoc.collection('sessions').doc('s0').update({
          'createdAt': FieldValue.delete(),
        });
        phone = _Phone(_Server(team.db), 'QUẢN LÝ');
        store = await _open(phone);
        await _lateDrink(team, 's0', 'p2', 'd1');
        await _until(() => phone.results.contains(RepairResult.wrote), ms: 1000);
        await _wait(100);
      });
      addTearDown(store.dispose);
      expect(phone.count(RepairResult.skipped), 0, reason: 'hai lần đọc buổi không đổi là một');
      expect(phone.count(RepairResult.wrote), 1);
      expect((await team.session(t, 's0')).settlement.drinkPerPlayer['p2'], 12000);
      expect(await t.runAsync(() => _allProblems(team, ['s0'])), isEmpty);
    }, variant: ios);
  });

  group('máy ở sân sửa một mình, người dùng bấm liền tay', () {
    testWidgets('mỗi lượt máy ở nhà ghi nước rồi tắt app, lệnh của máy ở sân tới sau (lệch); người '
        'ở sân bấm tiếp lúc lần sửa ngầm chưa được máy chủ xác nhận: cả 5 lần lệch đều được sửa',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone court;
      late TeamStore courtStore;
      const rounds = 5;
      await t.runAsync(() async {
        final server = _Server(team.db);
        court = _Phone(server, 'SÂN');
        final home = _Phone(server, 'NHÀ');
        courtStore = await _open(court);
        var gate = Completer<void>();
        var built = Completer<void>();
        court
          ..lateGate = gate
          ..lateBuilt = built;
        var tap = courtStore.editSession('s0', _plusOne('p0', 'd1', 12000));
        await built.future;
        for (var round = 1; round <= rounds; round++) {
          expect(await home.editSessionFresh('s0', _plusOne('p${3 + round % 3}', 'd2', 8000)),
              isNotNull);
          final repairAcked = Completer<void>();
          court.repairAckGate = repairAcked;
          gate.complete();
          expect(await tap, isTrue);
          // Máy ở sân thấy lệch và sửa: lệnh sửa đã vào máy, máy chủ chưa xác nhận.
          await _until(() => court.repairWrites >= round, ms: 1000);
          if (round < rounds) {
            gate = Completer<void>();
            built = Completer<void>();
            court
              ..lateGate = gate
              ..lateBuilt = built;
            tap = courtStore.editSession('s0', _plusOne('p${round % 3}', 'd1', 12000));
            await built.future;
          }
          court.repairAckGate = null;
          repairAcked.complete();
          await _wait(50);
        }
        await _wait(500);
      });
      addTearDown(courtStore.dispose);
      expect(court.count(RepairResult.wrote), rounds, reason: 'lần lệch nào cũng được sửa');
      expect(await t.runAsync(() => _allProblems(team, ['s0'])), isEmpty);
    }, variant: ios);

    for (final gapMs in [30, 120, 600]) {
      testWidgets('8 lượt, mỗi lượt máy ở nhà mở app ghi nước rồi tắt, lệnh của máy ở sân tới sau; '
          'lượt sau bắt đầu $gapMs ms sau lượt trước: lần lệch cuối vẫn được sửa', (t) async {
        final team = await FakeTeam.create(t, admin: false);
        late _Phone court;
        late TeamStore courtStore;
        final wrongAfterQuiet = <int>[];
        await t.runAsync(() async {
          final server = _Server(team.db);
          court = _Phone(server, 'SÂN', seed: gapMs)..jitterMs = 10;
          courtStore = await _open(court);
          for (var round = 1; round <= 8; round++) {
            final gate = Completer<void>();
            final built = Completer<void>();
            court
              ..lateGate = gate
              ..lateBuilt = built;
            final save = courtStore.editSession('s0', _plusOne('p${round % 4}', 'd1', 12000));
            await built.future;
            final home = await _open(_Phone(server, 'NHÀ $round'));
            expect(await home.editSession('s0', _plusOne('p${4 + round % 3}', 'd2', 8000)),
                isTrue);
            home.dispose(); // lưu xong là tắt app
            gate.complete();
            expect(await save, isTrue);
            await _wait(gapMs);
            if (gapMs >= 600 && (await _problems(team, 's0')).isNotEmpty) {
              wrongAfterQuiet.add(round);
            }
          }
          await _wait(1500);
        });
        addTearDown(courtStore.dispose);
        expect(wrongAfterQuiet, isEmpty);
        expect(court.count(RepairResult.wrote), greaterThan(3),
            reason: 'giới hạn 3 lần sửa không bị các lần lệch riêng rẽ dùng hết');
        expect(await t.runAsync(() => _allProblems(team, ['s0'])), isEmpty);
      }, variant: ios);
    }

    testWidgets('lệnh muộn của máy khác tới lúc lần bấm của máy này đã vào máy mà máy chủ chưa xác '
        'nhận: lúc đó chưa kiểm, xác nhận xong thì máy này kiểm và sửa buổi', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone phone;
      late TeamStore store;
      await t.runAsync(() async {
        phone = _Phone(_Server(team.db), 'QUẢN LÝ');
        store = await _open(phone);
        phone.ackDelay = const Duration(milliseconds: 400);
        final save = store.editSession('s0', _plusOne('p6', 'd2', 8000));
        await store.editsSent('s0');
        await _wait(50);
        await _lateDrink(team, 's0', 'p2', 'd1');
        await _wait(150);
        expect(store.isSavingSession('s0'), isTrue, reason: 'máy chủ chưa xác nhận lần bấm');
        expect(phone.results, isEmpty, reason: 'đang lưu: chưa kiểm');
        expect(await save, isTrue);
        phone.ackDelay = Duration.zero;
        await _until(() => phone.results.contains(RepairResult.wrote), ms: 1000);
        await _wait(100);
      });
      addTearDown(store.dispose);
      expect(phone.count(RepairResult.wrote), 1);
      final s0 = await team.session(t, 's0');
      expect(s0.settlement.drinkPerPlayer['p2'], 12000, reason: 'Revive của Cường');
      expect(s0.settlement.drinkPerPlayer['p6'], 8000, reason: 'nước suối của Ánh');
      expect(await t.runAsync(() => _allProblems(team, ['s0'])), isEmpty);
    }, variant: ios);

    testWidgets('máy chủ từ chối mọi lần sửa ngầm của máy này, người dùng máy này vẫn lưu buổi '
        'bình thường được giữa các lần lệch (máy chủ xác nhận chậm): mỗi buổi vẫn chỉ sửa 3 lần',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late _Phone phone;
      late TeamStore store;
      await t.runAsync(() async {
        phone = _Phone(_Server(team.db), 'QUẢN LÝ')..rejectRepairs = true;
        store = await _open(phone);
        for (var round = 1; round <= 3; round++) {
          await _lateDrink(team, 's0', 'p$round', 'd3');
          await _wait(600);
          // Lần lưu của người dùng tới máy chủ, máy chủ xác nhận chậm: buổi khớp trong
          // máy lúc còn đang lưu.
          phone.ackDelay = const Duration(milliseconds: 200);
          expect(await store.editSession('s0', _plusOne('p6', 'd2', 8000)), isTrue);
          phone.ackDelay = Duration.zero;
          await _wait(200);
        }
      });
      addTearDown(store.dispose);
      expect(phone.repairWrites, 3);
    }, variant: ios);
  });
}
