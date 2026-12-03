// Buổi chơi và sổ quỹ luôn khớp nhau kể cả khi hai máy quản trị cùng thao tác
// trên một buổi (cùng tự chốt lúc hết hạn vote, một máy chốt / mở lại trong lúc
// máy kia đang lưu), và lần sửa không đụng tới tiền không làm tiền dịch chuyển.
// ignore_for_file: subtype_of_sealed_class
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/zalo_vote_sync.dart';

import 'support/harness.dart';

/// Câu hỏi sổ quỹ theo buổi của máy A: chạy [before] (máy B làm gì đó) ngay
/// trước khi máy A đọc.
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
  _HookedLedger(this.inner, this.onRefIdQuery);
  final CollectionReference<Map<String, dynamic>> inner;
  final Future<void> Function(Object? refId) onRefIdQuery;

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
    if (field == 'refId') return _HookedQuery(q, () => onRefIdQuery(isEqualTo));
    return q;
  }

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) => inner.doc(path);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _PhoneA extends TeamRepository {
  _PhoneA(FirebaseFirestore db, this.hook) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }
  final Future<void> Function(Object? refId) hook;

  @override
  CollectionReference<Map<String, dynamic>> get ledger => _HookedLedger(super.ledger, hook);
}

TeamRepository _phone(FakeTeam team) =>
    TeamRepository(FakeTeam.teamId, firestore: team.db)..sendBatch = FakeTeam.fakeSend;

/// Cùng phép chốt với TeamStore._autoCloseExpiredVotes.
Session? _autoClose(Session fresh) =>
    fresh.status == SessionStatus.voting && fresh.voteExpired ? fresh.asClosed() : null;

Session? _plusDrink(Session f, String pid, String drink) {
  final drinks = {for (final e in f.drinks.entries) e.key: {...e.value}};
  final m = drinks.putIfAbsent(pid, () => {});
  m[drink] = (m[drink] ?? 0) + 1;
  return f.copyWith(drinks: drinks);
}

Future<List<LedgerEntry>> _rows(FakeTeam team, String refId) async {
  // Firestore giả có lỗi: một dòng bị xoá rồi được ghi lại qua tham chiếu tạo
  // TRƯỚC lúc xoá (lệnh ghi của máy A dựng trước khi máy B xoá) thì có dữ liệu
  // nhưng không hiện khi truy vấn cả nhóm. Gọi lại `.doc()` cho mọi mã dòng có
  // thể có của buổi để nó hiện lại. Firestore thật không có lỗi này.
  final col = team.teamDoc.collection('ledger');
  col.doc('${refId}_common');
  for (var i = 0; i < kPlayerNames.length; i++) {
    col.doc('${refId}_court_p$i');
    col.doc('${refId}_drink_p$i');
  }
  final snap = await col.where('refId', isEqualTo: refId).get();
  return snap.docs.map(LedgerEntry.fromDoc).toList();
}

/// Buổi và sổ quỹ khớp nhau: đã chốt thì mỗi người bị trừ đúng tiền sân / nước
/// của buổi (một lần), quỹ chung chi một lần; đang vote thì sổ quỹ không có dòng nào.
void _expectConsistent(Session s, List<LedgerEntry> rows) {
  if (s.status == SessionStatus.voting) {
    expect(rows, isEmpty, reason: 'buổi đang vote mà sổ quỹ còn ${rows.length} dòng trừ tiền');
    return;
  }
  Map<String, int> sum(LedgerType type) {
    final m = <String, int>{};
    for (final e in rows.where((e) => e.type == type)) {
      m[e.playerId!] = (m[e.playerId!] ?? 0) - e.amount;
    }
    return m;
  }

  Map<String, int> positive(Map<String, int> m) => {
        for (final e in m.entries)
          if (e.value > 0) e.key: e.value,
      };
  expect(sum(LedgerType.court), positive(s.settlement.courtPerPlayer), reason: 'tiền sân');
  expect(sum(LedgerType.drink), positive(s.settlement.drinkPerPlayer), reason: 'tiền nước');
  final common = rows.where((e) => e.type == LedgerType.commonOut).toList();
  expect(common.fold<int>(0, (a, e) => a - e.amount), s.settlement.commonUsed,
      reason: 'quỹ chung chi ${common.length} lần');
}

void main() {
  testWidgets('máy B chốt buổi đúng lúc máy A đang lưu lần tích tên: buổi đã chốt, mọi người bị '
      'trừ đúng tiền (không có buổi chốt mà không ai bị trừ)', (t) async {
    // Máy của harness không phải quản trị (không tự chốt chen vào).
    final team = await FakeTeam.create(t, admin: false, extra: (db, teamDoc) async {
      await teamDoc.collection('sessions').doc('s1').update({
        'voteDeadline': Timestamp.fromDate(DateTime.now().subtract(const Duration(seconds: 5))),
      });
    });
    await t.runAsync(() async {
      final phoneB = _phone(team);
      var fired = false;
      final phoneA = _PhoneA(team.db, (refId) async {
        if (fired || refId != 's1') return;
        fired = true;
        expect(await phoneB.editSessionFresh('s1', _autoClose, serverOnly: true), isNotNull);
      });
      await phoneA.editSessionFresh('s1', (f) => f.withAdminAnswer('p5', true, DateTime.now()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final s1 = await team.session(t, 's1');
    expect(s1.status, SessionStatus.closed);
    _expectConsistent(s1, (await t.runAsync(() => _rows(team, 's1')))!);
    expect(s1.settlement.courtPerPlayer.values.fold<int>(0, (a, b) => a + b),
        greaterThan(0), reason: 'có người bị trừ tiền sân');
  }, variant: ios);

  testWidgets('lệnh tích tên của máy A tới máy chủ SAU khi máy B đã chốt buổi: tiền đã chốt và sổ '
      'quỹ của máy B giữ nguyên, khớp nhau', (t) async {
    final team = await FakeTeam.create(t, admin: false, extra: (db, teamDoc) async {
      await teamDoc.collection('sessions').doc('s1').update({
        'voteDeadline': Timestamp.fromDate(DateTime.now().subtract(const Duration(seconds: 5))),
      });
    });
    await t.runAsync(() async {
      final phoneB = _phone(team);
      final reachServer = Completer<void>();
      final phoneA = TeamRepository(FakeTeam.teamId, firestore: team.db)
        ..sendBatch = (batch) {
          final atServer = reachServer.future.then((_) => batch.commit());
          return (applied: Future<void>.value(), acked: atServer);
        };
      final a = phoneA.editSessionFresh('s1', (f) => f.withAdminAnswer('p5', true, DateTime.now()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await phoneB.editSessionFresh('s1', _autoClose, serverOnly: true), isNotNull);
      reachServer.complete();
      await a;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final s1 = await team.session(t, 's1');
    expect(s1.status, SessionStatus.closed);
    _expectConsistent(s1, (await t.runAsync(() => _rows(team, 's1')))!);
  }, variant: ios);

  testWidgets('máy A thêm nước ở buổi đã chốt (lệnh ghi còn trên đường đi) trong lúc máy B mở lại '
      'vote: buổi và sổ quỹ vẫn khớp nhau', (t) async {
    final team = await FakeTeam.create(t, admin: false);
    await t.runAsync(() async {
      final phoneB = _phone(team);
      final reachServer = Completer<void>();
      final phoneA = TeamRepository(FakeTeam.teamId, firestore: team.db)
        ..sendBatch = (batch) {
          final atServer = reachServer.future.then((_) => batch.commit());
          return (applied: Future<void>.value(), acked: atServer);
        };
      final a = phoneA.editSessionFresh('s0', (f) => _plusDrink(f, 'p0', 'd1'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await phoneB.editSessionFresh('s0', (f) => f.reopened(code: 3), keepRemoteVotes: false);
      reachServer.complete();
      await a;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final s0 = await team.session(t, 's0');
    _expectConsistent(s0, (await t.runAsync(() => _rows(team, 's0')))!);
  }, variant: ios);

  testWidgets('hai máy quản trị cùng tự chốt một buổi lúc hết hạn vote: mỗi người bị trừ tiền sân '
      'một lần, quỹ chung chi một lần', (t) async {
    final team = await FakeTeam.create(t, admin: false, extra: (db, teamDoc) async {
      await teamDoc.collection('sessions').doc('s1').update({
        'voteDeadline': Timestamp.fromDate(DateTime.now().subtract(const Duration(minutes: 1))),
      });
    });
    await t.runAsync(() async {
      final phoneB = _phone(team);
      final reachServer = Completer<void>();
      final phoneA = TeamRepository(FakeTeam.teamId, firestore: team.db)
        ..sendBatch = (batch) {
          final atServer = reachServer.future.then((_) => batch.commit());
          return (applied: Future<void>.value(), acked: atServer);
        };
      final a = phoneA.editSessionFresh('s1', _autoClose, serverOnly: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await phoneB.editSessionFresh('s1', _autoClose, serverOnly: true);
      reachServer.complete();
      await a;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final s1 = await team.session(t, 's1');
    expect(s1.status, SessionStatus.closed);
    _expectConsistent(s1, (await t.runAsync(() => _rows(team, 's1')))!);
  }, variant: ios);

  testWidgets('hai quản lý cùng ghi nước ở buổi đã chốt, hai lần lưu gối nhau: không ai bị trừ tiền '
      'sân hai lần', (t) async {
    final team = await FakeTeam.create(t, admin: false);
    await t.runAsync(() async {
      final phoneB = _phone(team);
      final reachServer = Completer<void>();
      final phoneA = TeamRepository(FakeTeam.teamId, firestore: team.db)
        ..sendBatch = (batch) {
          final atServer = reachServer.future.then((_) => batch.commit());
          return (applied: Future<void>.value(), acked: atServer);
        };
      final a = phoneA.editSessionFresh('s0', (f) => _plusDrink(f, 'p1', 'd1'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await phoneB.editSessionFresh('s0', (f) => _plusDrink(f, 'p2', 'd3'));
      reachServer.complete();
      await a;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final rows = (await t.runAsync(() => _rows(team, 's0')))!;
    final courtRows = rows.where((e) => e.type == LedgerType.court).toList();
    expect(courtRows.map((e) => e.playerId).toSet().length, courtRows.length,
        reason: 'mỗi người chỉ một dòng tiền sân');
    expect(rows.where((e) => e.type == LedgerType.commonOut).length, lessThanOrEqualTo(1));
  }, variant: ios);

  testWidgets('bỏ qua / hoàn tác tin Zalo chờ gán ở buổi đã chốt: không tính lại tiền buổi đó '
      '(quỹ chung đổi sau khi chốt cũng vậy)', (t) async {
    final pending = ZaloPendingVote(
        zaloId: '', name: 'Tin rác', text: '1', vote: true, date: DateTime(2026, 12, 1));
    final team = await FakeTeam.create(t,
        extra: (db, teamDoc) => teamDoc.collection('sessions').doc('s0').update({
              'zaloPending': [pending.toMap()],
            }));
    final store = team.store;
    Future<Map<String, int>> ledgerOf(String refId) async {
      final rows = (await t.runAsync(() => _rows(team, refId)))!;
      return {for (final e in rows) '${e.type.key}:${e.playerId}': e.amount};
    }

    final before = await ledgerOf('s0');
    final stored = (await team.session(t, 's0')).settlement;
    // Sau khi chốt, có người nộp thêm vào quỹ chung.
    await t.runAsync(() => team.repo.ledger.add({
          'playerId': null,
          'amount': 200000,
          'type': LedgerType.commonIn.key,
          'note': 'Nộp quỹ chung',
          'date': Timestamp.now(),
          'createdAt': Timestamp.now(),
        }));
    await team.settle(t);
    late Completer<void> gate;
    late Future<bool> dismissing;
    await t.runAsync(() async {
      gate = Completer<void>();
      // Lần sửa buổi khác giữ hàng đợi: lần bỏ qua còn chờ, màn đang hiện bản chờ.
      final send = team.repo.sendBatch;
      var first = true;
      team.repo.sendBatch = (batch) {
        if (!first) return send(batch);
        first = false;
        final applied = gate.future.then((_) => send(batch).applied);
        return (applied: applied, acked: applied);
      };
      unawaited(store.editSession('s1', (l) => l.withAdminAnswer('p9', true, DateTime.now())));
      dismissing = ZaloVoteSync.dismissPending(store, store.sessionView('s0')!, pending);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final view = store.sessionView('s0')!;
    expect(view.zaloPending, isEmpty, reason: 'tin đã rời mục chờ trên màn');
    expect(store.settlementOf(view).toMap(), stored.toMap(),
        reason: 'lúc chờ lưu màn vẫn hiện đúng tiền đã chốt, không tính lại');
    await t.runAsync(() async {
      gate.complete();
      await dismissing;
      await ZaloVoteSync.restorePending(store, 's0', pending, 0);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    expect(await ledgerOf('s0'), before, reason: 'sổ quỹ của buổi không đổi');
    expect((await team.session(t, 's0')).settlement.toMap(), stored.toMap());
    expect((await team.session(t, 's0')).zaloPending.map((e) => e.name), ['Tin rác']);
  }, variant: ios);

  testWidgets('mất mạng: xoá người chơi có mốc "đã vào máy" để báo đã xoá trên máy, máy chủ vẫn chờ',
      (t) async {
    final team = await FakeTeam.create(t);
    team.goOffline();
    var applied = false;
    var acked = false;
    await t.runAsync(() async {
      final w = team.repo.queuePlayerDelete('p0');
      unawaited(w.applied.then((_) => applied = true));
      unawaited(w.acked.then((_) => acked = true));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    expect(applied, isTrue, reason: 'mọi bước đã vào máy');
    expect(acked, isFalse, reason: 'máy chủ chưa nhận');
    for (final id in ['s0', 's1']) {
      expect((await team.session(t, id)).mentions('p0'), isFalse, reason: id);
    }
    team.goOnline();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect(acked, isTrue);
  }, variant: ios);
}
