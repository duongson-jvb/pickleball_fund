// Hàng đợi lưu buổi chơi khi mạng yếu / mất mạng, và các lần sửa đang chờ
// lưu giữ ở TeamStore (không ở từng màn hình).
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';

import 'support/harness.dart';

/// Thêm [delta] chai nước [drink] cho [pid] (giống nút +/− ở tab Nước).
Session? Function(Session) addDrink(String pid, String drink, int delta) => (l) {
      final drinks = {for (final e in l.drinks.entries) e.key: {...e.value}};
      final m = drinks.putIfAbsent(pid, () => {});
      final qty = (m[drink] ?? 0) + delta;
      if (qty <= 0) {
        m.remove(drink);
      } else {
        m[drink] = qty;
      }
      if (m.isEmpty) drinks.remove(pid);
      return l.copyWith(drinks: drinks);
    };

Expense _expense(FakeTeam team, String title) => Expense(
      id: team.repo.newExpenseId(),
      title: title,
      amount: 60000,
      date: DateTime(2026, 12, 1),
      playerIds: const ['p0', 'p1'],
      createdAt: DateTime(2026, 12, 1),
    );

/// Giữ lệnh ghi ĐẦU TIÊN đi qua hàng đợi lưu cho tới khi [gate] mở (mạng rất
/// yếu): mọi việc xếp sau nó phải chờ, chưa đọc chưa ghi gì.
/// Gọi trong `t.runAsync`: Completer tạo ngoài đó không bao giờ chạy tiếp.
void holdFirstWrite(FakeTeam team, Completer<void> gate) {
  final fakeSend = team.repo.sendBatch;
  var first = true;
  team.repo.sendBatch = (batch) {
    if (!first) return fakeSend(batch);
    first = false;
    final applied = gate.future.then((_) => fakeSend(batch).applied);
    return (applied: applied, acked: applied);
  };
}

void main() {
  testWidgets('mất mạng: mọi lần sửa đều vào bộ nhớ máy theo thứ tự, không kẹt sau lần đầu',
      (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    team.goOffline();

    final saves = <Future<bool>>[];
    await t.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        saves.add(store.editSession('s1', addDrink('p0', 'd1', 1)));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await team.settle(t);

    // Cả 3 lần đã nằm trong Firestore (bộ nhớ máy) dù máy chủ chưa xác nhận:
    // tắt app lúc này cũng không mất, mở lại màn vẫn thấy 3.
    expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 3);
    expect(store.sessionView('s1')!.drinkQty('p0', 'd1'), 3, reason: 'không cộng trùng');
    expect(store.isSavingSession('s1'), isTrue, reason: 'chưa gửi được lên máy chủ');

    team.goOnline();
    late List<bool> results;
    await t.runAsync(() async => results = await Future.wait(saves));
    await team.settle(t);
    expect(results, [true, true, true]);
    expect(store.isSavingSession('s1'), isFalse);
    expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 3);
    expect(store.sessionView('s1')!.drinkQty('p0', 'd1'), 3);
  }, variant: ios);

  testWidgets('lần sửa chưa ghi xong vẫn hiện ở mọi nơi đọc buổi (mở lại màn không mất)',
      (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    late Completer<void> gate;
    final saves = <Future<bool>>[];
    await t.runAsync(() async {
      gate = Completer<void>();
      holdFirstWrite(team, gate);
      // Hàng đợi đang bận một chi phí (mạng rất yếu): 3 lần sửa xếp sau.
      unawaited(team.repo.saveAndSettleExpense(_expense(team, 'Bóng')));
      for (var i = 0; i < 3; i++) {
        saves.add(store.editSession('s1', addDrink('p0', 'd1', 1)));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await team.settle(t);
    expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 0, reason: 'chưa ghi gì');
    // Màn mới mở (đọc từ store) thấy ngay 3, không phải 0.
    expect(store.sessionView('s1')!.drinkQty('p0', 'd1'), 3);
    expect(store.isSavingSession('s1'), isTrue);

    // Vote mới từ máy khác vẫn hiện ngay, không bị bản đang chờ che mất.
    await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').update({
          'votes.p2': true,
          'voteTimes.p2': Timestamp.fromDate(DateTime(2026, 12, 1, 9)),
        }));
    await team.settle(t);
    expect(store.sessionView('s1')!.votes['p2'], isTrue);
    expect(store.sessionView('s1')!.drinkQty('p0', 'd1'), 3);

    await t.runAsync(() async {
      gate.complete();
      await Future.wait(saves);
    });
    await team.settle(t);
    final saved = await team.session(t, 's1');
    expect(saved.drinkQty('p0', 'd1'), 3);
    expect(saved.votes['p2'], isTrue, reason: 'lưu trên bản mới nhất, không đè vote máy khác');
    expect(store.sessionView('s1')!.drinkQty('p0', 'd1'), 3, reason: 'không cộng trùng sau khi ghi');
    expect(store.isSavingSession('s1'), isFalse);
  }, variant: ios);

  testWidgets('một lần lưu hỏng chỉ bỏ đúng lần đó, các lần khác vẫn lưu', (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    final fakeSend = team.repo.sendBatch;
    var n = 0;
    team.repo.sendBatch = (batch) {
      n++;
      if (n != 2) return fakeSend(batch);
      final denied = Future<void>.error(
          FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
      return (applied: denied, acked: denied);
    };

    Object? error;
    late List<bool> ok;
    await t.runAsync(() async {
      final a = store.editSession('s1', addDrink('p0', 'd1', 1));
      final b = store.editSession('s1', addDrink('p0', 'd2', 1)).catchError((Object e) {
        error = e;
        return false;
      });
      final c = store.editSession('s1', addDrink('p0', 'd3', 1));
      ok = await Future.wait([a, b, c]);
    });
    await team.settle(t);
    expect(error, isA<FirebaseException>());
    expect(ok, [true, false, true]);
    final saved = await team.session(t, 's1');
    expect(saved.drinkQty('p0', 'd1'), 1);
    expect(saved.drinkQty('p0', 'd2'), 0);
    expect(saved.drinkQty('p0', 'd3'), 1);
    expect(store.sessionView('s1')!.drinkQty('p0', 'd2'), 0);
    expect(store.isSavingSession('s1'), isFalse);
  }, variant: ios);

  testWidgets('xoá buổi xếp sau các lần sửa đang chờ: không ghi lại buổi vừa xoá', (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    await t.runAsync(() async {
      final gate = Completer<void>();
      holdFirstWrite(team, gate);
      unawaited(store.editSession('s1', addDrink('p0', 'd1', 1)));
      final deleted = store.repo.deleteSession('s1');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      await deleted;
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await team.settle(t);
    final doc = await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get());
    expect(doc!.exists, isFalse);
    expect(store.sessionView('s1'), isNull);
  }, variant: ios);

  testWidgets('mất mạng: xoá buổi vẫn xoá ngay trên máy dù còn lần sửa chưa gửi được', (t) async {
    final team = await FakeTeam.create(t);
    final store = team.store;
    team.goOffline();
    await t.runAsync(() async {
      unawaited(store.editSession('s1', addDrink('p0', 'd1', 1)));
      unawaited(store.repo.deleteSession('s1'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await team.settle(t);
    final doc = await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get());
    expect(doc!.exists, isFalse);
    team.goOnline();
  }, variant: ios);

  testWidgets('chi phí: mất mạng vẫn ghi vào máy, lần lưu sau không kẹt', (t) async {
    final team = await FakeTeam.create(t);
    team.goOffline();
    await t.runAsync(() async {
      for (final title in ['Bóng', 'Nước đá']) {
        unawaited(team.repo.saveAndSettleExpense(_expense(team, title)));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    final docs = await t.runAsync(() => team.repo.expenses.get());
    expect(docs!.docs.map((d) => d['title']).toSet(), {'Bóng', 'Nước đá'});
    team.goOnline();
  }, variant: ios);

  testWidgets('mất mạng: xoá người chơi gỡ người đó khỏi mọi buổi và chi phí ngay trên máy', (t) async {
    final team = await FakeTeam.create(t);
    // Chi phí chia cho p0, p1 (lưu khi còn mạng).
    await t.runAsync(() => team.repo.saveAndSettleExpense(_expense(team, 'Bóng')));
    await team.settle(t);
    team.goOffline();
    late Future<void> deleting;
    var done = false;
    await t.runAsync(() async {
      deleting = team.repo.deletePlayer('p0')..then((_) => done = true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await team.settle(t);
    // Máy chủ chưa nhận bước nào mà mọi bước đã vào bộ nhớ máy: tắt app lúc
    // này thì khi có mạng vẫn gửi đủ, không còn tiền "ma" của người đã xoá.
    expect(done, isFalse, reason: 'máy chủ chưa nhận');
    final player = await t.runAsync(() => team.repo.players.doc('p0').get());
    expect(player!.exists, isFalse);
    for (final id in ['s0', 's1']) {
      expect((await team.session(t, id)).mentions('p0'), isFalse, reason: 'buổi $id còn người đã xoá');
    }
    final expenses = await t.runAsync(() => team.repo.expenses.get());
    expect(expenses!.docs.single['playerIds'], ['p1']);
    final rows = await t.runAsync(() => team.repo.ledger.where('playerId', isEqualTo: 'p0').get());
    expect(rows!.docs, isEmpty, reason: 'không còn dòng sổ quỹ nào của người đã xoá');

    team.goOnline();
    await t.runAsync(() => deleting);
    expect(done, isTrue);
  }, variant: ios);

  testWidgets('xoá chi phí xếp sau lần sửa chi phí đó đang chờ: không ghi lại chi phí vừa xoá',
      (t) async {
    final team = await FakeTeam.create(t);
    final expense = _expense(team, 'Bóng');
    await t.runAsync(() => team.repo.saveAndSettleExpense(expense));
    await team.settle(t);
    await t.runAsync(() async {
      final gate = Completer<void>();
      holdFirstWrite(team, gate);
      // Sửa tên lúc mạng rất yếu (lần ghi bị giữ) rồi xoá luôn.
      unawaited(team.repo.saveAndSettleExpense(expense.copyWith(title: 'Bóng Franklin')));
      final deleted = team.repo.deleteExpense(expense.id);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      await deleted;
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await team.settle(t);
    final doc = await t.runAsync(() => team.repo.expenses.doc(expense.id).get());
    expect(doc!.exists, isFalse);
    final charges =
        await t.runAsync(() => team.repo.ledger.where('refId', isEqualTo: expense.id).get());
    expect(charges!.docs, isEmpty, reason: 'không còn tiền trừ của chi phí đã xoá');
  }, variant: ios);
}
