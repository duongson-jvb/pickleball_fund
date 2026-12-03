// Buổi đã chốt bị lệch tiền vì lệnh ghi của một máy quản trị tới máy chủ muộn
// (sóng yếu / mất mạng ở sân) trong lúc máy khác chốt buổi, sửa danh sách hay
// xoá người chơi. Lệnh ghi lúc mất mạng không kèm điều kiện về nội dung được,
// nên máy quản trị kiểm lại buổi sau khi lệnh đã tới máy chủ và tính lại nếu lệch.
// ignore_for_file: subtype_of_sealed_class
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/services/settlement.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';

import 'support/harness.dart';

TeamRepository _online(FakeTeam team) =>
    TeamRepository(FakeTeam.teamId, firestore: team.db)..sendBatch = FakeTeam.fakeSend;

/// Firestore giả có lỗi: tài liệu bị xoá rồi ghi lại qua tham chiếu tạo TRƯỚC
/// lúc xoá (lệnh của máy ở sân dựng trước khi máy kia xoá) có dữ liệu nhưng
/// không hiện trong truy vấn / theo dõi cả nhóm; Firestore thật vẫn hiện. Gọi
/// lại `.doc()` đúng các tài liệu lệnh đó ghi, trước khi ghi, để giống máy chủ thật.
void _retouch(FakeTeam team, WriteBatch batch) {
  for (final task in (batch as dynamic).tasks as List) {
    team.db.doc((task.document as DocumentReference).path);
  }
}

/// Sóng yếu ở sân: lệnh ghi ĐẦU TIÊN của [repo] vào bộ nhớ máy ngay (hàng đợi
/// đi tiếp, như iOS) nhưng chỉ tới máy chủ khi [atServer] xong; [built] xong khi
/// lệnh đó đã dựng xong (đã đọc hết những gì cần đọc). Các lệnh sau ghi bình
/// thường. [rowSets] (nếu có) nhận các dòng sổ quỹ lệnh đó ghi: mã dòng → số tiền.
/// Gọi trong `t.runAsync` (Completer tạo ngoài đó không bao giờ chạy tiếp).
void _lateFirstWrite(FakeTeam team, TeamRepository repo, Completer<void> atServer,
    {Completer<void>? built, Map<String, int>? rowSets}) {
  final send = repo.sendBatch;
  var first = true;
  repo.sendBatch = (batch) {
    if (!first) return send(batch);
    first = false;
    for (final task in (batch as dynamic).tasks as List) {
      final path = (task.document as DocumentReference).path;
      if (path.contains('/ledger/') && '${task.command}'.endsWith('setData')) {
        rowSets?[path.split('/').last] = (task.data as Map)['amount'] as int;
      }
    }
    built?.complete();
    final acked = atServer.future.then((_) {
      _retouch(team, batch);
      return batch.commit();
    });
    return (applied: Future<void>.value(), acked: acked);
  };
}

/// Đếm số lệnh ghi [repo] gửi đi từ lúc gọi.
class _Writes {
  _Writes(TeamRepository repo) {
    final send = repo.sendBatch;
    repo.sendBatch = (batch) {
      count++;
      return send(batch);
    };
  }
  int count = 0;
}

/// Hai máy quản trị lưu cùng một buổi [id]: máy ở sân (sóng yếu) sửa [court],
/// lệnh của nó tới máy chủ SAU lần sửa [home] của máy ở nhà (có mạng). Cả hai
/// chỉ là kho dữ liệu (không mở app), máy của harness không phải quản trị:
/// không ai tự sửa lại buổi.
Future<void> _race(WidgetTester t, FakeTeam team, String id, Session? Function(Session) court,
    Future<void> Function() home) async {
  await t.runAsync(() async {
    final atServer = Completer<void>();
    final built = Completer<void>();
    final phone = _online(team);
    _lateFirstWrite(team, phone, atServer, built: built);
    final save = phone.editSessionFresh(id, court);
    await built.future;
    await home();
    atServer.complete();
    expect(await save, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await team.settle(t);
}

/// Một máy quản trị khác mở app (có mạng): TeamStore riêng trên cùng máy chủ.
/// Gọi trong `t.runAsync`; nhớ `addTearDown(store.dispose)` ở ngoài.
Future<TeamStore> _openAdminPhone(FakeTeam team, [TeamRepository? repo]) async {
  final store = TeamStore(repo ?? _online(team), auth: FakeAuth(admin: true));
  for (var i = 0; i < 100 && !store.isReady; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return store;
}

/// Như nút "+" ở tab Nước (`_DrinksTabState._changeQty`, thêm 1 chai).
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

/// Các dòng sổ quỹ của buổi [refId] trên máy chủ (gọi lại `.doc()` mọi mã dòng
/// cố định có thể có trước khi hỏi, xem [_retouch]).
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

/// Buổi đã chốt [s] và sổ quỹ khớp nhau đúng như người dùng đọc: tiền lưu trong
/// buổi (Tổng kết) tính đúng từ danh sách và nước đã ghi; "Sân" / "Nước" của
/// từng người = số đã trừ vào số dư; người chơi + quỹ chung + khách trả đúng
/// tiền sân; không ai bị trừ tiền sân của buổi mình không có tên.
void _expectSettled(Session s, List<LedgerEntry> rows) {
  expect(s.status, SessionStatus.closed);
  final st = s.settlement;
  final again = Settlement.computeSession(
      session: s.pruneCompanionDrinks(), commonFundAvailable: st.commonUsed);
  expect(_nonZero(st.courtPerPlayer), _nonZero(again.courtPerPlayer),
      reason: 'tiền sân lưu trong buổi theo đúng danh sách');
  expect(_nonZero(st.drinkPerPlayer), _nonZero(again.drinkPerPlayer),
      reason: 'tiền nước lưu trong buổi theo đúng nước đã ghi');
  expect(_charged(rows, LedgerType.court), _nonZero(st.courtPerPlayer),
      reason: 'Tổng kết "Sân" = số đã trừ vào số dư');
  expect(_charged(rows, LedgerType.drink), _nonZero(st.drinkPerPlayer),
      reason: 'Tổng kết "Nước" = số đã trừ vào số dư');
  final common = -_sum(rows.where((e) => e.type == LedgerType.commonOut).map((e) => e.amount));
  expect(common, st.commonUsed, reason: 'quỹ chung chi đúng một lần');
  expect(_sum(_charged(rows, LedgerType.court).values) + common + st.guestCash, s.courtFee,
      reason: 'người chơi + quỹ chung + khách trả đúng tiền sân');
  expect(_charged(rows, LedgerType.court).keys.toSet().difference(s.playerIds.toSet()), isEmpty,
      reason: 'không ai bị trừ tiền sân của buổi mình không có tên');
}

// ------------------------------------------------- đọc chỉ ra bản trong máy
class _CacheQuery implements Query<Map<String, dynamic>> {
  _CacheQuery(this.inner);
  final Query<Map<String, dynamic>> inner;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      inner.get(const GetOptions(source: Source.cache));

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _CacheDoc implements DocumentReference<Map<String, dynamic>> {
  _CacheDoc(this.inner);
  final DocumentReference<Map<String, dynamic>> inner;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      inner.get(const GetOptions(source: Source.cache));

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _CacheCollection implements CollectionReference<Map<String, dynamic>> {
  _CacheCollection(this.inner);
  final CollectionReference<Map<String, dynamic>> inner;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) => _CacheDoc(inner.doc(path));

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      inner.get(const GetOptions(source: Source.cache));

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
      _CacheQuery(inner.where(field,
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
          isNull: isNull));

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

/// Máy mất mạng: đọc bộ dữ liệu [what] ('sessions' / 'ledger' / 'players') chỉ
/// ra bản trong máy (bản đó có thể chưa có lệnh của máy khác).
class _OfflineReads extends TeamRepository {
  _OfflineReads(FirebaseFirestore db, this.what) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }
  final String what;

  @override
  CollectionReference<Map<String, dynamic>> get sessions =>
      what == 'sessions' ? _CacheCollection(super.sessions) : super.sessions;
  @override
  CollectionReference<Map<String, dynamic>> get ledger =>
      what == 'ledger' ? _CacheCollection(super.ledger) : super.ledger;
  @override
  CollectionReference<Map<String, dynamic>> get players =>
      what == 'players' ? _CacheCollection(super.players) : super.players;
}

/// Sổ quỹ mà câu hỏi quỹ chung (ngay sau khi đọc các dòng của buổi, trước khi
/// đọc lại buổi) chạy [before] trước: máy khác làm gì đó đúng lúc đang sửa.
class _HookedQuery implements Query<Map<String, dynamic>> {
  _HookedQuery(this.inner, this.before);
  final Query<Map<String, dynamic>> inner;
  final Future<void> Function() before;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    await before();
    return inner.get(options);
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _HookedLedger implements CollectionReference<Map<String, dynamic>> {
  _HookedLedger(this.inner, this.onCommonFundQuery);
  final CollectionReference<Map<String, dynamic>> inner;
  final Future<void> Function() onCommonFundQuery;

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
    return field == 'type' ? _HookedQuery(q, onCommonFundQuery) : q;
  }

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) => inner.doc(path);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _HookedPhone extends TeamRepository {
  _HookedPhone(FirebaseFirestore db, this.hook) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }
  final Future<void> Function() hook;

  @override
  CollectionReference<Map<String, dynamic>> get ledger => _HookedLedger(super.ledger, hook);
}

/// Máy mà lần sửa nào cũng không làm buổi khớp lại (như máy chủ chỉ nhận một
/// phần, hay từ chối): buổi vẫn đổi mỗi lần, vẫn lệch.
class _NeverFixed extends TeamRepository {
  _NeverFixed(FirebaseFirestore db, {required this.fail}) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }
  final bool fail;
  int calls = 0;

  @override
  Future<RepairResult> repairClosedSession(String id) async {
    calls++;
    final s = Session.fromDoc(await sessions.doc(id).get());
    await sessions.doc(id).update({'courtFee': s.courtFee + 1000});
    if (fail) throw StateError('máy chủ từ chối');
    return RepairResult.wrote;
  }
}

// ---------------------------------------------- buổi dựng sẵn cho phép kiểm
final _day = DateTime(2026, 11, 28, 18);

/// Buổi đã chốt, tiền tính như lúc lưu với quỹ chung có [fund].
Session _closed({
  List<String> players = const ['p0', 'p1', 'p2'],
  Map<String, int> companions = const {},
  int guests = 0,
  int fee = 300000,
  Map<String, Map<String, int>> drinks = const {},
  Map<String, int> prices = const {'d1': 12000, 'd2': 8000},
  int fund = 100000,
}) {
  final s = Session(
    id: 'sx',
    title: 'Buổi thử',
    date: _day,
    status: SessionStatus.closed,
    playerIds: players,
    votes: {for (final p in players) p: true},
    companions: companions,
    guestCount: guests,
    courtFee: fee,
    drinks: drinks,
    drinkPrices: prices,
    createdAt: _day,
  );
  return s.copyWith(
      settlement:
          Settlement.computeSession(session: s.pruneCompanionDrinks(), commonFundAvailable: fund));
}

LedgerEntry _row(String id, String? pid, int amount, LedgerType type, {String refId = 'sx'}) =>
    LedgerEntry(
      id: id,
      playerId: pid,
      amount: amount,
      type: type,
      refType: 'session',
      refId: refId,
      date: _day,
      createdAt: _day,
    );

/// Các dòng sổ quỹ đúng như lúc lưu buổi [s] (mã cố định).
List<LedgerEntry> _rowsOf(Session s) {
  final st = s.settlement;
  return [
    if (st.commonUsed > 0) _row('${s.id}_common', null, -st.commonUsed, LedgerType.commonOut),
    for (final e in st.courtPerPlayer.entries)
      if (e.value > 0) _row('${s.id}_court_${e.key}', e.key, -e.value, LedgerType.court),
    for (final e in st.drinkPerPlayer.entries)
      if (e.value > 0) _row('${s.id}_drink_${e.key}', e.key, -e.value, LedgerType.drink),
  ];
}

bool _matches(Session s, List<LedgerEntry> rows) =>
    Settlement.closedSessionMatches(session: s, rows: rows);

void main() {
  group('buổi đã chốt có khớp sổ quỹ không (Settlement.closedSessionMatches)', () {
    test('khớp: buổi vừa tính tiền, dòng sổ quỹ mã cố định; quỹ chung trả một phần / trả hết / '
        'không còn', () {
      for (final fund in [0, 100000, 250000, 900000]) {
        final s = _closed(fund: fund, drinks: {
          'p0': {'d1': 2},
        });
        expect(_matches(s, _rowsOf(s)), isTrue, reason: 'quỹ chung có $fund');
      }
    });

    test('khớp: dòng mã ngẫu nhiên của bản app cũ, một người hai dòng cộng lại đúng số; dòng của '
        'buổi khác bỏ qua', () {
      final s = _closed(drinks: {
        'p1': {'d2': 1},
      });
      final st = s.settlement;
      final p0 = st.courtPerPlayer['p0']!;
      final rows = [
        _row('a1', null, -st.commonUsed, LedgerType.commonOut),
        _row('a2', 'p0', -(p0 - 1000), LedgerType.court),
        _row('a3', 'p0', -1000, LedgerType.court),
        _row('a4', 'p1', -st.courtPerPlayer['p1']!, LedgerType.court),
        _row('a5', 'p2', -st.courtPerPlayer['p2']!, LedgerType.court),
        _row('a6', 'p1', -8000, LedgerType.drink),
        _row('x1', 'p0', -50000, LedgerType.court, refId: 'khac'),
        _row('x2', 'p9', 500000, LedgerType.deposit, refId: 'khac'),
      ];
      expect(_matches(s, rows), isTrue);
    });

    test('khớp: mục 0đ không có dòng; người đính kèm, khách, nước của người đính kèm (tính vào '
        'người vote); nước của người đính kèm đã bị bớt thì không tính', () {
      final s = _closed(companions: {'p1': 1}, guests: 2, drinks: {
        'p1#1': {'d1': 1},
        'p1#2': {'d2': 3}, // Bình chỉ còn 1 người đính kèm
        'p2': {'d2': 1},
      });
      expect(s.settlement.drinkPerPlayer, {'p1': 12000, 'p2': 8000});
      final withZero = s.copyWith(
          settlement: SessionSettlement(
        participants: s.settlement.participants,
        perHead: s.settlement.perHead,
        guestCash: s.settlement.guestCash,
        commonUsed: s.settlement.commonUsed,
        courtPerPlayer: {...s.settlement.courtPerPlayer, 'p5': 0},
        drinkPerPlayer: {...s.settlement.drinkPerPlayer, 'p0': 0},
      ));
      expect(_matches(s, _rowsOf(s)), isTrue);
      expect(_matches(withZero, _rowsOf(s)), isTrue);
      expect(_matches(s, [..._rowsOf(s), _row('z', 'p4', 0, LedgerType.court)]), isTrue,
          reason: 'dòng 0đ không trừ ai');
    });

    test('lệch: nước ghi vào buổi đã chốt mà tiền chưa tính lại (sổ quỹ vẫn khớp số cũ)', () {
      final s = _closed(drinks: {
        'p0': {'d1': 1},
      });
      final late = s.copyWith(drinks: {
        'p0': {'d1': 2},
      });
      expect(_matches(late, _rowsOf(s)), isFalse);
      final newDrinker = s.copyWith(drinks: {
        ...s.drinks,
        'p2': {'d2': 1},
      });
      expect(_matches(newDrinker, _rowsOf(s)), isFalse);
      final cheaper = s.copyWith(drinkPrices: {'d1': 10000, 'd2': 8000});
      expect(_matches(cheaper, _rowsOf(s)), isFalse);
    });

    test('lệch: danh sách, người đính kèm, số khách, tiền sân đổi mà tiền chưa tính lại', () {
      for (final fund in [0, 100000]) {
        final s = _closed(fund: fund);
        final rows = _rowsOf(s);
        expect(_matches(s.copyWith(playerIds: [...s.playerIds, 'p3']), rows), isFalse,
            reason: 'thêm người, quỹ chung $fund');
        expect(_matches(s.copyWith(playerIds: ['p0', 'p1']), rows), isFalse,
            reason: 'bớt người, quỹ chung $fund');
        expect(_matches(s.copyWith(companions: {'p0': 1}), rows), isFalse,
            reason: 'người đính kèm, quỹ chung $fund');
        expect(_matches(s.copyWith(guestCount: 1), rows), isFalse,
            reason: 'khách, quỹ chung $fund');
        expect(_matches(s.copyWith(courtFee: s.courtFee + 30000), rows), isFalse,
            reason: 'tiền sân tăng, quỹ chung $fund');
        expect(_matches(s.copyWith(courtFee: s.courtFee - 30000), rows), isFalse,
            reason: 'tiền sân giảm, quỹ chung $fund');
      }
    });

    test('quỹ chung trả hết tiền sân: thêm / bớt người không đổi tiền của ai (khớp); số khách, '
        'tiền sân đổi thì quỹ chung phải trả khác đi (lệch)', () {
      final s = _closed(fund: 900000);
      final rows = _rowsOf(s);
      expect(s.settlement.courtPerPlayer, isEmpty);
      expect(_matches(s.copyWith(playerIds: [...s.playerIds, 'p3']), rows), isTrue);
      expect(_matches(s.copyWith(companions: {'p0': 1}), rows), isTrue);
      expect(_matches(s.copyWith(guestCount: 1), rows), isFalse);
      expect(_matches(s.copyWith(courtFee: s.courtFee + 30000), rows), isFalse);
      expect(_matches(s.copyWith(courtFee: s.courtFee - 30000), rows), isFalse);
    });

    test('lệch: sổ quỹ khác số đã lưu (thiếu dòng, thừa dòng, sai số, quỹ chung chi hai lần)', () {
      final s = _closed(drinks: {
        'p0': {'d1': 1},
      });
      final rows = _rowsOf(s);
      final st = s.settlement;
      expect(_matches(s, rows.where((e) => e.id != 'sx_court_p1').toList()), isFalse,
          reason: 'thiếu tiền sân của Bình');
      expect(_matches(s, rows.where((e) => e.id != 'sx_drink_p0').toList()), isFalse,
          reason: 'thiếu tiền nước của An');
      expect(_matches(s, rows.where((e) => e.id != 'sx_common').toList()), isFalse,
          reason: 'thiếu dòng quỹ chung chi');
      expect(_matches(s, [...rows, _row('sx_court_p6', 'p6', -14285, LedgerType.court)]),
          isFalse, reason: 'Ánh bị trừ tiền sân dù không có tên');
      expect(_matches(s, [...rows, _row('old', 'p0', -st.courtPerPlayer['p0']!, LedgerType.court)]),
          isFalse, reason: 'An bị trừ tiền sân hai lần');
      expect(_matches(s, [...rows, _row('old', null, -st.commonUsed, LedgerType.commonOut)]),
          isFalse, reason: 'quỹ chung chi hai lần');
      expect(
          _matches(s, [
            for (final e in rows)
              e.id == 'sx_court_p2' ? _row(e.id, 'p2', e.amount + 1, LedgerType.court) : e,
          ]),
          isFalse,
          reason: 'sai 1đ');
    });

    test('lệch: dòng loại khác mang mã buổi, dòng quỹ chung có người, dòng tiền sân không có người',
        () {
      final s = _closed();
      final rows = _rowsOf(s);
      for (final extra in [
        _row('e1', 'p0', 10000, LedgerType.deposit),
        _row('e2', 'p0', -10000, LedgerType.expense),
        _row('e3', null, 10000, LedgerType.adjust),
        _row('e4', 'p0', 0, LedgerType.commonOut),
        _row('e5', null, 0, LedgerType.court),
      ]) {
        expect(_matches(s, [...rows, extra]), isFalse, reason: '${extra.type} ${extra.playerId}');
      }
    });

    test('người buổi còn nhắc tới: danh sách, vote, mốc vote, người đính kèm, nước (người đính kèm '
        'là của người vote)', () {
      final s = Session(
        id: 's',
        title: '',
        date: _day,
        playerIds: const ['p0'],
        votes: const {'p1': false},
        voteTimes: {'p2': _day},
        companions: const {'p3': 1},
        drinks: const {
          'p4#1': {'d1': 1},
          'p5': {'d2': 1},
        },
        createdAt: _day,
      );
      expect(Settlement.playersMentioned(s), {'p0', 'p1', 'p2', 'p3', 'p4', 'p5'});
    });
  });

  group('kiểm lại một buổi đã chốt trên máy chủ (TeamRepository.repairClosedSession)', () {
    testWidgets('R3: chai ghi ở máy sóng yếu lúc màn còn "đang vote", máy khác đã chốt buổi: tính '
        'tiền chai đó, tiền sân giữ nguyên; kiểm lần hai không ghi gì', (t) async {
      final team = await FakeTeam.create(t, admin: false, extra: _s1Expired);
      final anBefore = team.store.balanceOf('p0');
      await _race(t, team, 's1', _plusOne('p0', 'd1', 12000), () async {
        expect(await _online(team).editSessionFresh('s1', _autoClose, serverOnly: true),
            isNotNull);
      });
      final before = await _rows(t, team, 's1');
      expect(before.where((e) => e.type == LedgerType.drink), isEmpty,
          reason: 'lệnh muộn ghi nước vào buổi đã chốt mà không ai bị trừ tiền');
      final writes = _Writes(team.repo);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s1')), RepairResult.wrote);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s1')), RepairResult.consistent,
          reason: 'đã khớp: không ghi lại');
      expect(writes.count, 1);
      await team.settle(t);
      final s1 = await team.session(t, 's1');
      final rows = await _rows(t, team, 's1');
      expect(s1.drinks['p0'], {'d1': 1});
      expect(rows.where((e) => e.id == 's1_drink_p0').map((e) => e.amount), [-12000]);
      expect({for (final e in rows.where((e) => e.type != LedgerType.drink)) e.id: e.amount},
          {for (final e in before) e.id: e.amount}, reason: 'tiền sân, quỹ chung không đổi');
      _expectSettled(s1, rows);
      expect(team.store.balanceOf('p0'), anBefore - 90000 - 12000);
    }, variant: ios);

    testWidgets('R1b: máy sóng yếu +1 Revive cho An, máy kia tích thêm Ánh: tính lại cho 7 người, '
        'Tổng kết = số đã trừ, đủ đúng tiền sân', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p0', 'd1', 12000), () async {
        expect(await _online(team).editSessionFresh('s0', _tick('p6', true)), isNotNull);
      });
      final writes = _Writes(team.repo);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.wrote);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
      expect(writes.count, 1);
      await team.settle(t);
      final s0 = await team.session(t, 's0');
      expect(s0.playerIds.toSet(), {'p0', 'p1', 'p2', 'p3', 'p4', 'p5', 'p6'});
      expect(s0.drinks['p0'], {'d1': 3});
      _expectSettled(s0, await _rows(t, team, 's0'));
      expect(_nonZero(s0.settlement.courtPerPlayer), {
        for (final p in ['p0', 'p1', 'p2', 'p3', 'p4']) p: 14286,
        'p5': 14285,
        'p6': 14285,
      });
      expect(s0.settlement.drinkPerPlayer['p0'], 36000);
    }, variant: ios);

    testWidgets('R1b biến thể: máy kia sửa số khách = 1: người chơi, quỹ chung, khách trả đúng '
        'tiền sân', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p0', 'd1', 12000), () async {
        expect(await _online(team).editSessionFresh('s0', (l) => l.copyWith(guestCount: 1)),
            isNotNull);
      });
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.wrote);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
      await team.settle(t);
      final s0 = await team.session(t, 's0');
      expect(s0.guestCount, 1);
      _expectSettled(s0, await _rows(t, team, 's0'));
      expect(s0.settlement.guestCash, 57143);
    }, variant: ios);

    testWidgets('R1: máy sóng yếu bỏ tích Đức, máy kia tích Ánh: danh sách cuối không có Ánh thì '
        'Ánh không bị trừ tiền, sổ quỹ đủ đúng tiền sân', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _tick('p5', false), () async {
        expect(await _online(team).editSessionFresh('s0', _tick('p6', true)), isNotNull);
      });
      expect((await _rows(t, team, 's0')).where((e) => e.playerId == 'p6'), isNotEmpty,
          reason: 'trước khi kiểm: Ánh bị trừ tiền dù không có tên');
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.wrote);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
      await team.settle(t);
      final s0 = await team.session(t, 's0');
      final rows = await _rows(t, team, 's0');
      expect(s0.playerIds, ['p0', 'p1', 'p2', 'p3', 'p4']);
      expect(rows.where((e) => e.playerId == 'p6'), isEmpty);
      expect(team.store.balanceOf('p6'), 500000, reason: 'Ánh không có tên: không bị trừ');
      _expectSettled(s0, rows);
    }, variant: ios);

    testWidgets('R4: máy kia xoá Đức trong lúc lệnh +1 Revive của máy sóng yếu còn trên đường: '
        'không còn dòng trừ tiền của người đã xoá, Tổng kết = số đã trừ', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p0', 'd1', 12000), () async {
        await _online(team).queuePlayerDelete('p5').acked;
      });
      expect((await _rows(t, team, 's0')).where((e) => e.playerId == 'p5'), isNotEmpty,
          reason: 'trước khi kiểm: dòng trừ tiền sân của Đức quay lại');
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.wrote);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
      await team.settle(t);
      final rows = await _rows(t, team, 's0');
      expect(rows.where((e) => e.playerId == 'p5'), isEmpty);
      final s0 = await team.session(t, 's0');
      _expectSettled(s0, rows);
      expect(s0.playerIds, ['p0', 'p1', 'p2', 'p3', 'p4']);
      expect(team.store.balances.containsKey('p5'), isFalse);
    }, variant: ios);

    testWidgets('R4 biến thể: lệnh muộn ghi nước cho chính Đức (đã bị xoá): gỡ Đức khỏi buổi, '
        'không còn dòng nào của Đức', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await _race(t, team, 's0', _plusOne('p5', 'd3', 15000), () async {
        await _online(team).queuePlayerDelete('p5').acked;
      });
      expect((await team.session(t, 's0')).mentions('p5'), isTrue,
          reason: 'trước khi kiểm: buổi còn nước của người đã xoá');
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.wrote);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
      await team.settle(t);
      final s0 = await team.session(t, 's0');
      final rows = await _rows(t, team, 's0');
      expect(s0.mentions('p5'), isFalse);
      expect(rows.where((e) => e.playerId == 'p5'), isEmpty);
      _expectSettled(s0, rows);
    }, variant: ios);

    testWidgets('buổi đã khớp (kể cả dòng mã ngẫu nhiên của bản app cũ): không ghi gì', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      // Dòng sổ quỹ của s0 như bản app cũ: mã ngẫu nhiên, cùng số tiền.
      final fixed = await _rows(t, team, 's0');
      expect(fixed, isNotEmpty);
      await t.runAsync(() async {
        final col = team.teamDoc.collection('ledger');
        for (final e in fixed) {
          await col.doc(e.id).delete();
          await col.add(e.toMap());
        }
      });
      expect((await _rows(t, team, 's0')).where((e) => e.id.startsWith('s0_')), isEmpty);
      final writes = _Writes(team.repo);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
      expect(writes.count, 0);
    }, variant: ios);

    testWidgets('buổi đang vote, buổi không còn: không làm gì', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      // s1 đang vote mà có dòng trừ tiền (bản app cũ ghi lúc đang vote).
      await t.runAsync(() => team.repo.ledger.doc('s1_court_p0').set(LedgerEntry(
            id: '',
            playerId: 'p0',
            amount: -90000,
            type: LedgerType.court,
            refType: 'session',
            refId: 's1',
            date: DateTime.now(),
            createdAt: DateTime.now(),
          ).toMap()));
      final writes = _Writes(team.repo);
      expect(await t.runAsync(() => team.repo.repairClosedSession('s1')), RepairResult.consistent);
      expect(await t.runAsync(() => team.repo.repairClosedSession('khong-co')),
          RepairResult.consistent);
      expect(writes.count, 0);
    }, variant: ios);

    for (final what in ['sessions', 'ledger', 'players']) {
      testWidgets('mất mạng ($what chỉ đọc được bản trong máy): không sửa', (t) async {
        final team = await FakeTeam.create(t, admin: false);
        // Lệch thật trên máy chủ: máy khác ghi thêm nước mà không tính lại tiền.
        await t.runAsync(() => team.teamDoc.collection('sessions').doc('s0').update({
              FieldPath(const ['drinks', 'p2', 'd1']): 1,
            }));
        final repo = _OfflineReads(team.db, what);
        expect(await t.runAsync(() => repo.repairClosedSession('s0')), RepairResult.skipped);
        expect(await t.runAsync(() => _online(team).repairClosedSession('s0')), RepairResult.wrote,
            reason: 'đọc được máy chủ thì sửa');
      }, variant: ios);
    }

    testWidgets('máy khác mở lại vote đúng lúc đang sửa: dừng, không ghi đè buổi vừa mở lại',
        (t) async {
      final team = await FakeTeam.create(t, admin: false);
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s0').update({
            FieldPath(const ['drinks', 'p2', 'd1']): 1,
          }));
      var fired = false;
      // Dựng kho trong t.runAsync: lần kiểm đọc máy chủ xong mới vào hàng đợi lưu,
      // hàng đợi của kho dựng ngoài đó (đồng hồ giả của test) không chạy tiếp được.
      final repo = (await t.runAsync(() async => _HookedPhone(team.db, () async {
            if (fired) return;
            fired = true;
            await _online(team).editSessionFresh('s0', (l) => l.reopened(code: 3),
                keepRemoteVotes: false);
          })))!;
      expect(await t.runAsync(() => repo.repairClosedSession('s0')), RepairResult.skipped);
      expect(fired, isTrue);
      await team.settle(t);
      final s0 = await team.session(t, 's0');
      expect(s0.status, SessionStatus.voting, reason: 'buổi vừa mở lại vẫn đang vote');
      expect(await _rows(t, team, 's0'), isEmpty, reason: 'đang vote: sổ quỹ không giữ tiền');
    }, variant: ios);

    testWidgets('máy này đang xoá đúng người buổi còn nhắc tới: để chính lần xoá gỡ ra và tính lại '
        '(báo xong khi máy chủ nhận cả phần đó)', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      late RepairResult repaired;
      await t.runAsync(() async {
        final delete = team.repo.queuePlayerDelete('p2');
        // Sổ quỹ của Cường đã xoá, bước gỡ Cường khỏi s0 còn xếp hàng.
        repaired = await team.repo.repairClosedSession('s0');
        await delete.acked;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      expect(repaired, RepairResult.skipped);
      await team.settle(t);
      final s0 = await team.session(t, 's0');
      expect(s0.mentions('p2'), isFalse);
      _expectSettled(s0, await _rows(t, team, 's0'));
      expect(await t.runAsync(() => team.repo.repairClosedSession('s0')), RepairResult.consistent);
    }, variant: ios);
  });

  group('máy quản trị đang mở app tự tính lại buổi đã chốt bị lệch', () {
    testWidgets('R3: máy ở sân (sóng yếu) +1 Revive cho An lúc màn còn "đang vote"; máy ở nhà tự '
        'chốt khi hết hạn; lệnh của máy ở sân tới máy chủ sau: chai đó bị trừ tiền', (t) async {
      // Máy của harness chỉ xem (không phải quản trị, không tự chốt chen vào).
      final team = await FakeTeam.create(t, admin: false, extra: _s1Expired);
      final anBefore = team.store.balanceOf('p0');
      late TeamStore admin;
      await t.runAsync(() async {
        final atServer = Completer<void>();
        final built = Completer<void>();
        final court = _online(team);
        _lateFirstWrite(team, court, atServer, built: built);
        final save = court.editSessionFresh('s1', _plusOne('p0', 'd1', 12000));
        await built.future;
        expect(await _online(team).editSessionFresh('s1', _autoClose, serverOnly: true),
            isNotNull);
        // Một máy quản trị mở app sau lần chốt, trước khi lệnh của máy ở sân tới.
        admin = await _openAdminPhone(team);
        atServer.complete();
        expect(await save, isNotNull);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      addTearDown(admin.dispose);
      await team.settle(t, rounds: 10);
      final s1 = await team.session(t, 's1');
      expect(s1.drinks['p0'], {'d1': 1}, reason: 'tab Nước hiện 1 Revive của An');
      final rows = await _rows(t, team, 's1');
      expect(rows.where((e) => e.id == 's1_drink_p0').map((e) => e.amount), [-12000]);
      _expectSettled(s1, rows);
      // Sân của An ở s1: 450.000đ chia 5 suất (Bình +1 đính kèm), quỹ chung đã hết.
      expect(team.store.balanceOf('p0'), anBefore - 90000 - 12000);
    }, variant: ios);

    testWidgets('R1b: máy này (sóng yếu ở sân) +1 Revive cho An ở buổi đã chốt, máy ở nhà tích '
        'thêm Ánh trước khi lệnh của máy này tới máy chủ: tới nơi thì máy này tính lại, Tổng kết '
        '= số đã trừ, đủ đúng tiền sân', (t) async {
      final team = await FakeTeam.create(t);
      await t.runAsync(() async {
        final atServer = Completer<void>();
        final built = Completer<void>();
        _lateFirstWrite(team, team.repo, atServer, built: built);
        final save = team.store.editSession('s0', _plusOne('p0', 'd1', 12000));
        await built.future;
        expect(await _online(team).editSessionFresh('s0', _tick('p6', true)), isNotNull);
        atServer.complete();
        expect(await save, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await team.settle(t, rounds: 10);
      final s0 = await team.session(t, 's0');
      expect(s0.playerIds.toSet(), {'p0', 'p1', 'p2', 'p3', 'p4', 'p5', 'p6'});
      expect(s0.drinks['p0'], {'d1': 3});
      _expectSettled(s0, await _rows(t, team, 's0'));
      expect(s0.settlement.courtPerPlayer['p6'], 14285, reason: '7 người chia 100.000đ');
    }, variant: ios);

    testWidgets('R1b biến thể: máy ở nhà sửa số khách = 1 (danh sách giữ nguyên)', (t) async {
      final team = await FakeTeam.create(t);
      await t.runAsync(() async {
        final atServer = Completer<void>();
        final built = Completer<void>();
        _lateFirstWrite(team, team.repo, atServer, built: built);
        final save = team.store.editSession('s0', _plusOne('p0', 'd1', 12000));
        await built.future;
        expect(await _online(team).editSessionFresh('s0', (l) => l.copyWith(guestCount: 1)),
            isNotNull);
        atServer.complete();
        expect(await save, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await team.settle(t, rounds: 10);
      final s0 = await team.session(t, 's0');
      expect(s0.guestCount, 1);
      _expectSettled(s0, await _rows(t, team, 's0'));
      expect(s0.settlement.guestCash, greaterThan(0));
    }, variant: ios);

    testWidgets('R1: máy này (sóng yếu ở sân) bỏ tích Đức (không tới), máy ở nhà tích Ánh trước '
        'khi lệnh của máy này tới máy chủ: không ai bị trừ tiền buổi mình không có tên', (t) async {
      final team = await FakeTeam.create(t);
      await t.runAsync(() async {
        final atServer = Completer<void>();
        final built = Completer<void>();
        _lateFirstWrite(team, team.repo, atServer, built: built);
        final save = team.store.editSession('s0', _tick('p5', false));
        await built.future;
        expect(await _online(team).editSessionFresh('s0', _tick('p6', true)), isNotNull);
        atServer.complete();
        expect(await save, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await team.settle(t, rounds: 10);
      final s0 = await team.session(t, 's0');
      final rows = await _rows(t, team, 's0');
      _expectSettled(s0, rows);
      expect(s0.playerIds, ['p0', 'p1', 'p2', 'p3', 'p4']);
      expect(rows.where((e) => e.playerId == 'p6'), isEmpty);
      expect(team.store.balanceOf('p6'), 500000, reason: 'Ánh không có tên: không bị trừ');
    }, variant: ios);

    testWidgets('R4: máy ở nhà xoá Đức trong lúc lệnh +1 Bò húc cho Bình (buổi đã chốt Đức có '
        'chơi) của máy này còn trên đường: không còn dòng trừ tiền của người đã xoá', (t) async {
      final team = await FakeTeam.create(t);
      await t.runAsync(() async {
        final atServer = Completer<void>();
        final built = Completer<void>();
        _lateFirstWrite(team, team.repo, atServer, built: built);
        final save = team.store.editSession('s0', _plusOne('p1', 'd3', 15000));
        await built.future;
        await _online(team).queuePlayerDelete('p5').acked;
        atServer.complete();
        expect(await save, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await team.settle(t, rounds: 10);
      final rows = await _rows(t, team, 's0');
      expect(rows.where((e) => e.playerId == 'p5'), isEmpty,
          reason: 'không còn dòng trừ tiền của người đã xoá');
      final s0 = await team.session(t, 's0');
      expect(s0.mentions('p5'), isFalse);
      _expectSettled(s0, rows);
      expect(team.store.balances.containsKey('p5'), isFalse);
      expect(team.store.totalPlayerBalance,
          _sum(team.store.players.map((p) => team.store.balanceOf(p.id))),
          reason: 'Tổng quỹ cá nhân = tổng số dư những người còn trong danh sách');
    }, variant: ios);

    testWidgets('buổi đã lệch từ trước lúc mở app (dữ liệu bản cũ): không tự sửa; buổi đó đổi '
        'trong lúc app chạy thì mới kiểm và tính lại', (t) async {
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final d = Timestamp.fromDate(DateTime.now().subtract(const Duration(days: 40)));
        // Buổi cũ đã chốt mà chưa từng trừ tiền ai.
        await teamDoc.collection('sessions').doc('sx').set({
          'title': 'Buổi cũ',
          'status': 'closed',
          'courtFee': 200000,
          'playerIds': ['p0', 'p1'],
          'votes': {'p0': true, 'p1': true},
          'date': d,
          'createdAt': d,
        });
      });
      // Thay đổi ở buổi khác, sổ quỹ khác: buổi cũ vẫn để nguyên.
      await t.runAsync(() => team.store.editSession('s0', _plusOne('p0', 'd1', 12000)));
      await t.runAsync(() => team.repo.deposit(playerId: 'p2', amount: 10000));
      await team.settle(t, rounds: 10);
      expect(await _rows(t, team, 'sx'), isEmpty);
      expect((await team.session(t, 'sx')).settlement.courtPerPlayer, isEmpty);
      // Máy khác ghi thêm khách vào buổi đó (không tính lại tiền): giờ mới kiểm, tính lại.
      await t.runAsync(
          () => team.teamDoc.collection('sessions').doc('sx').update({'guestCount': 1}));
      await team.settle(t, rounds: 10);
      final sx = await team.session(t, 'sx');
      _expectSettled(sx, await _rows(t, team, 'sx'));
      expect(_nonZero(sx.settlement.courtPerPlayer).keys, unorderedEquals(['p0', 'p1']));
    }, variant: ios);

    testWidgets('máy không phải quản trị: không sửa (không ghi được)', (t) async {
      final team = await FakeTeam.create(t, admin: false);
      final before = await _rows(t, team, 's0');
      final writes = _Writes(team.repo);
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s0').update({
            FieldPath(const ['drinks', 'p2', 'd1']): 1,
          }));
      await team.settle(t, rounds: 10);
      expect(writes.count, 0);
      expect((await _rows(t, team, 's0')).length, before.length);
      expect((await team.session(t, 's0')).settlement.drinkPerPlayer.containsKey('p2'), isFalse);
    }, variant: ios);

    for (final fail in [false, true]) {
      testWidgets('sửa rồi vẫn lệch${fail ? ' (máy chủ từ chối)' : ''}: mỗi buổi chỉ sửa tối đa 3 '
          'lần mỗi lần mở app, không sửa mãi', (t) async {
        final team = await FakeTeam.create(t, admin: false);
        late _NeverFixed repo;
        late TeamStore store;
        await t.runAsync(() async {
          repo = _NeverFixed(team.db, fail: fail);
          store = await _openAdminPhone(team, repo);
          // Máy khác ghi thêm nước vào buổi đã chốt mà không tính lại tiền.
          await team.teamDoc.collection('sessions').doc('s0').update({
            FieldPath(const ['drinks', 'p2', 'd1']): 1,
          });
          for (var i = 0; i < 30; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          // Buổi còn đổi tiếp: vẫn không sửa thêm.
          await team.teamDoc.collection('sessions').doc('s0').update({'guestCount': 2});
          for (var i = 0; i < 20; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        addTearDown(store.dispose);
        expect(repo.calls, 3);
      }, variant: ios);
    }
  });

  testWidgets('lệnh tới máy chủ muộn, chưa máy quản trị nào kiểm lại: tiền lưu trong buổi đúng '
      'bằng các dòng sổ quỹ chính lệnh đó ghi (không giữ lại số máy kia vừa ghi)', (t) async {
    final team = await FakeTeam.create(t, admin: false);
    final rowSets = <String, int>{};
    await t.runAsync(() async {
      final atServer = Completer<void>();
      final built = Completer<void>();
      final court = _online(team);
      _lateFirstWrite(team, court, atServer, built: built, rowSets: rowSets);
      final save = court.editSessionFresh('s0', _plusOne('p0', 'd1', 12000));
      await built.future;
      expect(await _online(team).editSessionFresh('s0', _tick('p6', true)), isNotNull);
      atServer.complete();
      expect(await save, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final st = (await team.session(t, 's0')).settlement;
    final court = <String, int>{
      for (final e in rowSets.entries)
        if (e.key.startsWith('s0_court_')) e.key.substring('s0_court_'.length): -e.value,
    };
    final drink = <String, int>{
      for (final e in rowSets.entries)
        if (e.key.startsWith('s0_drink_')) e.key.substring('s0_drink_'.length): -e.value,
    };
    expect(court.keys, unorderedEquals(['p0', 'p1', 'p2', 'p3', 'p4', 'p5']),
        reason: 'lệnh muộn tính trên bản 6 người của máy ở sân');
    expect(_nonZero(st.courtPerPlayer), court, reason: 'Tổng kết "Sân" = số lệnh đó trừ');
    expect(_nonZero(st.drinkPerPlayer), drink, reason: 'Tổng kết "Nước" = số lệnh đó trừ');
    expect(st.commonUsed, -(rowSets['s0_common'] ?? 0));
  }, variant: ios);
}
