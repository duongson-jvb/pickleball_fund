// Lưu buổi chơi chỉ ghi những gì lần sửa đổi: không xoá vote Zalo / tin chờ /
// mã tin vote mà máy khác, webhook hay chính máy này ghi vào buổi trong lúc
// lần lưu còn chờ (mạng yếu, mất mạng).
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/services/share_service.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/zalo_vote_sync.dart';
import 'package:pickleball_fund/utils/format.dart';

import 'pending_edits_test.dart' show addDrink, holdFirstWrite;
import 'support/harness.dart';

Session _session({
  Map<String, bool> votes = const {},
  Map<String, DateTime> voteTimes = const {},
  Map<String, Map<String, int>> drinks = const {},
  List<String> playerIds = const [],
  List<ZaloPendingVote> pending = const [],
  String title = 'B1',
}) =>
    Session(
      id: 's',
      title: title,
      date: DateTime(2026, 12, 1, 18),
      votes: votes,
      voteTimes: voteTimes,
      drinks: drinks,
      playerIds: playerIds,
      zaloPending: pending,
      createdAt: DateTime(2026, 11, 30),
    );

/// Vote ghi thẳng vào máy chủ như webhook Zalo (chỉ đúng khoá của người đó).
Future<void> _webhookVote(FakeTeam team, String pid) =>
    team.teamDoc.collection('sessions').doc('s1').update({
      'votes.$pid': true,
      'voteTimes.$pid': Timestamp.fromDate(DateTime.now()),
    });

void main() {
  group('sessionChanges: chỉ những mục lần sửa đổi', () {
    final t0 = DateTime(2026, 12, 1, 8);
    final base = _session(
      votes: {'p0': true, 'p1': false},
      voteTimes: {'p0': t0, 'p1': t0},
      drinks: {
        'p0': {'d1': 2, 'd2': 1},
        'p1': {'d1': 1},
      },
      playerIds: ['p0'],
    );

    test('không đổi gì thì không ghi gì', () {
      expect(sessionChanges(base, base), isEmpty);
    });

    test('tích một người: chỉ vote và mốc vote của người đó', () {
      final t1 = DateTime(2026, 12, 1, 9);
      final out = sessionChanges(base, base.withAdminAnswer('p2', true, t1));
      expect(out, {
        FieldPath(const ['votes', 'p2']): true,
        FieldPath(const ['voteTimes', 'p2']): Timestamp.fromDate(t1),
      });
    });

    test('bớt nước: xoá đúng chai đó; người hết nước thì xoá từng chai (không xoá cả nhóm, '
        'kẻo mất chai máy khác vừa ghi cho người đó)', () {
      final out = sessionChanges(
          base,
          base.copyWith(drinks: {
            'p0': {'d1': 2},
          }));
      expect(out.keys, unorderedEquals([
        FieldPath(const ['drinks', 'p0', 'd2']),
        FieldPath(const ['drinks', 'p1', 'd1']),
      ]));
      expect(out.values.every((v) => v is FieldValue), isTrue);
    });

    test('chai đầu tiên của một người: ghi từng chai, không ghi cả nhóm (Firestore thay cả nhóm)',
        () {
      final out = sessionChanges(
          base,
          base.copyWith(drinks: {
            ...base.drinks,
            'p5': {'d1': 1},
            'p5#1': {'d3': 2},
          }));
      expect(out, {
        FieldPath(const ['drinks', 'p5', 'd1']): 1,
        FieldPath(const ['drinks', 'p5#1', 'd3']): 2,
      });
    });

    test('buổi đang vote không ghi tiền; buổi đã chốt ghi trạng thái và CẢ phần tiền đúng bằng '
        'bản mới (không chỉ những mục khác bản đã đọc)', () {
      const settled = SessionSettlement(courtPerPlayer: {'p0': 100000});
      expect(sessionChanges(base, base.copyWith(settlement: settled)), isEmpty,
          reason: 'đang vote: số tiền lưu sẵn không ai dùng');
      final closedBase = base.copyWith(
          status: SessionStatus.closed,
          settlement: const SessionSettlement(courtPerPlayer: {'p0': 50000, 'p1': 50000}));
      final out = sessionChanges(closedBase, closedBase.copyWith(settlement: settled));
      expect(out['status'], 'closed');
      expect(out['settlement'], settled.toMap());
      expect(out.keys.whereType<FieldPath>().where((k) => k.components.first == 'settlement'),
          isEmpty, reason: 'không ghi từng mục tiền');
      // Thêm 1 chai ở máy sóng yếu: tiền sân không đổi so với bản máy đó đã đọc
      // nhưng vẫn phải ghi lại (máy khác có thể vừa ghi số khác vào đó trước khi
      // lệnh này tới máy chủ), Tổng kết mới khớp các dòng sổ quỹ cùng lệnh.
      const before = SessionSettlement(
          commonUsed: 300000,
          courtPerPlayer: {'p0': 50000, 'p1': 50000},
          drinkPerPlayer: {'p0': 24000});
      const after = SessionSettlement(
          commonUsed: 300000,
          courtPerPlayer: {'p0': 50000, 'p1': 50000},
          drinkPerPlayer: {'p0': 36000});
      final stale = closedBase.copyWith(settlement: before);
      final late = sessionChanges(stale, stale.copyWith(settlement: after), latest: stale);
      expect(late['settlement'], after.toMap());
      // Tin Zalo chờ gán (không đụng tới tiền): không ghi trạng thái, tiền.
      final dismissed = sessionChanges(closedBase, closedBase.copyWith(zaloPending: const []),
          settle: false);
      expect(dismissed, isEmpty);
    });

    test('trường ngoài cùng ghi bằng tên, danh sách ghi cả danh sách', () {
      final pending = [
        ZaloPendingVote(zaloId: 'z', name: 'Long', text: '1', vote: true, date: t0),
      ];
      final out = sessionChanges(base, base.copyWith(title: 'B2', playerIds: ['p0', 'p1'], zaloPending: pending));
      expect(out, {
        'title': 'B2',
        'playerIds': ['p0', 'p1'],
        'zaloPending': [pending.single.toMap()],
      });
    });

    test('bỏ các mục máy chủ đã có đúng giá trị đó', () {
      final latest = base.copyWith(votes: {...base.votes, 'p2': true}, voteTimes: {...base.voteTimes});
      final edited = base.copyWith(votes: {...base.votes, 'p2': true}, title: 'B9');
      expect(sessionChanges(base, edited, latest: latest), {'title': 'B9'});
      // Xoá mục mà máy chủ cũng không còn: không cần ghi.
      final gone = base.copyWith(votes: {'p0': true});
      expect(sessionChanges(base, gone, latest: gone), isEmpty);
    });
  });

  testWidgets('vote Zalo ghi vào máy chủ giữa lúc lần lưu đang đọc và lúc ghi: không bị xoá', (t) async {
    final team = await FakeTeam.create(t);
    await t.runAsync(() async {
      final gate = Completer<void>();
      holdFirstWrite(team, gate);
      final tick = team.store.editSession('s1', (l) => l.withAdminAnswer('p5', true, DateTime.now()));
      await Future<void>.delayed(const Duration(milliseconds: 100)); // đã đọc xong, chưa ghi
      await _webhookVote(team, 'p2'); // bot đã báo "✅ Cường ĐI"
      gate.complete();
      await tick;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final s1 = await team.session(t, 's1');
    expect(s1.votes['p5'], isTrue);
    expect(s1.votes['p2'], isTrue, reason: 'lần lưu của quản trị không được xoá vote bot đã xác nhận');
  }, variant: ios);

  testWidgets('quản trị tích tên lúc mất mạng, trong lúc đó vote Zalo về máy chủ: có mạng lại vẫn giữ cả hai',
      (t) async {
    final team = await FakeTeam.create(t);
    // Firestore giả đóng vai máy chủ: lệnh ghi của máy mất mạng chỉ tới máy chủ
    // khi có mạng lại.
    late Completer<void> reconnect;
    late Future<bool> tick;
    await t.runAsync(() async {
      reconnect = Completer<void>();
      team.repo.sendBatch = (batch) {
        final atServer = reconnect.future.then((_) => FakeTeam.fakeSend(batch).acked);
        return (applied: Future<void>.value(), acked: atServer);
      };
      tick = team.store.editSession('s1', (l) => l.withAdminAnswer('p2', true, DateTime.now()));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await _webhookVote(team, 'p6'); // Ánh nhắn "1", bot báo "✅ Ánh ĐI"
      reconnect.complete();
      await tick;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final s1 = await team.session(t, 's1');
    expect(s1.votes['p2'], isTrue, reason: 'lần tích của quản trị');
    expect(s1.votes['p6'], isTrue, reason: 'vote Zalo về trong lúc máy quản trị mất mạng');
  }, variant: ios);

  testWidgets('ghi thẳng một trường (mã tin vote) trong lúc lần lưu còn chờ: không bị ghi đè', (t) async {
    final team = await FakeTeam.create(t);
    await t.runAsync(() async {
      final gate = Completer<void>();
      holdFirstWrite(team, gate);
      final tick = team.store.editSession('s1', (l) => l.withAdminAnswer('p5', true, DateTime.now()));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await team.repo.updateSessionFields('s1', {'zaloVoteMessageId': 'msg-42'});
      gate.complete();
      await tick;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final s1 = await team.session(t, 's1');
    expect(s1.votes['p5'], isTrue);
    expect(s1.zaloVoteMessageId, 'msg-42');
  }, variant: ios);

  testWidgets('buổi bị xoá ở máy khác giữa lúc đọc và lúc ghi: không ghi lại buổi đó', (t) async {
    final team = await FakeTeam.create(t);
    late bool saved;
    await t.runAsync(() async {
      // Máy khác xoá buổi ngay sau khi lần sửa này đọc xong.
      var deleted = false;
      final out = team.repo.editSessionFresh('s1', (fresh) {
        if (!deleted) {
          deleted = true;
          unawaited(team.teamDoc.collection('sessions').doc('s1').delete());
        }
        return fresh.withAdminAnswer('p5', true, DateTime.now());
      });
      saved = await out != null;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final doc = await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get());
    expect(doc!.exists, isFalse, reason: 'không được tạo lại buổi đã xoá');
    expect(saved, isFalse);
  }, variant: ios);

  testWidgets('gia hạn vote còn xếp hàng trước lần tự chốt: không chốt buổi vừa gia hạn', (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    await t.runAsync(() async {
      // Hạn vote của s2 sắp hết.
      await team.teamDoc.collection('sessions').doc('s2').update({
        'voteDeadline': Timestamp.fromDate(DateTime.now().add(const Duration(milliseconds: 300))),
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final gate = Completer<void>();
      holdFirstWrite(team, gate);
      // Quản trị gia hạn tới mai lúc mạng yếu: lần ghi bị giữ.
      final extend = store.editSession('s2',
          (l) => l.copyWith(voteDeadline: DateTime.now().add(const Duration(days: 1))));
      await Future<void>.delayed(const Duration(milliseconds: 400)); // hạn cũ đã qua
      // Có thay đổi ở buổi khác: TeamStore kiểm tra hạn vote, thấy s2 (bản cũ) hết hạn.
      await _webhookVote(team, 'p6');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();
      await extend;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await team.settle(t);
    final s2 = await team.session(t, 's2');
    expect(s2.voteDeadline!.isAfter(DateTime.now()), isTrue);
    expect(s2.status, SessionStatus.voting, reason: 'buổi vừa gia hạn không được tự chốt');
  }, variant: ios);

  testWidgets('buổi đã chốt còn lần sửa chưa lưu xong: tin tổng kết gửi nhóm tính theo số đang hiện',
      (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    final before = store.balanceOf('p0');
    late Completer<void> gate;
    late Future<bool> save;
    await t.runAsync(() async {
      gate = Completer<void>();
      holdFirstWrite(team, gate);
      // Hàng đợi bận (mạng yếu, một lần sửa buổi đang vote chưa ghi xong):
      // thêm 1 Revive cho An ở buổi đã chốt s0.
      unawaited(store.editSession('s1', addDrink('p1', 'd2', 1)));
      save = store.editSession('s0', addDrink('p0', 'd1', 1));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final view = store.sessionView('s0')!;
    final live = store.sessions.firstWhere((s) => s.id == 's0');
    expect(view.drinkQty('p0', 'd1'), 3);
    expect(live.drinkQty('p0', 'd1'), 2, reason: 'chưa lưu');
    final st = store.settlementOf(view);
    expect(st.drinkPerPlayer['p0'], live.settlement.drinkPerPlayer['p0']! + 12000);
    expect(store.balanceAfter(view, 'p0'), before - 12000);
    final report = ShareService.sessionReport(store, view);
    expect(report, contains('nước ${vnd(st.drinkPerPlayer['p0']!)} → còn ${vnd(before - 12000)}'));

    await t.runAsync(() async {
      gate.complete();
      await save;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    expect(store.balanceOf('p0'), before - 12000, reason: 'đúng bằng số đã báo');
  }, variant: ios);

  testWidgets('lần sửa còn xếp hàng (chưa vào máy): biết là chưa gửi, xong thì báo', (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    late Completer<void> gate;
    late Future<void> sent;
    var sentDone = false;
    // Mất mạng: lệnh ghi vào máy được nhưng máy chủ không xác nhận.
    team.goOffline();
    await t.runAsync(() async {
      gate = Completer<void>();
      holdFirstWrite(team, gate);
      // Lần sửa buổi khác còn đang đọc dữ liệu (giữ hàng đợi), lần sửa s1 xếp sau.
      unawaited(store.editSession('s2', addDrink('p1', 'd2', 1)));
      unawaited(store.editSession('s1', addDrink('p0', 'd1', 1)));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      sent = store.editsSent('s1')..then((_) => sentDone = true);
    });
    expect(store.hasUnsentEdits('s1'), isTrue);
    expect(sentDone, isFalse);
    await t.runAsync(() async {
      gate.complete();
      // Không chờ máy chủ (mất mạng, chờ mãi): xong ngay khi lệnh ghi vào máy.
      await sent.timeout(const Duration(seconds: 3));
    });
    // Đã vào bộ nhớ máy dù máy chủ chưa nhận: lúc này mới được báo "đã lưu trên máy".
    expect(sentDone, isTrue);
    expect(store.hasUnsentEdits('s1'), isFalse);
    expect(store.isSavingSession('s1'), isTrue);
    expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 1);
    team.goOnline();
  }, variant: ios);

  testWidgets('mạng yếu: gán tin A (còn xếp hàng) rồi bỏ qua tin B: A được gán, B không quay lại',
      (t) async {
    final now = DateTime.now();
    ZaloPendingVote pending(String name, String zaloId) =>
        ZaloPendingVote(zaloId: zaloId, name: name, text: '1', vote: true, date: now);
    final a = pending('Long Phạm', 'z-long');
    final b = pending('Ngọc Spam', 'z-spam');
    final team = await FakeTeam.create(t,
        extra: (db, teamDoc) => teamDoc.collection('sessions').doc('s1').update({
              'zaloPending': [a.toMap(), b.toMap()],
            }));
    final store = team.store;
    final player = store.players.firstWhere((p) => p.id == 'p8');
    await t.runAsync(() async {
      final gate = Completer<void>();
      holdFirstWrite(team, gate);
      final s1 = store.sessionView('s1')!;
      final assign = ZaloVoteSync.resolvePending(store, s1, a, player);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final dismiss = ZaloVoteSync.dismissPending(store, store.sessionView('s1')!, b);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();
      await Future.wait([assign, dismiss]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    final s1 = await team.session(t, 's1');
    expect(s1.votes['p8'], isTrue);
    expect(s1.zaloPending, isEmpty, reason: 'tin vừa bỏ qua không được quay lại');

    // Hoàn tác: tin B về lại mục chờ.
    await t.runAsync(() => ZaloVoteSync.restorePending(store, 's1', b, 1));
    await team.settle(t);
    expect((await team.session(t, 's1')).zaloPending.map((e) => e.name), ['Ngọc Spam']);
  }, variant: ios);

  testWidgets('lần lưu hỏng trước khi gửi: lỗi chỉ tới người gọi, không thành lỗi không ai bắt',
      (t) async {
    final team = await FakeTeam.create(t);
    final errors = <Object>[];
    await t.runAsync(() async {
      team.repo.sendBatch = (batch) => throw StateError('hỏng');
      final runs = <Future<void> Function()>[
        () => team.repo.saveAndSettleExpense(Expense(
              id: team.repo.newExpenseId(),
              title: 'Bóng',
              amount: 60000,
              date: DateTime(2026, 12, 1),
              playerIds: const ['p0', 'p1'],
              createdAt: DateTime(2026, 12, 1),
            )),
        () => team.repo.deleteSession('s2'),
      ];
      for (final run in runs) {
        try {
          await run();
        } catch (e) {
          errors.add(e);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(errors, hasLength(2));
    expect(errors, everyElement(isA<StateError>()));
  }, variant: ios);
}
