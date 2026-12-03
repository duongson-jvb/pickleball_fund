// Màn Nộp quỹ, Quỹ chung, Thêm/Sửa chi phí và danh sách Chi phí trên iPhone:
// bàn phím, ô chọn người, bảng thao tác, chữ lớn, báo kết quả khi lưu / xoá.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/dashboard_screen.dart';
import 'package:pickleball_fund/screens/expenses/expense_form_screen.dart';
import 'package:pickleball_fund/screens/expenses/expenses_screen.dart';
import 'package:pickleball_fund/screens/fund/common_fund_screen.dart';
import 'package:pickleball_fund/screens/fund/deposit_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_detail_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/utils/format.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

// ------------------------------------------------------------------ bộ dựng

/// Màn gốc có nút "Mở" đẩy [screen] lên (như mở từ Tổng quan), để màn tự đóng
/// được sau khi lưu.
Widget _opener(Widget screen) => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => screen)),
            child: const Text('Mở'),
          ),
        ),
      ),
    );

/// Màn gốc mở được form Thêm chi phí, màn Chi phí, form Nộp quỹ và buổi s1 (như
/// đi qua lại giữa các tab ở sân).
Widget _expenseThenSession() => Builder(
      builder: (context) {
        Widget open(String label, Widget screen) => TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => screen)),
              child: Text(label),
            );
        return Scaffold(
          body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              open('Mở chi phí', const ExpenseFormScreen()),
              open('Mở danh sách chi phí', const ExpensesScreen()),
              open('Mở nộp quỹ', const DepositScreen()),
              open('Mở buổi', const SessionDetailScreen(sessionId: 's1')),
            ]),
          ),
        );
      },
    );

/// Dựng app của [team] (hoặc của [store] nếu có, cùng theme / hành động bàn
/// phím như app thật) rồi mở [screen].
Future<void> _open(WidgetTester t, FakeTeam team, Widget screen, {TeamStore? store}) async {
  final app = team.app(_opener(screen)) as TeamScope;
  await t.pumpWidget(store == null ? app : TeamScope(store: store, child: app.child));
  await team.settle(t);
  await t.tap(find.text('Mở'));
  await t.pumpAndSettle();
}

/// Kho dữ liệu điều khiển được: giữ lệnh ghi chưa xong (mạng chậm, mất mạng)
/// hoặc cho lệnh ghi kế tiếp báo lỗi.
class _ScriptedRepo extends TeamRepository {
  _ScriptedRepo(super.teamId, {super.firestore}) {
    sendBatch = FakeTeam.fakeSend;
  }

  /// Lệnh ghi chờ tới khi [Completer] này xong.
  Completer<void>? hold;

  /// Lỗi cho lệnh ghi kế tiếp (một lần).
  Object? failNext;

  /// Mất mạng ở sân: lệnh xoá chi phí đã vào bộ nhớ máy (Firestore giả đã xoá)
  /// nhưng máy chủ chưa xác nhận tới khi [Completer] này xong.
  Completer<void>? unacked;

  final expenseIds = <String>[];

  Future<void> _gate() async {
    final h = hold;
    if (h != null) await h.future;
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
  }

  @override
  Future<void> deposit(
      {required String playerId, required int amount, String note = '', DateTime? date}) async {
    await _gate();
    await super.deposit(playerId: playerId, amount: amount, note: note, date: date);
  }

  @override
  Future<void> addCommonFund({required int amount, String note = '', DateTime? date}) async {
    await _gate();
    await super.addCommonFund(amount: amount, note: note, date: date);
  }

  @override
  Future<void> deleteLedgerEntry(String id) async {
    await _gate();
    await super.deleteLedgerEntry(id);
  }

  /// Lệnh đi qua hàng đợi lưu: chờ [hold] (hàng đợi còn đang đọc máy chủ, chưa
  /// ghi gì vào bộ nhớ máy) / lỗi [failNext] trước khi gửi, như lúc mạng yếu.
  SentWrite _gated(SentWrite Function() send) {
    final sent = _gate().then((_) => send());
    final applied = sent.then((w) => w.applied);
    // Như hàng đợi thật: lỗi tới cả hai mốc, nơi chỉ chờ một mốc vẫn không
    // để lỗi kia thành lỗi không ai bắt.
    applied.ignore();
    return (applied: applied, acked: sent.then((w) => w.acked));
  }

  @override
  SentWrite queueExpenseSave(Expense expense) {
    expenseIds.add(expense.id);
    return _gated(() => super.queueExpenseSave(expense));
  }

  @override
  SentWrite queueExpenseDelete(String id) {
    final sent = _gated(() => super.queueExpenseDelete(id));
    final u = unacked;
    if (u == null) return sent;
    return (applied: sent.applied, acked: sent.acked.then((_) => u.future));
  }
}

/// Đếm số lần tính lại số dư (mỗi lần là duyệt cả sổ quỹ).
class _CountingStore extends TeamStore {
  _CountingStore(super.repo, {super.auth});
  int balanceReads = 0;

  @override
  Map<String, int> get balances {
    balanceReads++;
    return super.balances;
  }
}

/// TeamStore thứ hai trên cùng Firestore giả của [team].
Future<S> _store<S extends TeamStore>(
    WidgetTester t, FakeTeam team, S Function(TeamRepository repo, FakeAuth auth) make,
    {TeamRepository? repo, bool admin = true}) async {
  late S store;
  await t.runAsync(() async {
    store = make(repo ?? TeamRepository(FakeTeam.teamId, firestore: team.db), FakeAuth(admin: admin));
    for (var i = 0; i < 100 && !store.isReady; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return store;
}

Future<(TeamStore, _ScriptedRepo)> _scripted(WidgetTester t, FakeTeam team, {bool admin = true}) async {
  final repo = _ScriptedRepo(FakeTeam.teamId, firestore: team.db);
  final store = await _store(t, team, (r, a) => TeamStore(r, auth: a), repo: repo, admin: admin);
  return (store, repo);
}

FirebaseException _offline() => FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
const _offlineText = 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';

Finder _field(String label) => find.widgetWithText(TextField, label);

EditableText _editable(WidgetTester t, String label) => t.widget<EditableText>(
    find.descendant(of: _field(label), matching: find.byType(EditableText)));

bool _hasFocus(WidgetTester t, String label) => _editable(t, label).focusNode.hasFocus;

Future<List<Map<String, dynamic>>> _docs(WidgetTester t, FakeTeam team, String collection) async {
  late List<Map<String, dynamic>> out;
  await t.runAsync(() async {
    final snap = await team.teamDoc.collection(collection).get();
    out = [for (final d in snap.docs) {'id': d.id, ...d.data()}];
  });
  return out;
}

/// Ghi thẳng một chi phí (đã tính tiền) vào Firestore giả.
Future<void> _addExpense(WidgetTester t, FakeTeam team,
    {String id = 'e1', String title = 'Mua bóng', int amount = 900000, List<String> playerIds = const []}) async {
  await t.runAsync(() => team.repo.saveAndSettleExpense(Expense(
      id: id, title: title, amount: amount, date: DateTime.now(), playerIds: playerIds, createdAt: DateTime.now())));
  await team.settle(t);
}

Future<void> _addCommonFund(WidgetTester t, FakeTeam team, int amount, {String note = 'Tài trợ'}) async {
  await t.runAsync(() => team.repo.addCommonFund(amount: amount, note: note));
  await team.settle(t);
}

/// Validate có lỗi trên iOS đặt lịch đọc lỗi cho VoiceOver sau 1 giây: chạy hết
/// trước khi test xong.
Future<void> _flushAnnouncements(WidgetTester t) => t.pump(const Duration(seconds: 2));

/// Khổ máy x cỡ chữ để thử phím Tiếp khi bàn phím đang mở.
const _nextCases = [
  (Device.se, 1.0),
  (Device.se, 1.35),
  (Device.se, 2.0),
  (Device.iphone15, 1.0),
  (Device.iphone15, 2.0),
];

/// Như người dùng: chạm ô [from] (bàn phím [device] hiện lên), bấm phím Tiếp.
/// Con trỏ phải sang đúng ô [to] và bàn phím vẫn mở, không nhảy vào nút ghim
/// dưới cùng / nút của hộp thoại (bàn phím cụp, ô kế tiếp không được gõ).
/// [scroll] = false: chạm ô ngay chỗ nó đang nằm, không cuộn trước.
Future<void> _expectNextGoesTo(WidgetTester t, Device device, String from, String to,
    {bool scroll = true}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  if (scroll) {
    await t.ensureVisible(_field(from));
    await t.pumpAndSettle();
  }
  await t.tap(_field(from));
  await t.pump();
  await setKeyboard(t, device.keyboard);
  await t.pumpAndSettle();
  expect(_hasFocus(t, from), isTrue);
  await t.testTextInput.receiveAction(TextInputAction.next);
  await t.pumpAndSettle();
  final now = FocusManager.instance.primaryFocus;
  expect(_hasFocus(t, to), isTrue, reason: '"$from" → Tiếp phải sang "$to", con trỏ đang ở $now');
  expect(t.testTextInput.isVisible, isTrue, reason: 'Tiếp không được cụp bàn phím');
}

/// Thêm [n] người chơi đang hoạt động (tên ngắn, như nhóm đông).
Future<void> _addPlayers(WidgetTester t, FakeTeam team, int n) async {
  const names = ['Hùng', 'Tuấn Anh', 'Minh', 'Lan Anh', 'Quân', 'Thảo', 'Dũng', 'Hà', 'Sơn', 'Trang',
      'Việt', 'Hoa', 'Nam', 'Ngọc', 'Phúc', 'Mai', 'Khoa', 'Linh', 'Tú', 'Yến'];
  await t.runAsync(() async {
    for (var i = 0; i < n; i++) {
      await team.teamDoc.collection('players').doc('x$i').set({
        'name': names[i % names.length],
        'active': true,
        'createdAt': Timestamp.fromDate(DateTime.now()),
      });
    }
  });
  await team.settle(t, rounds: 5);
}

/// Sóng yếu ở sân (có sóng mà rất chậm): hàng đợi lưu còn đang đọc máy chủ,
/// lệnh ghi chưa được gửi nên CHƯA vào bộ nhớ máy cho tới khi [Completer] trả
/// về xong. Sau đó lệnh ghi vào máy, máy chủ không xác nhận (mất mạng hẳn).
Completer<void> _weakSignal(FakeTeam team) {
  final gate = Completer<void>();
  team.repo.sendBatch = (batch) {
    final applied = gate.future.then((_) => batch.commit());
    return (applied: applied, acked: applied.then((_) => Completer<void>().future));
  };
  return gate;
}

/// Đoạn chữ trong [row] hẹp hơn từ dài nhất của nó: bị bẻ giữa từ, giữa ngày
/// ("02/12/20" / "26").
List<String> _brokenTexts(WidgetTester t, Finder row) => [
      for (final p in t.renderObjectList<RenderParagraph>(
          find.descendant(of: row, matching: find.byType(RichText))))
        if (p.getMinIntrinsicWidth(double.infinity) > p.size.width + 0.5)
          '"${p.text.toPlainText()}" rộng ${p.size.width.toStringAsFixed(1)}pt, '
              'từ dài nhất ${p.getMinIntrinsicWidth(double.infinity).toStringAsFixed(1)}pt',
    ];

/// Như người dùng: vuốt xuống tới cuối vùng cuộn (từng lần kéo tay, chờ dừng hẳn).
Future<void> _swipeToEnd(WidgetTester t) async {
  final list = verticalList();
  final position = t.state<ScrollableState>(list).position;
  for (var i = 0; i < 20 && position.pixels < position.maxScrollExtent; i++) {
    await t.drag(list, const Offset(0, -250));
    await t.pumpAndSettle();
  }
}

/// Vuốt lên từng chút tới khi [target] nằm trọn trong khung nhìn, gần mép trên.
/// (Lần kéo 60 điểm cuộn được khoảng 40 điểm: phần đầu là ngưỡng bắt đầu kéo.)
Future<void> _swipeBackTo(WidgetTester t, Finder target) async {
  final list = verticalList();
  final top = t.getRect(list).top;
  for (var i = 0; i < 80; i++) {
    if (target.evaluate().isNotEmpty && t.getRect(target).top >= top + 4) return;
    await t.drag(list, const Offset(0, 60));
    await t.pumpAndSettle();
  }
  fail('không vuốt lên tới được $target');
}

/// Bàn phím của [device] trượt từ [from] tới [to] (pt) qua 15 khung hình 16ms như
/// iPhone (lúc bàn phím mở thì vùng an toàn dưới đáy bằng 0). [frame] chạy sau
/// mỗi khung hình. Không chờ yên sau đó.
Future<void> _slideKeyboard(WidgetTester t, Device device, double from, double to,
    {void Function(int i)? frame}) async {
  final dpr = t.view.devicePixelRatio;
  for (var i = 1; i <= 15; i++) {
    final k = 1 - (1 - i / 15) * (1 - i / 15);
    final h = from + (to - from) * k;
    t.view.viewInsets = FakeViewPadding(bottom: h * dpr);
    t.view.padding =
        FakeViewPadding(top: t.view.padding.top, bottom: h > 0 ? 0 : device.bottom * dpr);
    await t.pump(const Duration(milliseconds: 16));
    frame?.call(i);
  }
}

/// Chạm ô [field] (đã cuộn cho thấy) như người dùng, bàn phím trượt lên, gõ [text].
Future<void> _typeIn(WidgetTester t, Device device, Finder field, String text) async {
  await t.ensureVisible(field);
  await t.pumpAndSettle();
  await t.tap(field);
  await t.pump();
  await _slideKeyboard(t, device, 0, device.keyboard);
  await t.pumpAndSettle();
  await t.enterText(field, text);
  await t.pump();
}

/// Phần thân của thanh báo đang hiện (không gồm lề trong suốt quanh nó).
Rect _snackRect(WidgetTester t) =>
    t.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);

/// Dải dặn "Mạng yếu… Đừng tắt app." ở dưới cùng màn hình.
Rect _stripRect(WidgetTester t) => t.getRect(find.byType(SlowSaveStrip));

/// Chỗ trống giữ chỗ ở cuối form ([KeepScrollExtentOnGrow.end]) đang cao bao nhiêu.
double _growSpace(WidgetTester t) => t.getSize(find.byWidget(KeepScrollExtentOnGrow.end)).height;

/// Tiêu đề hẹp hơn từ dài nhất của nó (chữ bị bẻ giữa từ, mỗi dòng vài chữ cái).
List<String> _crushedTitles(WidgetTester t) => [
      for (final tile in t.widgetList<ListTile>(find.byType(ListTile)))
        if (tile.title != null)
          for (final p in t.renderObjectList<RenderParagraph>(
              find.descendant(of: find.byWidget(tile.title!), matching: find.byType(RichText))).take(1))
            if (p.getMinIntrinsicWidth(double.infinity) > p.size.width + 0.5)
              '"${p.text.toPlainText()}" rộng ${p.size.width.toStringAsFixed(1)}pt, '
                  'từ dài nhất ${p.getMinIntrinsicWidth(double.infinity).toStringAsFixed(1)}pt',
    ];

void main() {
  setUpAll(loadAppFonts);

  // ================================================================ Nộp quỹ
  group('Nộp quỹ', () {
    testWidgets('mở từ Tổng quan: chưa bật bàn phím; chọn người xong là gõ số tiền luôn', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen());
      expect(t.testTextInput.isVisible, isFalse, reason: 'việc đầu tiên là chọn người nộp');

      await t.tap(find.byType(DropdownButtonFormField<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Bình').last);
      await t.pumpAndSettle();
      expect(_hasFocus(t, 'Số tiền'), isTrue);
      expect(t.testTextInput.isVisible, isTrue);
    }, variant: ios);

    testWidgets('mở từ chi tiết một người: bàn phím số bật sẵn, phím Return sang ô Ghi chú', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
      expect(_hasFocus(t, 'Số tiền'), isTrue);
      expect(t.testTextInput.isVisible, isTrue);
      final amount = _editable(t, 'Số tiền');
      expect(amount.keyboardType, AmountField.keyboardType, reason: 'bàn phím có Return và ABC (50k, 1tr)');
      expect(amount.textInputAction, TextInputAction.next);

      await t.enterText(_field('Số tiền'), '50k');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_hasFocus(t, 'Ghi chú (tuỳ chọn)'), isTrue);
      expect(t.testTextInput.isVisible, isTrue);
    }, variant: ios);

    testWidgets('bàn phím đang mở trên iPhone SE: nút Cập nhật quỹ vẫn nằm ngay trên bàn phím', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      final button = t.getRect(find.widgetWithText(FilledButton, 'Cập nhật quỹ'));
      expect(button.bottom, lessThanOrEqualTo(Device.se.size.height - Device.se.keyboard));
      expect(button.top, greaterThan(kToolbarHeight + Device.se.top));
    }, variant: ios);

    testWidgets('người đã ngưng hoạt động: ô Người nộp vẫn hiện tên kèm "(ngưng)" và lưu đúng người', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p7'));
      expect(t.takeException(), isNull, reason: 'trước đây: assert "exactly one item" của dropdown');
      expect(find.text('Lê Văn Tám (ngưng)'), findsOneWidget);

      await t.enterText(_field('Số tiền'), '100000');
      await t.tap(find.text('Cập nhật quỹ'));
      await t.pumpAndSettle();
      await team.settle(t);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['playerId'] == 'p7' && d['amount'] == 100000), hasLength(1));
    }, variant: ios);

    for (final scale in [1.35, 2.0]) {
      testWidgets('tên dài, chữ x$scale trên iPhone SE: ô Người nộp không tràn, số dư vẫn thấy', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const DepositScreen(initialPlayerId: 'p3'));
        expect(t.takeException(), isNull);
        final balance = vnd(team.store.balanceOf('p3'));
        final shown = find.descendant(
            of: find.byType(DropdownButtonFormField<String>), matching: find.text(balance));
        expect(shown, findsOneWidget);
        expect(t.getRect(shown).right, lessThanOrEqualTo(Device.se.size.width));

        await t.tap(find.byType(DropdownButtonFormField<String>));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'menu cũng không tràn');
      }, variant: ios);
    }

    testWidgets('danh sách người nộp xếp theo vần, không theo ngày thêm', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen());
      final items = t.widget<DropdownButton<String>>(find.byType(DropdownButton<String>)).items!;
      final names = [for (final i in items) team.store.playerName(i.value!)];
      expect(names.where((n) => !n.startsWith('🌸')), [
        'An',
        'Ánh',
        'Bình',
        'Cường',
        'Đức',
        'Nguyễn Thị Phương Thảo',
        'Phạm Hoàng Long',
        'Trần Đức Minh Khôi',
      ]);
      expect(names, isNot(contains('Lê Văn Tám')), reason: 'người đã ngưng không có trong danh sách');
    }, variant: ios);

    testWidgets('gõ số tiền: mỗi lần dựng lại chỉ tính số dư một lần', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final store = await _store(t, team, (r, a) => _CountingStore(r, auth: a));
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'), store: store);
      store.balanceReads = 0;
      await t.enterText(_field('Số tiền'), '5');
      await t.pump();
      expect(store.balanceReads, 1, reason: 'trước đây mỗi người một lần (9 lần mỗi phím)');
    }, variant: ios);

    testWidgets('báo lỗi rồi, sửa đúng thì dòng đỏ tự mất (không phải bấm lưu lại)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
      await t.tap(find.text('Cập nhật quỹ'));
      await t.pumpAndSettle();
      expect(find.text('Nhập số tiền hợp lệ'), findsOneWidget);

      await t.enterText(_field('Số tiền'), '200k');
      await t.pumpAndSettle(); // chờ dòng lỗi mờ hẳn
      expect(find.text('Nhập số tiền hợp lệ'), findsNothing);
      expect(find.byType(DepositScreen), findsOneWidget, reason: 'chưa lưu');
      await _flushAnnouncements(t);
    }, variant: ios);

    testWidgets('mạng chậm: nút quay trong lúc gửi; quá 8 giây thì đóng màn, báo sẽ gửi khi có mạng',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      repo.hold = Completer<void>();
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'), store: store);
      await t.enterText(_field('Số tiền'), '150000');
      await t.tap(find.text('Cập nhật quỹ'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Cập nhật quỹ')).onPressed, isNull);

      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsNothing);
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);

      // Có mạng lại: lệnh ghi đi tiếp, đúng một khoản nộp.
      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['playerId'] == 'p1' && d['amount'] == 150000), hasLength(1));
    }, variant: ios);

    testWidgets('ghi lỗi: báo lỗi dễ hiểu, màn còn nguyên để bấm lại', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      repo.failNext = _offline();
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'), store: store);
      await t.enterText(_field('Số tiền'), '150000');
      await t.tap(find.text('Cập nhật quỹ'));
      await t.pump();
      await t.pump();
      expect(find.text('Không lưu được: $_offlineText'), findsOneWidget);
      expect(find.byType(DepositScreen), findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(_editable(t, 'Số tiền').controller.text, '150000');

      await t.tap(find.text('Cập nhật quỹ'));
      await t.pumpAndSettle();
      await team.settle(t);
      expect(find.byType(DepositScreen), findsNothing);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['playerId'] == 'p1' && d['amount'] == 150000), hasLength(1));
    }, variant: ios);

    testWidgets('người đã ngưng: lỡ chọn sang người khác thì mở lại ô chọn vẫn còn người đó, nộp đúng người',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p7'));
      final dropdown = find.byType(DropdownButtonFormField<String>);
      await t.tap(dropdown);
      await t.pumpAndSettle();
      await t.tap(find.text('An').last); // chọn nhầm
      await t.pumpAndSettle();
      expect(find.text('Lê Văn Tám (ngưng)'), findsNothing);

      await t.tap(dropdown);
      await t.pumpAndSettle();
      final items = t.widget<DropdownButton<String>>(find.byType(DropdownButton<String>)).items!;
      expect(items.map((i) => i.value), contains('p7'), reason: 'người mở màn này để nộp phải chọn lại được');
      await t.tap(find.text('Lê Văn Tám (ngưng)').last);
      await t.pumpAndSettle();
      expect(find.text('Lê Văn Tám (ngưng)'), findsOneWidget, reason: 'menu đã đóng, ô hiện đúng người');

      await t.enterText(_field('Số tiền'), '120000');
      await t.tap(find.text('Cập nhật quỹ'));
      await t.pumpAndSettle();
      await team.settle(t);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['amount'] == 120000).map((d) => d['playerId']).toList(), ['p7']);
    }, variant: ios);

    for (final (device, scale) in _nextCases) {
      testWidgets('${device.name} chữ x$scale, bàn phím mở: Tiếp ở Số tiền sang Ghi chú, không sang nút Cập nhật quỹ',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const DepositScreen());
        await _expectNextGoesTo(t, device, 'Số tiền', 'Ghi chú (tuỳ chọn)');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('ô Người nộp: chọn lại đúng người đang chọn, hay chạm ra ngoài, thì menu đóng và giữ người cũ',
        (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
      expect(t.testTextInput.isVisible, isTrue, reason: 'Số tiền đang gõ');
      final dropdown = find.byType(DropdownButtonFormField<String>);
      await t.tap(dropdown);
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isFalse, reason: 'mở ô chọn là cất bàn phím');
      expect(find.text('Bình'), findsNWidgets(2), reason: 'menu đang mở');
      await t.tap(find.text('Bình').last);
      await t.pumpAndSettle();
      expect(find.text('Bình'), findsOneWidget, reason: 'chọn lại đúng người: menu đóng');

      await t.tap(dropdown);
      await t.pumpAndSettle();
      await t.tapAt(const Offset(8, 640)); // ngoài menu
      await t.pumpAndSettle();
      expect(find.text('Bình'), findsOneWidget, reason: 'chạm ra ngoài: menu đóng');
      expect(find.text('An'), findsNothing);
    }, variant: ios);

    testWidgets('Xong ở Ghi chú chỉ cất bàn phím (bên dưới còn ô Ngày), không lưu', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
      await t.enterText(_field('Số tiền'), '50k');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      await t.enterText(_field('Ghi chú (tuỳ chọn)'), 'Tiền tháng 12');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await team.settle(t);
      expect(t.testTextInput.isVisible, isFalse);
      expect(find.byType(DepositScreen), findsOneWidget, reason: 'chỉ nút Cập nhật quỹ mới lưu');
      expect((await _docs(t, team, 'ledger')).where((d) => d['amount'] == 50000), isEmpty);
    }, variant: ios);

    testWidgets('chữ AX3 trên iPhone SE: số dư trong ô Người nộp không phóng quá cỡ, tên còn chỗ', (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p3'));
      expect(t.takeException(), isNull);
      final field = find.byType(DropdownButtonFormField<String>);
      final balance = find.descendant(of: field, matching: find.text(vnd(team.store.balanceOf('p3'))));
      expect(MediaQuery.textScalerOf(t.element(balance)).scale(10), lessThanOrEqualTo(10 * ListTrailing.maxScale));
      final name = find.descendant(of: field, matching: find.text('Nguyễn Thị Phương Thảo'));
      expect(t.getSize(name).width, greaterThanOrEqualTo(t.getSize(balance).width),
          reason: 'tên dài bị cắt "…" nhưng không bị số dư lấn hết chỗ');
    }, variant: ios);

    // Chọn người nộp xong con trỏ tự sang Số tiền, bàn phím trượt lên: Flutter chỉ
    // cuộn cho thấy dòng con trỏ, chữ lớn trên máy nhỏ là dòng gợi ý khuất sau nút.
    for (final (scale, keyboard) in [(2.35, 216.0), (1.65, 260.0), (2.0, 260.0)]) {
      testWidgets(
          'iPhone SE chữ x$scale, bàn phím ${keyboard.toInt()}pt: chọn người nộp, con trỏ tự sang '
          'Số tiền: thấy trọn ô và dòng gợi ý "Ví dụ: 50000, 50k, 1tr" trên nút Cập nhật quỹ',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const DepositScreen());
        await t.tap(find.byType(DropdownButtonFormField<String>));
        await t.pumpAndSettle();
        await t.tap(find.text('Bình').last);
        await t.pumpAndSettle();
        expect(_hasFocus(t, 'Số tiền'), isTrue, reason: 'tiền đề: con trỏ sang Số tiền');
        await _slideKeyboard(t, Device.se, 0, keyboard);
        await t.pumpAndSettle();
        final view = t.getRect(verticalList());
        final amount = find.byType(AmountField);
        final helper = find.descendant(of: amount, matching: find.text(AmountField.hint));
        expect(t.getRect(amount).top, greaterThanOrEqualTo(view.top - 0.5));
        expect(t.getRect(helper).bottom, lessThanOrEqualTo(view.bottom + 0.5),
            reason: 'dòng gợi ý khuất sau nút Cập nhật quỹ');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'iPhone SE chữ x2.0, bàn phím 260pt, mở từ chi tiết một người (Số tiền nhận con trỏ ngay): '
        'thấy trọn ô và dòng gợi ý trên nút Cập nhật quỹ', (t) async {
      useDevice(t, Device.se, textScale: 2.0);
      final team = await FakeTeam.create(t);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
      expect(_hasFocus(t, 'Số tiền'), isTrue);
      await _slideKeyboard(t, Device.se, 0, 260);
      await t.pumpAndSettle();
      final view = t.getRect(verticalList());
      final amount = find.byType(AmountField);
      final helper = find.descendant(of: amount, matching: find.text(AmountField.hint));
      expect(t.getRect(amount).top, greaterThanOrEqualTo(view.top - 0.5));
      expect(t.getRect(helper).bottom, lessThanOrEqualTo(view.bottom + 0.5));
    }, variant: ios);

    // Đang gõ Ghi chú (form đã cuộn xuống) mà chạm ô Người nộp phía trên: bàn phím
    // cất, trước đây cả form trượt xuống dưới ngón tay, chạm lại chỗ cũ là trúng
    // nút "Tất cả (chia đều)".
    for (final (device, scale) in [(Device.se, 1.35), (Device.iphone15, 2.0)]) {
      testWidgets(
          '${device.name} chữ x$scale, đang gõ Ghi chú: chạm ô Người nộp phía trên thì bàn phím '
          'cất dần mà ô không trượt dưới ngón tay; chọn lại đúng người rồi chạm lại đúng chỗ đó vẫn '
          'mở ô chọn, không trúng nút "Tất cả (chia đều)"', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const DepositScreen(initialPlayerId: 'p1'));
        await _slideKeyboard(t, device, 0, device.keyboard);
        await t.pumpAndSettle();
        await t.enterText(_field('Số tiền'), '50k');
        await t.testTextInput.receiveAction(TextInputAction.next);
        await t.pumpAndSettle();
        await t.enterText(_field('Ghi chú (tuỳ chọn)'), 'Tháng 12');
        await t.pumpAndSettle();
        final position = t.state<ScrollableState>(verticalList()).position;
        expect(position.pixels, greaterThan(40), reason: 'tiền đề: form đã cuộn xuống');
        final dropdown = find.byType(DropdownButtonFormField<String>);
        final box = t.getRect(dropdown);
        expect(box.top, greaterThanOrEqualTo(t.getRect(verticalList()).top),
            reason: 'tiền đề: thấy ô Người nộp');
        final spot = Offset(box.right - 40, box.center.dy);
        await t.tapAt(spot);
        await t.pump();
        expect(t.testTextInput.isVisible, isFalse, reason: 'chạm ô chọn là cất bàn phím');
        await _slideKeyboard(t, device, device.keyboard, 0, frame: (i) {
          expect(t.getRect(dropdown).top, closeTo(box.top, 1),
              reason: 'khung hình $i lúc bàn phím cất: ô Người nộp trượt khỏi ngón tay');
        });
        await t.pumpAndSettle();
        await t.tap(find.text('Bình').last); // chọn lại đúng người: menu đóng
        await t.pumpAndSettle();
        expect(t.getRect(dropdown).top, closeTo(box.top, 1));
        await t.tapAt(spot);
        await t.pumpAndSettle();
        expect(find.text('Bình'), findsNWidgets(2), reason: 'chạm lại đúng chỗ: mở lại ô chọn');
        expect(t.widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>)).selected,
            {false}, reason: 'chạm lại chỗ cũ trúng nút "Tất cả (chia đều)"');
        await t.tap(find.text('Bình').last);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'VoiceOver, mạng chậm: gõ 50k rồi bấm "Cập nhật quỹ" bằng thao tác trợ năng: lúc lưu ô Số '
        'tiền thôi nhận chữ, bàn phím cất (kể cả khi được trả con trỏ về); nộp đúng số lúc bấm',
        (t) async {
      useDevice(t, Device.se);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'), store: store);
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(_field('Số tiền'), '50k');
      await t.pump();
      repo.hold = Completer<void>();
      // Nhấn đúp khi VoiceOver đang chọn nút: không có lần chạm nào ra ngoài ô.
      t.semantics.tap(find.semantics.byLabel('Cập nhật quỹ'));
      await t.pump();
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'tiền đề: đang lưu');
      expect(_hasFocus(t, 'Số tiền'), isFalse,
          reason: 'ô vẫn nhận chữ: sửa thành 500k lúc này thì ô ghi 500k mà quỹ ghi 50k');
      expect(t.testTextInput.isVisible, isFalse);
      _editable(t, 'Số tiền').focusNode.requestFocus();
      await t.pump();
      expect(_hasFocus(t, 'Số tiền'), isFalse);

      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsNothing);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['playerId'] == 'p1' && d['amount'] == 50000), hasLength(1));
      semantics.dispose();
    }, variant: ios);

    testWidgets(
        'lưu hỏng (mất mạng giữa chừng): thanh báo lỗi nằm trên nút "Cập nhật quỹ", bấm lại nút '
        'ngay để thử lại thì nộp được, đúng một lần', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      repo.failNext = _offline();
      await _open(t, team, const DepositScreen(initialPlayerId: 'p1'), store: store);
      await t.enterText(_field('Số tiền'), '150000');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Cập nhật quỹ');
      await t.tap(button);
      await t.pump();
      await t.pumpAndSettle();
      expect(find.text('Không lưu được: $_offlineText'), findsOneWidget);
      expect(_snackRect(t).bottom, lessThanOrEqualTo(t.getRect(button).top),
          reason: 'thanh báo lỗi đè lên nút Cập nhật quỹ');
      expect(button.hitTestable(), findsOneWidget);
      await t.tap(button);
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsNothing);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['playerId'] == 'p1' && d['amount'] == 150000), hasLength(1));
    }, variant: ios);

    testWidgets(
        'sóng yếu: xoá chi phí chưa vào máy (đang báo "Đừng tắt app"), quay ra mở Nộp quỹ: câu '
        'cảnh báo vẫn còn tới khi lệnh xoá vào máy, ở dải dưới cùng, dưới nút "Cập nhật quỹ" (nút '
        'bấm được); câu "đã xoá trên máy" về sau cũng không che nút', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _addExpense(t, team);
      await t.pumpWidget(team.app(_expenseThenSession()));
      await team.settle(t);
      await t.tap(find.text('Mở danh sách chi phí'));
      await t.pumpAndSettle();
      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
      await t.pumpAndSettle();
      final gate = _weakSignal(team);
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300));
      // Chạm vùng tối phía trên bảng: bảng đóng, việc xoá vẫn chạy, câu báo ở lại.
      await t.tapAt(const Offset(200, 30));
      await t.pumpAndSettle();
      expect(find.text(savingSlowly), findsOneWidget, reason: 'tiền đề: đang báo mạng yếu');
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();

      await t.tap(find.text('Mở nộp quỹ'));
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsOneWidget);
      expect(await _docs(t, team, 'expenses'), hasLength(1), reason: 'lệnh xoá chưa vào máy');
      expect(find.text(savingSlowly), findsOneWidget,
          reason: 'mở Nộp quỹ cất mất câu "Đừng tắt app" của lệnh xoá còn chưa vào máy');
      final button = find.widgetWithText(FilledButton, 'Cập nhật quỹ');
      expect(_stripRect(t).top, greaterThanOrEqualTo(t.getRect(button).bottom));
      expect(button.hitTestable(), findsOneWidget, reason: 'câu báo che nút Cập nhật quỹ');

      gate.complete();
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text(deletedOnDevice), findsOneWidget);
      expect(_snackRect(t).bottom, lessThanOrEqualTo(t.getRect(button).top));
      expect(button.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  // ============================================================= Quỹ chung
  group('Quỹ chung', () {
    Future<void> openDialog(WidgetTester t) async {
      // Dòng lịch sử cũng có chữ "Nộp quỹ chung": bấm đúng nút nổi.
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      expect(find.text('Nộp vào quỹ chung'), findsOneWidget);
    }

    testWidgets('chạm vùng tối: chỉ cất bàn phím, hộp và số đã gõ còn nguyên; chữ lớn không tràn',
        (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t);
      await _open(t, team, const CommonFundScreen());
      await openDialog(t);
      await setKeyboard(t, Device.se.keyboard);
      await t.enterText(_field('Số tiền'), '200k');
      await t.tap(_field('Ghi chú (nguồn tiền...)'));
      await t.enterText(_field('Ghi chú (nguồn tiền...)'), 'Tài trợ giải');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      await t.tapAt(const Offset(8, 30));
      await t.pumpAndSettle();
      expect(find.text('Nộp vào quỹ chung'), findsOneWidget, reason: 'hộp không bị đóng');
      expect(t.testTextInput.isVisible, isFalse);
      expect(_editable(t, 'Số tiền').controller.text, '200k');
    }, variant: ios);

    testWidgets('Return ở Số tiền sang Ghi chú, Xong ở Ghi chú là nộp luôn', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team, const CommonFundScreen());
      await openDialog(t);
      expect(_editable(t, 'Số tiền').textInputAction, TextInputAction.next);
      await t.enterText(_field('Số tiền'), '1tr');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_hasFocus(t, 'Ghi chú (nguồn tiền...)'), isTrue);
      await t.enterText(_field('Ghi chú (nguồn tiền...)'), 'Tài trợ');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await team.settle(t);
      expect(find.text('Nộp vào quỹ chung'), findsNothing);
      expect(find.text('Đã nộp quỹ chung'), findsOneWidget);
      final ledger = await _docs(t, team, 'ledger');
      expect(ledger.where((d) => d['type'] == 'commonIn' && d['amount'] == 1000000), hasLength(1));
    }, variant: ios);

    testWidgets('nộp: nút quay trong lúc gửi; lỗi thì báo ngay trong hộp, giữ số đã gõ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      await _open(t, team, const CommonFundScreen(), store: store);
      await openDialog(t);

      // Lỗi số tiền tự mất khi gõ lại đúng.
      await t.tap(find.widgetWithText(FilledButton, 'Nộp'));
      await t.pumpAndSettle();
      expect(find.text('Nhập số tiền hợp lệ'), findsOneWidget);
      await t.enterText(_field('Số tiền'), '500k');
      await t.pumpAndSettle();
      expect(find.text('Nhập số tiền hợp lệ'), findsNothing);

      repo.failNext = _offline();
      await t.tap(find.widgetWithText(FilledButton, 'Nộp'));
      await t.pump();
      await t.pump();
      expect(find.text('Không lưu được: $_offlineText'), findsOneWidget);
      expect(find.text('Nộp vào quỹ chung'), findsOneWidget);
      expect(_editable(t, 'Số tiền').controller.text, '500k');

      repo.hold = Completer<void>();
      await t.tap(find.widgetWithText(FilledButton, 'Nộp'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      expect(t.widget<TextButton>(find.widgetWithText(TextButton, 'Huỷ')).onPressed, isNull);
      repo.hold!.complete();
      await t.pumpAndSettle();
      await team.settle(t);
      expect(find.text('Nộp vào quỹ chung'), findsNothing);
      expect(find.text('Đã nộp quỹ chung'), findsOneWidget);
      await _flushAnnouncements(t);
    }, variant: ios);

    testWidgets('iPhone 15: cuộn hết lịch sử, nút Nộp quỹ chung không đè dòng cuối', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      for (var i = 0; i < 12; i++) {
        await _addCommonFund(t, team, 10000 + i, note: 'Khoản $i');
      }
      await _open(t, team, const CommonFundScreen());
      await t.drag(find.byType(ListView), const Offset(0, -4000));
      await t.pumpAndSettle();
      final fab = t.getRect(find.byType(FloatingActionButton));
      final lastRow = t.getRect(find.byType(LedgerTile).last);
      final lastDelete = t.getRect(find.byIcon(Icons.delete_outline).last);
      expect(lastRow.bottom, lessThanOrEqualTo(fab.top));
      expect(lastDelete.bottom, lessThanOrEqualTo(fab.top));
    }, variant: ios);

    testWidgets('xoá giao dịch: hỏi mã trước, xác nhận, lỗi thì báo', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await _addCommonFund(t, team, 77000, note: 'Nộp nhầm');
      final (store, repo) = await _scripted(t, team, admin: false);
      await _open(t, team, const CommonFundScreen(), store: store);
      final row = find.ancestor(of: find.textContaining('Nộp nhầm'), matching: find.byType(LedgerTile));
      final delete = find.descendant(of: row, matching: find.byIcon(Icons.delete_outline));

      await t.tap(delete);
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.text('Xoá giao dịch này?'), findsNothing, reason: 'hỏi mã trước khi hỏi xoá');
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pumpAndSettle();
      expect(find.text('Xoá giao dịch này?'), findsOneWidget);

      repo.failNext = _offline();
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pumpAndSettle();
      expect(find.text('Không xoá được: $_offlineText'), findsOneWidget);
      expect(row, findsOneWidget);

      await t.tap(delete);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pumpAndSettle();
      await team.settle(t);
      expect(find.text('Đã xoá giao dịch'), findsOneWidget);
      expect(find.textContaining('Nộp nhầm'), findsNothing);
    }, variant: ios);

    testWidgets('VoiceOver: nút thùng rác của dòng tự nhập đọc "Xoá giao dịch", vẫn là nút riêng',
        (t) async {
      useDevice(t, Device.iphone15);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      await _addCommonFund(t, team, 77000, note: 'Nộp nhầm');
      await _open(t, team, const CommonFundScreen());
      final row =
          find.ancestor(of: find.textContaining('Nộp nhầm'), matching: find.byType(LedgerTile));
      final delete = find.descendant(of: row, matching: find.byIcon(Icons.delete_outline));
      final node = t.getSemantics(delete);
      expect(node, isSemantics(isButton: true, hasTapAction: true, tooltip: 'Xoá giao dịch'));
      final title = find.descendant(of: row, matching: find.text('Nộp quỹ chung'));
      expect(node.id, isNot(t.getSemantics(title).id), reason: 'nút không bị gộp vào dòng');
      semantics.dispose();
    }, variant: ios);

    // Chữ trợ năng lớn: ô Ghi chú bị cuộn khuất dưới hàng nút Huỷ / Nộp.
    for (final (device, scale) in [..._nextCases, (Device.se, 2.35), (Device.iphone15, 2.76)]) {
      testWidgets('${device.name} chữ x$scale, bàn phím mở: Tiếp ở Số tiền sang Ghi chú, không sang nút Huỷ',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const CommonFundScreen());
        await openDialog(t);
        await _expectNextGoesTo(t, device, 'Số tiền', 'Ghi chú (nguồn tiền...)');
        expect(find.text('Nộp vào quỹ chung'), findsOneWidget, reason: 'hộp vẫn mở');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('chữ AX5 trên iPhone SE: lỗi lưu dài thì hộp tự cuộn cho thấy hết dòng lỗi', (t) async {
      useDevice(t, Device.se, textScale: 3.12);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      await _open(t, team, const CommonFundScreen(), store: store);
      await openDialog(t);
      await setKeyboard(t, Device.se.keyboard);
      await t.enterText(_field('Số tiền'), '200k');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pumpAndSettle();
      await t.enterText(_field('Ghi chú (nguồn tiền...)'), 'Tài trợ giải');
      await t.pumpAndSettle();

      repo.failNext = _offline();
      // Xong ở ô cuối là nộp; bàn phím cụp.
      await t.testTextInput.receiveAction(TextInputAction.done);
      await setKeyboard(t, 0);
      await t.pumpAndSettle();
      final error = find.text('Không lưu được: $_offlineText');
      expect(error, findsOneWidget);
      final view = t.getRect(
          find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first);
      final shown = t.getRect(error);
      expect(shown.top, greaterThanOrEqualTo(view.top));
      expect(shown.bottom, lessThanOrEqualTo(view.bottom), reason: 'cả dòng lỗi phải nằm trong hộp');
      expect(_editable(t, 'Số tiền').controller.text, '200k', reason: 'số đã gõ còn nguyên để thử lại');
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  // ======================================================= Thêm / sửa chi phí
  group('Thêm / sửa chi phí', () {
    const titleLabel = 'Tên chi phí * (VD: Mua bóng)';

    testWidgets('Tên chi phí: phím Return sang ô Số tiền', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      expect(_hasFocus(t, titleLabel), isTrue);
      expect(_editable(t, titleLabel).textInputAction, TextInputAction.next);
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_hasFocus(t, 'Số tiền'), isTrue);
      expect(t.testTextInput.isVisible, isTrue);
    }, variant: ios);

    testWidgets('đang gõ trên iPhone SE: nút Lưu nằm ngay trên bàn phím, bấm được', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
      expect(t.getRect(button).bottom, lessThanOrEqualTo(Device.se.size.height - Device.se.keyboard));
      await t.tap(button);
      await t.pumpAndSettle();
      expect(find.text('Nhập tên chi phí'), findsOneWidget);
      await _flushAnnouncements(t);
    }, variant: ios);

    testWidgets('danh sách người dài, thiếu Tên: bấm Lưu thì cuộn lên chỉ chỗ lỗi, không lưu', (t) async {
      useDevice(t, Device.se, textScale: 2.0);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      await t.enterText(_field('Số tiền'), '300k');
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text('Chọn người'), 200, scrollable: verticalList());
      await t.tap(find.text('Chọn người'));
      await t.pumpAndSettle();
      await t.tap(find.text('Chọn tất cả'));
      await t.pumpAndSettle();
      await t.drag(verticalList(), const Offset(0, -3000));
      await t.pumpAndSettle();
      expect(t.getRect(_field(titleLabel)).bottom, lessThan(0), reason: 'ô Tên đã cuộn khuất');

      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final error = t.getRect(find.text('Nhập tên chi phí'));
      final viewport = t.getRect(verticalList());
      expect(error.top, greaterThanOrEqualTo(viewport.top));
      expect(error.bottom, lessThanOrEqualTo(viewport.bottom));
      expect(await _docs(t, team, 'expenses'), isEmpty);
      await _flushAnnouncements(t);
    }, variant: ios);

    testWidgets('Chọn người mà chưa tick ai: Dự tính ghi "Chưa chọn ai", Lưu báo ngay dưới danh sách',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _addCommonFund(t, team, 500000);
      await _open(t, team, const ExpenseFormScreen());
      await t.enterText(_field(titleLabel), 'In áo');
      await t.enterText(_field('Số tiền'), '100k');
      await t.pumpAndSettle();
      expect(find.textContaining('Quỹ chung trả'), findsOneWidget, reason: 'Tất cả: quỹ chung trả');

      await t.tap(find.text('Chọn người'));
      await t.pumpAndSettle();
      expect(find.text('• Chưa chọn ai'), findsOneWidget);
      expect(find.textContaining('Quỹ chung trả'), findsNothing);
      expect(find.textContaining('Mỗi người trừ'), findsNothing);

      const error = 'Chọn ít nhất một người, hoặc chọn "Tất cả mọi người"';
      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pumpAndSettle();
      expect(find.text(error), findsOneWidget);
      expect(await _docs(t, team, 'expenses'), isEmpty);

      await t.tap(find.textContaining('Bình'));
      await t.pumpAndSettle();
      expect(find.text(error), findsNothing, reason: 'tick người rồi thì lỗi tự mất');
      expect(find.textContaining('Mỗi người trừ: ~100.000đ (1 người)'), findsOneWidget);
      await _flushAnnouncements(t);
    }, variant: ios);

    testWidgets('chữ x2 trên iPhone SE, Chọn người: không tràn, chip xếp theo vần', (t) async {
      useDevice(t, Device.se, textScale: 2.0);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      await t.scrollUntilVisible(find.text('Chọn người'), 200, scrollable: verticalList());
      await t.tap(find.text('Chọn người'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final chips = t.widgetList<FilterChip>(find.byType(FilterChip)).toList();
      final labels = [for (final c in chips) (c.label as Text).data!];
      final order = [for (final n in ['An', 'Ánh', 'Bình', 'Cường', 'Đức']) labels.indexWhere((l) => l.startsWith('$n '))];
      expect(order, [0, 1, 2, 3, 4]);
    }, variant: ios);

    testWidgets('sửa chi phí có người đã ngưng: chip của họ hiện "(ngưng)", bỏ chọn được rồi lưu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _addExpense(t, team, id: 'e7', title: 'In áo', amount: 300000, playerIds: ['p0', 'p7']);
      final expense = team.store.expenses.firstWhere((e) => e.id == 'e7');
      await _open(t, team, ExpenseFormScreen(expense: expense));
      expect(find.text('2/10'), findsOneWidget, reason: 'bộ đếm tính cả người đã ngưng');
      final chip = find.widgetWithText(FilterChip, 'Lê Văn Tám (ngưng) (${vnd(team.store.balanceOf('p7'))})');
      expect(chip, findsOneWidget);
      expect(t.widget<FilterChip>(chip).selected, isTrue);

      await t.tap(chip);
      await t.pumpAndSettle();
      expect(chip, findsOneWidget, reason: 'bỏ chọn rồi vẫn thấy, lỡ tay còn chọn lại được');
      expect(t.widget<FilterChip>(chip).selected, isFalse);

      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pump();
      await team.settle(t); // tính tiền chạy ngoài đồng hồ giả của test
      await t.pumpAndSettle();
      expect(find.byType(ExpenseFormScreen), findsNothing);
      final saved = (await _docs(t, team, 'expenses')).single;
      expect(saved['playerIds'], ['p0']);
      expect(saved['perPlayer'], {'p0': 300000});
    }, variant: ios);

    testWidgets('lưu lỗi thì báo, form còn nguyên; lưu lại vẫn đúng MỘT chi phí (cùng mã)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _scripted(t, team);
      await _open(t, team, const ExpenseFormScreen(), store: store);
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.enterText(_field('Số tiền'), '200k');
      await t.pumpAndSettle();

      final gate = repo.hold = Completer<void>();
      repo.failNext = _offline();
      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'đang tính tiền: nút quay');
      // Thả lệnh đang giữ: nó báo lỗi mất mạng.
      repo.hold = null;
      gate.complete();
      await t.pump();
      await t.pump();
      expect(find.text('Không lưu được: $_offlineText'), findsOneWidget);
      expect(find.byType(ExpenseFormScreen), findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);

      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pumpAndSettle();
      await team.settle(t);
      expect(find.byType(ExpenseFormScreen), findsNothing);
      expect(find.text('Đã lưu chi phí'), findsOneWidget);
      expect(repo.expenseIds, hasLength(2));
      expect(repo.expenseIds.first, isNotEmpty, reason: 'mã có sẵn từ lúc mở form');
      expect(repo.expenseIds.toSet(), hasLength(1), reason: 'hai lần lưu cùng một mã');
      final docs = await _docs(t, team, 'expenses');
      expect(docs.single['id'], repo.expenseIds.first);
    }, variant: ios);

    // Khối chọn người cao hơn màn: nhóm đông chữ thường, hay 9 người chữ x2.
    for (final (device, scale, extraPlayers) in [
      (Device.se, 1.0, 20),
      (Device.se, 2.0, 0),
      (Device.iphone15, 2.0, 0),
    ]) {
      testWidgets(
          '${device.name} chữ x$scale, ${9 + extraPlayers} người, Chọn người mà chưa tick ai: bấm Lưu '
          'thì thấy dòng báo lỗi; tick người thì lỗi mất, chip không xô', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        if (extraPlayers > 0) await _addPlayers(t, team, extraPlayers);
        await _open(t, team, const ExpenseFormScreen());
        await t.enterText(_field(titleLabel), 'In áo');
        await t.enterText(_field('Số tiền'), '100k');
        await t.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await t.scrollUntilVisible(find.text('Chọn người'), 200, scrollable: verticalList());
        await t.tap(find.text('Chọn người'));
        await t.pumpAndSettle();
        // Người dùng kéo xuống cuối form rồi bấm Lưu.
        await t.drag(verticalList(), const Offset(0, -5000));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
        await t.pumpAndSettle();
        const message = 'Chọn ít nhất một người, hoặc chọn "Tất cả mọi người"';
        final viewport = t.getRect(verticalList());
        final error = t.getRect(find.text(message));
        expect(error.top, greaterThanOrEqualTo(viewport.top));
        expect(error.bottom, lessThanOrEqualTo(viewport.bottom), reason: 'dòng lỗi phải thấy được ngay');
        expect(await _docs(t, team, 'expenses'), isEmpty);

        // Chip ngay trên dòng lỗi cũng đang thấy: tick nó thì lỗi mất mà chip
        // vẫn đứng yên dưới ngón tay.
        final chip = find.byType(FilterChip).last;
        final before = t.getRect(chip);
        expect(before.top, greaterThanOrEqualTo(viewport.top));
        await t.tap(chip);
        await t.pumpAndSettle();
        expect(t.widget<FilterChip>(chip).selected, isTrue);
        expect(find.text(message), findsNothing);
        expect(t.getRect(chip), before);
        expect(t.takeException(), isNull);
        await _flushAnnouncements(t);
      }, variant: ios);
    }

    testWidgets('mất mạng: Lưu & trừ quỹ không quay mãi; quá 8 giây thì đóng form, báo đã lưu trên máy; '
        'có mạng lại vẫn đúng MỘT chi phí, trừ tiền đúng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.enterText(_field('Số tiền'), '90k');
      await t.pumpAndSettle();

      team.goOffline();
      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pump();
      await team.settle(t); // tính tiền rồi ghi vào bộ nhớ máy; máy chủ chưa xác nhận
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'còn chờ máy chủ: nút quay');

      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.byType(ExpenseFormScreen), findsNothing, reason: 'không khoá form mãi');
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);

      Future<void> expectOneExpenseCharged() async {
        final expenses = await _docs(t, team, 'expenses');
        expect(expenses, hasLength(1));
        final e = expenses.single;
        final perPlayer = (e['perPlayer'] as Map).values.fold<int>(0, (a, v) => a + (v as int));
        expect(perPlayer + (e['commonUsed'] as int), 90000);
        final rows = (await _docs(t, team, 'ledger')).where((d) => d['refId'] == e['id']);
        expect(rows.fold<int>(0, (a, d) => a + (d['amount'] as int)), -90000,
            reason: 'trừ đúng 90.000đ một lần');
      }

      // Đã nằm trong bộ nhớ máy: chi phí cùng các dòng trừ tiền.
      await team.settle(t);
      await expectOneExpenseCharged();
      team.goOnline();
      await t.pump();
      await team.settle(t);
      await expectOneExpenseCharged();
      expect(t.takeException(), isNull);
    }, variant: ios);

    for (final device in [Device.se, Device.iphone15]) {
      testWidgets(
          '${device.name}, sóng yếu: quá 8 giây mà chi phí chưa vào bộ nhớ máy thì chưa báo "đã '
          'lưu trên máy", form còn mở và khoá, nút quay, dặn mạng yếu ở dải dưới cùng, dưới nút; '
          'vào máy rồi mới đóng form, báo đã lưu trên máy, danh sách có chi phí', (t) async {
        useDevice(t, device);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const ExpensesScreen()));
        await team.settle(t);
        await t.tap(find.text('Thêm chi phí'));
        await t.pumpAndSettle();
        await t.enterText(_field(titleLabel), 'Mua bóng');
        await t.enterText(_field('Số tiền'), '90k');
        await t.pumpAndSettle();

        final gate = _weakSignal(team);
        final save = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
        await t.tap(save);
        await t.pump();
        await team.settle(t); // đã tính tiền, lệnh ghi còn chờ gửi
        await t.pump(const Duration(seconds: 9));
        await t.pump(const Duration(milliseconds: 300));
        expect(find.text(savedOnDevice), findsNothing, reason: 'chi phí chưa vào bộ nhớ máy');
        expect(find.byType(ExpenseFormScreen), findsOneWidget, reason: 'chưa được đóng form');
        expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'nút vẫn quay');
        expect(t.widget<FilledButton>(save).onPressed, isNull, reason: 'không lưu được lần hai');
        expect(find.text(savingSlowly), findsOneWidget);
        expect(_stripRect(t).top, greaterThanOrEqualTo(t.getRect(save).bottom),
            reason: 'lời dặn nằm dưới nút Lưu, không che vòng quay');
        expect(await _docs(t, team, 'expenses'), isEmpty);
        // Form vẫn khoá: chạm "Chọn người" không đổi gì.
        await t.tap(find.text('Chọn người'), warnIfMissed: false);
        await t.pump();
        expect(find.byType(FilterChip), findsNothing);

        gate.complete();
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.byType(ExpenseFormScreen), findsNothing);
        expect(find.text(savedOnDevice), findsOneWidget);
        expect(find.text(savingSlowly), findsNothing);
        expect(find.text('Mua bóng'), findsOneWidget, reason: 'danh sách có chi phí vừa lưu');
        expect((await _docs(t, team, 'expenses')).single['title'], 'Mua bóng');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final (device, scale) in [(Device.se, 1.0), (Device.iphone15, 1.35), (Device.se, 2.0)]) {
      testWidgets(
          '${device.name} chữ x$scale, Chọn người, đã vuốt xuống tới Ghi chú rồi vuốt lên vừa thấy '
          'nút chia: bấm "Tất cả mọi người" thì khối chip mất mà nút vừa bấm không trượt dưới '
          'ngón tay; bấm lại "Chọn người" ngay chỗ cũ vẫn trúng', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const ExpenseFormScreen());
        await t.enterText(_field(titleLabel), 'Mua bóng');
        await t.enterText(_field('Số tiền'), '200k');
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await t.scrollUntilVisible(find.text('Chọn người'), 200, scrollable: verticalList());
        await t.tap(find.text('Chọn người'));
        await t.pumpAndSettle();
        await t.tap(find.text('Chọn tất cả'));
        await t.pumpAndSettle();
        await _swipeToEnd(t);
        final seg = find.byType(SegmentedButton<bool>);
        await _swipeBackTo(t, seg);
        final position = t.state<ScrollableState>(verticalList()).position;
        expect(position.pixels, greaterThan(0), reason: 'form đang cuộn giữa chừng');
        final before = t.getRect(seg);

        await t.tap(find.text('Tất cả mọi người'));
        await t.pump();
        for (var i = 0; i < 12; i++) {
          expect(t.getRect(seg).top, closeTo(before.top, 0.5),
              reason: 'khung hình $i sau khi bấm: nút vừa bấm trượt khỏi ngón tay');
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.pumpAndSettle();
        expect(t.getRect(seg).top, closeTo(before.top, 0.5));
        expect(find.byType(FilterChip), findsNothing, reason: 'khối chip đã mất');
        expect(find.textContaining('Chia cho 9 người'), findsOneWidget);

        // Bấm nhanh lại ngay chỗ cũ: trúng "Chọn người", chip hiện lại, nút vẫn yên.
        await t.tapAt(t.getCenter(find.text('Chọn người')));
        await t.pumpAndSettle();
        expect(t.getRect(seg).top, closeTo(before.top, 0.5));
        expect(find.byType(FilterChip), findsWidgets);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets(
          'iPhone SE chữ x$scale, bấm "Tất cả mọi người" lúc đã cuộn sâu: chỗ trống giữ chỗ ở cuối '
          'form mất khi vuốt lên lại, cuối form là ô Ghi chú (không thừa khoảng trắng)', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const ExpenseFormScreen());
        await t.enterText(_field(titleLabel), 'Mua bóng');
        await t.enterText(_field('Số tiền'), '200k');
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await t.scrollUntilVisible(find.text('Chọn người'), 200, scrollable: verticalList());
        await t.tap(find.text('Chọn người'));
        await t.pumpAndSettle();
        await t.tap(find.text('Chọn tất cả'));
        await t.pumpAndSettle();
        await _swipeToEnd(t);
        await _swipeBackTo(t, find.byType(SegmentedButton<bool>));
        await t.tap(find.text('Tất cả mọi người'));
        await t.pumpAndSettle();
        final keep = find.byType(KeepScrollExtent);
        final content = find.descendant(of: keep, matching: find.byType(KeyedSubtree)).first;
        expect(t.getSize(keep).height, greaterThan(t.getSize(content).height + 1),
            reason: 'lúc vừa bấm: giữ chỗ trống ở cuối để form không bị kéo về');

        // Vuốt lên lại rồi xuống hết: hết chỗ trống, cuối form ngay dưới ô Ghi chú.
        await t.drag(verticalList(), const Offset(0, 600));
        await t.pumpAndSettle();
        await _swipeToEnd(t);
        expect(t.getSize(keep).height, closeTo(t.getSize(content).height, 0.5));
        final position = t.state<ScrollableState>(verticalList()).position;
        if (position.maxScrollExtent > 0) {
          final gap = t.getRect(verticalList()).bottom - t.getRect(_field('Ghi chú')).bottom;
          expect(gap, lessThanOrEqualTo(8 + 0.5), reason: 'còn ${gap}pt trắng dưới ô Ghi chú');
        }
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('Xong ở Số tiền / Ghi chú chỉ cất bàn phím (còn chọn ngày, cách chia), không lưu', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      await t.enterText(_field('Số tiền'), '100k');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isFalse);
      expect(_hasFocus(t, 'Số tiền') || _hasFocus(t, 'Ghi chú'), isFalse, reason: 'Xong không nhảy ô');

      await t.ensureVisible(_field('Ghi chú'));
      await t.pumpAndSettle();
      await t.tap(_field('Ghi chú'));
      await t.enterText(_field('Ghi chú'), 'Bóng Franklin');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await team.settle(t);
      expect(t.testTextInput.isVisible, isFalse);
      expect(find.byType(ExpenseFormScreen), findsOneWidget, reason: 'chỉ nút Lưu & trừ quỹ mới lưu');
      expect(await _docs(t, team, 'expenses'), isEmpty);
    }, variant: ios);

    for (final (device, scale) in _nextCases) {
      testWidgets('${device.name} chữ x$scale, bàn phím mở: Tiếp ở Tên chi phí sang Số tiền', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team, const ExpenseFormScreen());
        await _expectNextGoesTo(t, device, titleLabel, 'Số tiền');
      }, variant: ios);
    }

    testWidgets('chữ AX5 trên iPhone SE, đã bấm Lưu khi còn trống: Tiếp ở Tên chi phí sang Số tiền, '
        'không sang nút Lưu', (t) async {
      useDevice(t, Device.se, textScale: 3.12);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      // Dòng báo lỗi dưới Tên và Số tiền đẩy ô Số tiền xuống ngang nút Lưu.
      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pumpAndSettle();
      expect(find.text('Nhập tên chi phí'), findsOneWidget);
      // Ô Tên đã được cuộn ra cho thấy: chạm ngay chỗ đó.
      await _expectNextGoesTo(t, Device.se, titleLabel, 'Số tiền', scroll: false);
      await _flushAnnouncements(t);
    }, variant: ios);

    for (final (device, scale) in [(Device.se, 1.0), (Device.iphone15, 1.35)]) {
      testWidgets('${device.name} chữ x$scale: tick / bỏ tick người thì không chip nào xô dịch', (t) async {
        useDevice(t, device, textScale: scale);
        // Màn cao để mọi chip cùng nằm trong tầm nhìn (bề ngang vẫn của máy thật).
        t.view.physicalSize = Size(device.size.width, 2000) * t.view.devicePixelRatio;
        final team = await FakeTeam.create(t);
        await _open(t, team, const ExpenseFormScreen());
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await t.tap(find.text('Chọn người'));
        await t.pumpAndSettle();
        final chips = find.byType(FilterChip);
        final n = chips.evaluate().length;
        List<Rect> rects() => [for (var i = 0; i < n; i++) t.getRect(chips.at(i))];
        final start = rects();
        for (var i = 0; i < n; i++) {
          await t.tap(chips.at(i));
          await t.pumpAndSettle();
          expect(rects(), start, reason: 'tick chip #$i làm hàng chip xếp lại');
        }
        await t.tap(chips.at(1));
        await t.pumpAndSettle();
        expect(rects(), start, reason: 'bỏ tick cũng không xô');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('iPhone 15 chữ x2.0, 12 người: bộ đếm thêm chữ số (9 → 10), Chọn tất cả / Bỏ chọn '
        'không đẩy chip nào xô dịch', (t) async {
      useDevice(t, Device.iphone15, textScale: 2.0);
      t.view.physicalSize = Size(Device.iphone15.size.width, 3000) * t.view.devicePixelRatio;
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        for (var i = 10; i < 13; i++) {
          await teamDoc.collection('players').doc('p$i').set({
            'name': 'Người $i',
            'active': true,
            'createdAt': Timestamp.now(),
          });
        }
      });
      await _open(t, team, const ExpenseFormScreen());
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.tap(find.text('Chọn người'));
      await t.pumpAndSettle();
      final chips = find.byType(FilterChip);
      final n = chips.evaluate().length;
      expect(n, 12);
      List<Rect> rects() => [for (var i = 0; i < n; i++) t.getRect(chips.at(i))];
      final start = rects();
      for (var i = 0; i < n; i++) {
        await t.tap(chips.at(i));
        await t.pumpAndSettle();
        expect(rects(), start, reason: 'tick người thứ ${i + 1}');
      }
      for (final button in ['Bỏ chọn', 'Chọn tất cả']) {
        await t.tap(find.text(button));
        await t.pumpAndSettle();
        expect(rects(), start, reason: button);
      }
      expect(t.takeException(), isNull);
    }, variant: ios);

    // Đang gõ Ghi chú (ô cuối, form cuộn tới cuối) mà chạm chip người phía trên:
    // bàn phím cất, khung nhìn cao thêm đúng bằng bàn phím mà phía dưới hết nội
    // dung. Trước đây cả form trượt xuống 260-335pt ngay dưới ngón tay, chạm tiếp
    // là tick nhầm người khác (đổi người chịu tiền).
    for (final device in [Device.se, Device.iphone15]) {
      testWidgets(
          '${device.name}, Chọn người, đang gõ Ghi chú: chạm chip một người phía trên thì bàn '
          'phím cất dần mà chip không trượt dưới ngón tay; chạm tiếp chip bên cạnh ngay chỗ đã '
          'thấy vẫn trúng đúng người, chạm lại chip đầu là bỏ chọn đúng người đó', (t) async {
        useDevice(t, device);
        final team = await FakeTeam.create(t);
        await _open(t, team, const ExpenseFormScreen());
        await t.enterText(_field(titleLabel), 'Mua bóng');
        await t.enterText(_field('Số tiền'), '300k');
        await t.pump();
        await t.tap(find.text('Chọn người'));
        await t.pumpAndSettle();
        await _typeIn(t, device, _field('Ghi chú'), 'Mua 3 hộp');
        final position = t.state<ScrollableState>(verticalList()).position;
        expect(position.pixels, closeTo(position.maxScrollExtent, 0.5),
            reason: 'tiền đề: đang gõ ô cuối, form cuộn tới cuối');

        String label(Element e) => ((e.widget as FilterChip).label as Text).data!;
        Finder chip(String l) => find.widgetWithText(FilterChip, l);
        Map<String, bool> ticks() => {
              for (final e in find.byType(FilterChip).evaluate())
                label(e): (e.widget as FilterChip).selected,
            };
        List<String> changedSince(Map<String, bool> before) {
          final now = ticks();
          return [for (final k in before.keys) if (before[k] != now[k]) k];
        }

        // Hai chip thấy trọn, sát ô Ghi chú nhất (gần ngón tay nhất).
        final view = t.getRect(verticalList());
        final shown = [
          for (final e in find.byType(FilterChip).evaluate())
            if (t.getRect(chip(label(e))).top >= view.top &&
                t.getRect(chip(label(e))).bottom <= view.bottom)
              label(e),
        ];
        expect(shown.length, greaterThanOrEqualTo(2), reason: 'tiền đề: thấy hai chip');
        final (a, b) = (shown[shown.length - 2], shown.last);
        final aRect = t.getRect(chip(a));
        final bSpot = t.getCenter(chip(b));
        final before = ticks();

        await t.tapAt(aRect.center);
        await t.pump();
        expect(t.testTextInput.isVisible, isFalse, reason: 'chạm ra ngoài ô: cất bàn phím');
        await _slideKeyboard(t, device, device.keyboard, 0, frame: (i) {
          expect(t.getRect(chip(a)).top, closeTo(aRect.top, 1),
              reason: 'khung hình $i lúc bàn phím cất: chip vừa chạm trượt khỏi ngón tay');
        });
        // Khoảng 150 ms sau: chạm chip bên cạnh, đúng chỗ đã thấy nó lúc trước.
        for (var i = 0; i < 9; i++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.tapAt(bSpot);
        await t.pumpAndSettle();
        expect(changedSince(before), unorderedEquals([a, b]),
            reason: 'lần chạm thứ hai phải trúng "$b"');
        expect(t.getRect(chip(a)).top, closeTo(aRect.top, 1));

        // Lỡ tay: chạm lại đúng chỗ chip đầu là bỏ chọn đúng người đó.
        await t.tapAt(aRect.center);
        await t.pumpAndSettle();
        expect(changedSince(before), [b]);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'iPhone SE: bàn phím cất lúc đang gõ Ghi chú thì giữ chỗ trống ở cuối (form đứng yên); '
        'vuốt lên lại thì chỗ trống mất, cuối form vẫn là ô Ghi chú; đang gõ ô Tên ở đầu form mà '
        'cất bàn phím thì không thêm chỗ trống nào', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      // Ô Tên (tự nhận con trỏ khi mở form) ở đầu form, không cuộn sát cuối.
      await _slideKeyboard(t, Device.se, 0, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await _slideKeyboard(t, Device.se, Device.se.keyboard, 0);
      await t.pumpAndSettle();
      expect(_growSpace(t), 0, reason: 'không cuộn sát cuối: không cần giữ chỗ');

      await t.enterText(_field('Số tiền'), '300k');
      await t.tap(find.text('Chọn người'));
      await t.pumpAndSettle();
      await _typeIn(t, Device.se, _field('Ghi chú'), 'Mua 3 hộp');
      final note = t.getRect(_field('Ghi chú'));
      FocusManager.instance.primaryFocus?.unfocus();
      await _slideKeyboard(t, Device.se, Device.se.keyboard, 0);
      await t.pumpAndSettle();
      expect(t.getRect(_field('Ghi chú')).top, closeTo(note.top, 1),
          reason: 'form không bị kéo xuống khi bàn phím cất');
      expect(_growSpace(t), greaterThan(0), reason: 'phần bàn phím vừa cất thành chỗ trống');

      // Vuốt lên tới phần có nội dung: bỏ chỗ trống (lúc đó không xê dịch gì).
      await t.drag(verticalList(), const Offset(0, 400));
      await t.pumpAndSettle();
      expect(_growSpace(t), 0);
      await _swipeToEnd(t);
      final gap = t.getRect(verticalList()).bottom - t.getRect(_field('Ghi chú')).bottom;
      expect(gap, lessThanOrEqualTo(8 + 0.5), reason: 'còn ${gap}pt trắng dưới ô Ghi chú');
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'VoiceOver, sóng yếu: đang gõ Ghi chú rồi bấm "Lưu & trừ quỹ" bằng thao tác trợ năng '
        '(không chạm ra ngoài ô): lúc lưu cất bàn phím, ô thôi nhận chữ (kể cả khi được trả con '
        'trỏ về), lưu đúng chữ lúc bấm', (t) async {
      useDevice(t, Device.se);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      await _open(t, team, const ExpenseFormScreen());
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.enterText(_field('Số tiền'), '100k');
      await t.pump();
      await _typeIn(t, Device.se, _field('Ghi chú'), 'Hộp');
      final gate = _weakSignal(team);
      // Nhấn đúp khi VoiceOver đang chọn nút: không có lần chạm nào ra ngoài ô.
      t.semantics.tap(find.semantics.byLabel('Lưu & trừ quỹ'));
      await t.pump();
      await team.settle(t);
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'tiền đề: đang lưu');
      expect(_hasFocus(t, 'Ghi chú'), isFalse,
          reason: 'ô vẫn nhận chữ trong lúc lưu: gõ thêm là mất mà form báo đã lưu');
      expect(t.testTextInput.isVisible, isFalse);
      // Như lúc hộp mã bảo mật vừa đóng: Flutter trả con trỏ về ô cũ.
      _editable(t, 'Ghi chú').focusNode.requestFocus();
      await t.pump();
      expect(_hasFocus(t, 'Ghi chú'), isFalse);
      expect(t.testTextInput.isVisible, isFalse);

      await t.pump(const Duration(seconds: 9));
      gate.complete();
      await t.pump();
      await team.settle(t, rounds: 6);
      await t.pumpAndSettle();
      expect(find.byType(ExpenseFormScreen), findsNothing);
      expect((await _docs(t, team, 'expenses')).single['note'], 'Hộp');
      semantics.dispose();
    }, variant: ios);

    for (final device in [Device.se, Device.iphone15]) {
      testWidgets(
          '${device.name}, lưu hỏng (mất mạng giữa chừng): thanh báo lỗi nằm trên nút "Lưu & trừ '
          'quỹ" kể cả khi bàn phím mở lại; bấm lại nút ngay để thử lại thì lưu lại, không trúng '
          'thanh báo', (t) async {
        useDevice(t, device);
        final team = await FakeTeam.create(t);
        final (store, repo) = await _scripted(t, team);
        await _open(t, team, const ExpenseFormScreen(), store: store);
        await t.enterText(_field(titleLabel), 'Mua bóng');
        await t.enterText(_field('Số tiền'), '100k');
        await t.pump();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        repo.failNext = _offline();
        final save = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
        await t.tap(save);
        await t.pump();
        await t.pumpAndSettle();
        expect(find.text('Không lưu được: $_offlineText'), findsOneWidget);
        expect(_snackRect(t).bottom, lessThanOrEqualTo(t.getRect(save).top),
            reason: 'thanh báo lỗi đè lên nút Lưu');
        expect(save.hitTestable(), findsOneWidget);

        // Chạm ô Số tiền để xem lại (bàn phím bật): thanh báo vẫn ở trên nút.
        await t.tap(_field('Số tiền'));
        await t.pump();
        await _slideKeyboard(t, device, 0, device.keyboard);
        await t.pumpAndSettle();
        expect(find.text('Không lưu được: $_offlineText'), findsOneWidget);
        expect(_snackRect(t).bottom, lessThanOrEqualTo(t.getRect(save).top));
        expect(save.hitTestable(), findsOneWidget);

        await t.tap(save);
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(repo.expenseIds, hasLength(2), reason: 'bấm lại nút phải lưu lại');
        expect(find.byType(ExpenseFormScreen), findsNothing);
        expect(await _docs(t, team, 'expenses'), hasLength(1));
      }, variant: ios);
    }

    // Câu "mạng yếu" để tới khi có kết quả, kể cả khi người dùng quay ra (cho
    // phép): ở dải dưới cùng màn hình, màn nào cũng xếp phía trên nó.
    for (final device in [Device.iphone15, Device.se]) {
      testWidgets(
          '${device.name}, sóng yếu: lưu chi phí quá 8 giây (dặn mạng yếu ở dải dưới cùng, dưới '
          'nút Lưu), quay ra mở buổi chơi tích tên: lời dặn ghi rõ chi phí nào, không che ô tích '
          'dòng cuối; vào máy rồi thì báo đã lưu trên máy', (t) async {
        useDevice(t, device);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(_expenseThenSession()));
        await team.settle(t);
        await t.tap(find.text('Mở chi phí'));
        await t.pumpAndSettle();
        await t.enterText(_field(titleLabel), 'Mua bóng');
        await t.enterText(_field('Số tiền'), '90k');
        await t.pump();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        final gate = _weakSignal(team);
        final save = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
        await t.tap(save);
        await t.pump();
        await team.settle(t);
        await t.pump(const Duration(seconds: 9));
        await t.pump(const Duration(milliseconds: 300));
        expect(find.text(savingSlowly), findsOneWidget);
        expect(_stripRect(t).top, greaterThanOrEqualTo(t.getRect(save).bottom));

        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        const named = 'Chi phí "Mua bóng": mạng yếu, đang lưu vào máy… Đừng tắt app.';
        expect(find.text(named), findsOneWidget, reason: 'đã rời form vẫn phải biết chưa lưu xong');
        expect(find.text(savingSlowly), findsNothing);
        await t.tap(find.text('Mở buổi'));
        await t.pumpAndSettle();
        expect(find.text(named), findsOneWidget);
        final list = find
            .descendant(
                of: find.byType(SessionDetailScreen),
                matching: find.byWidgetPredicate(
                    (w) => w is Scrollable && w.axisDirection == AxisDirection.down))
            .first;
        final position = t.state<ScrollableState>(list).position;
        position.jumpTo(position.maxScrollExtent);
        await t.pumpAndSettle();
        final boxes = find.byType(Checkbox).evaluate().toList()
          ..sort((x, y) => t
              .getTopLeft(find.byElementPredicate((e) => e == x))
              .dy
              .compareTo(t.getTopLeft(find.byElementPredicate((e) => e == y)).dy));
        final last = find.byElementPredicate((e) => e == boxes.last);
        expect(_stripRect(t).overlaps(t.getRect(last)), isFalse,
            reason: 'câu báo che ô tích dòng cuối');
        expect(last.hitTestable(), findsOneWidget);

        gate.complete();
        await t.pump();
        await team.settle(t, rounds: 6);
        await t.pumpAndSettle();
        expect(find.text(savedOnDevice), findsOneWidget);
        expect(find.text(named), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'sóng yếu: chi phí vào máy lúc form còn đang trượt ra (vừa bấm quay lại): báo đã lưu trên '
        'máy, câu mạng yếu không hiện lại sau đó', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(_expenseThenSession()));
      await team.settle(t);
      await t.tap(find.text('Mở chi phí'));
      await t.pumpAndSettle();
      await t.enterText(_field(titleLabel), 'Mua bóng');
      await t.enterText(_field('Số tiền'), '90k');
      await t.pump();
      final gate = _weakSignal(team);
      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text(savingSlowly), findsOneWidget);
      await t.tap(find.byType(BackButton));
      await t.pump();
      // Gần hết lúc form trượt ra thì chi phí vào máy: câu "mạng yếu" bắt đầu tắt,
      // form đóng hẳn trước khi nó tắt xong.
      await t.pump(const Duration(milliseconds: 350));
      expect(find.byType(ExpenseFormScreen), findsOneWidget, reason: 'tiền đề: form đang trượt ra');
      gate.complete();
      await t.pump();
      await team.settle(t, rounds: 6);
      await t.pumpAndSettle();
      expect(find.byType(ExpenseFormScreen), findsNothing);
      expect(find.text(savedOnDevice), findsOneWidget);
      // Câu kết quả tắt rồi cũng không có câu "mạng yếu" nào hiện lại.
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(find.textContaining('mạng yếu'), findsNothing);
      expect(find.text(savingSlowly), findsNothing);
    }, variant: ios);
  });

  // ================================================================ Chi phí
  group('Danh sách chi phí', () {
    for (final (device, scale) in [(Device.se, 1.0), (Device.se, 2.0), (Device.iphone15, 1.0)]) {
      testWidgets('${device.name} chữ x$scale: bảng thao tác của chi phí chia nhiều người bấm được hết',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _addExpense(t, team); // 900.000đ chia cho 9 người đang chơi
        await t.pumpWidget(team.app(const ExpensesScreen()));
        await team.settle(t);
        await t.tap(find.text('Mua bóng'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        for (final action in ['Sửa', 'Chia sẻ lên Zalo', 'Xoá (hoàn tiền lại cho mọi người)']) {
          final r = t.getRect(find.text(action));
          expect(r.bottom, lessThanOrEqualTo(device.size.height - device.bottom), reason: action);
        }
        // Báo cáo dài (một khối chữ) cuộn được tới hết dòng người cuối.
        final reportText = find.textContaining('🌸 Lan:');
        final report = find.ancestor(of: reportText, matching: find.byType(Scrollable)).first;
        await t.drag(report, const Offset(0, -3000));
        await t.pumpAndSettle();
        expect(t.getRect(reportText).bottom, lessThanOrEqualTo(t.getRect(report).bottom + 0.5));
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('người thường bấm Sửa: hỏi mã TRƯỚC khi mở form; Huỷ thì vẫn ở bảng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await _addExpense(t, team);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.byType(ExpenseFormScreen), findsNothing);

      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.text('Chia sẻ lên Zalo'), findsOneWidget, reason: 'bảng thao tác vẫn mở');
      expect(find.byType(ExpenseFormScreen), findsNothing);

      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pumpAndSettle();
      expect(find.text('Sửa chi phí'), findsOneWidget);
      expect(find.text('Chia sẻ lên Zalo'), findsNothing, reason: 'bảng đã đóng');
    }, variant: ios);

    testWidgets('xoá: hỏi mã, xác nhận, nút quay trong lúc xoá; lỗi thì báo, xong thì báo', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await _addExpense(t, team);
      final (store, repo) = await _scripted(t, team, admin: false);
      await t.pumpWidget(TeamScope(store: store, child: (team.app(const ExpensesScreen()) as TeamScope).child));
      await team.settle(t);

      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pumpAndSettle();
      expect(find.text('Xoá chi phí "Mua bóng"?'), findsOneWidget);

      repo.failNext = _offline();
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pumpAndSettle();
      expect(find.text('Không xoá được: $_offlineText'), findsOneWidget);
      expect(find.text('Mua bóng'), findsOneWidget, reason: 'chi phí còn nguyên');

      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
      await t.pumpAndSettle();
      repo.hold = Completer<void>();
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Đang xoá…'), findsOneWidget);
      expect(find.byType(ButtonSpinner), findsOneWidget);

      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Đã xoá chi phí "Mua bóng"'), findsOneWidget);
      expect(find.text('Chia sẻ lên Zalo'), findsNothing, reason: 'bảng đã đóng');
      expect(find.text('Mua bóng'), findsNothing);
      expect(await _docs(t, team, 'expenses'), isEmpty);
    }, variant: ios);

    testWidgets('quỹ chung trả hết: ghi "Tất cả · Quỹ chung trả hết", không phải "0 người"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _addCommonFund(t, team, 500000);
      await _addExpense(t, team, title: 'Mua lưới', amount: 200000);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      expect(find.textContaining('Tất cả · Quỹ chung trả hết'), findsOneWidget);
      expect(find.textContaining('0 người'), findsNothing);
    }, variant: ios);

    testWidgets('số tiền ở cuối dòng dùng cỡ chữ thường (14pt), đậm', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _addExpense(t, team);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      final amount = find.descendant(of: find.byType(ListTile), matching: find.text('900.000đ'));
      // Kiểu chữ thật = kiểu mặc định ListTile đặt cho phần cuối dòng + kiểu riêng.
      // Không ghi cỡ chữ thì máy vẽ cỡ mặc định 14 (mặc định Material 3 ghi rõ 11).
      final style = DefaultTextStyle.of(t.element(amount)).style.merge(t.widget<Text>(amount).style);
      expect(style.fontSize ?? 14, greaterThanOrEqualTo(14));
      expect(style.fontWeight, FontWeight.bold);
    }, variant: ios);

    testWidgets('trang trống không còn nói "Không chọn ai = chia cho tất cả"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      expect(find.textContaining('Chọn "Tất cả mọi người" để chia đều'), findsOneWidget);
      expect(find.textContaining('Không chọn ai'), findsNothing);
    }, variant: ios);

    testWidgets('mất mạng: xoá chi phí không kẹt ở "Đang xoá…"; quá 8 giây thì đóng bảng, báo đã xoá '
        'trên máy, tiền hoàn lại đúng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final before = team.store.balances;
      await _addExpense(t, team); // 900.000đ chia cho 9 người đang chơi
      final (store, repo) = await _scripted(t, team);
      await t.pumpWidget(TeamScope(store: store, child: (team.app(const ExpensesScreen()) as TeamScope).child));
      await team.settle(t);
      expect(store.balances, isNot(before), reason: 'chi phí đã trừ tiền');

      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
      await t.pumpAndSettle();
      repo.unacked = Completer<void>();
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pump();
      await team.settle(t); // Firestore xoá trên máy; máy chủ chưa xác nhận
      expect(find.text('Đang xoá…'), findsOneWidget);

      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.text('Đang xoá…'), findsNothing);
      expect(find.text('Chia sẻ lên Zalo'), findsNothing, reason: 'bảng đã đóng');
      expect(find.text('Đã xoá trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      expect(find.text('Mua bóng'), findsNothing, reason: 'dòng đã biến mất khỏi danh sách');
      expect(await _docs(t, team, 'expenses'), isEmpty);
      expect((await _docs(t, team, 'ledger')).where((d) => d['refId'] == 'e1'), isEmpty);
      expect(store.balances, before, reason: 'mọi người được hoàn đúng số đã trừ');

      // Có mạng lại: máy chủ xác nhận, không báo gì thêm.
      repo.unacked!.complete();
      await t.pump();
      await team.settle(t);
      expect(t.takeException(), isNull);
    }, variant: ios);

    // Cỡ chữ này số tiền xuống dòng dưới tên (xem test kế tiếp), vẫn không phóng quá cỡ.
    testWidgets('chữ AX3 trên iPhone SE: số tiền lớn không ép tên chi phí, không phóng quá cỡ',
        (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t);
      await _addExpense(t, team, title: 'Mua bóng và lưới', amount: 12500000);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      expect(t.takeException(), isNull);
      expect(find.text('12.500.000đ'), findsOneWidget);
      expect(_crushedTitles(t), isEmpty);
      final amount = find.text('12.500.000đ');
      expect(MediaQuery.textScalerOf(t.element(amount)).scale(10), lessThanOrEqualTo(10 * ListTrailing.maxScale));
    }, variant: ios);

    for (final (device, scale) in [
      (Device.se, 2.0),
      (Device.iphone15, 2.0),
      (Device.se, 2.76),
      (Device.se, 3.12),
    ]) {
      testWidgets(
          '${device.name} chữ x$scale: như Tổng quan, số tiền xuống dòng dưới tên; ngày ở dòng phụ '
          'và tên chi phí không bị bẻ giữa chừng, số tiền nằm trọn một dòng', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _addExpense(t, team, title: 'Mua bóng và lưới', amount: 12500000);
        await t.pumpWidget(team.app(const ExpensesScreen()));
        await team.settle(t);
        expect(t.takeException(), isNull);
        final row =
            find.ancestor(of: find.text('Mua bóng và lưới'), matching: find.byType(ListTile));
        final amount = find.descendant(of: row, matching: find.text('12.500.000đ'));
        expect(amount, findsOneWidget);
        expect(t.getRect(amount).top,
            greaterThanOrEqualTo(t.getRect(find.text('Mua bóng và lưới')).bottom - 0.5),
            reason: 'số tiền nằm dưới tên');
        expect(find.descendant(of: row, matching: find.textContaining(fmtDate(DateTime.now()))),
            findsOneWidget);
        expect(_brokenTexts(t, row), isEmpty);
        final money = t.renderObject<RenderParagraph>(amount);
        expect(money.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(money.size.width + 0.5), reason: 'số tiền gãy dòng');
        expect(MediaQuery.textScalerOf(t.element(amount)).scale(10),
            lessThanOrEqualTo(10 * ListTrailing.maxScale));
      }, variant: ios);
    }

    testWidgets('cỡ chữ thường (iPhone SE chữ x1.35): số tiền vẫn ở cuối dòng, ngang hàng tên',
        (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t);
      await _addExpense(t, team, title: 'Mua bóng', amount: 900000);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      final title = t.getRect(find.text('Mua bóng'));
      final amount = t.getRect(find.text('900.000đ'));
      expect(amount.left, greaterThan(title.right));
      expect(amount.top, lessThan(title.bottom));
    }, variant: ios);

    testWidgets(
        'sóng yếu: quá 8 giây mà lệnh xoá chưa vào bộ nhớ máy thì chưa báo "đã xoá trên máy", '
        'bảng còn mở ghi "Đang xoá…" kèm báo mạng yếu; vào máy rồi mới đóng bảng, báo đã xoá '
        'trên máy, tiền hoàn lại đúng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final before = team.store.balances;
      await _addExpense(t, team); // 900.000đ chia cho 9 người đang chơi
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
      await t.pumpAndSettle();

      final gate = _weakSignal(team);
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300));
      final sheet = find.byType(BottomSheet);
      expect(sheet, findsOneWidget, reason: 'chưa được đóng bảng');
      expect(find.descendant(of: sheet, matching: find.text('Đang xoá…')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text(savingSlowly)), findsOneWidget);
      expect(find.text(deletedOnDevice), findsNothing, reason: 'lệnh xoá chưa vào bộ nhớ máy');
      expect(await _docs(t, team, 'expenses'), hasLength(1));

      gate.complete();
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text(deletedOnDevice), findsOneWidget);
      expect(find.text(savingSlowly), findsNothing);
      expect(find.text('Mua bóng'), findsNothing, reason: 'dòng đã biến mất khỏi danh sách');
      expect(await _docs(t, team, 'expenses'), isEmpty);
      expect(team.store.balances, before, reason: 'mọi người được hoàn đúng số đã trừ');
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'sóng yếu, kéo bảng xuống trong lúc chờ xoá: danh sách vẫn báo mạng yếu, đừng tắt app; '
        'xoá vào máy rồi thì báo đã xoá trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _addExpense(t, team);
      await t.pumpWidget(team.app(const ExpensesScreen()));
      await team.settle(t);
      await t.tap(find.text('Mua bóng'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
      await t.pumpAndSettle();
      final gate = _weakSignal(team);
      await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300)); // vòng quay còn chạy: không chờ "yên"
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.text(savingSlowly)),
          findsOneWidget);

      // Chạm vùng tối phía trên bảng: bảng đóng, việc xoá vẫn chạy tiếp.
      await t.tapAt(const Offset(200, 30));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text(savingSlowly), findsOneWidget, reason: 'câu báo ở lại trên danh sách');
      expect(find.text(deletedOnDevice), findsNothing);

      gate.complete();
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text(deletedOnDevice), findsOneWidget);
      expect(find.text(savingSlowly), findsNothing);
      expect(find.text('Mua bóng'), findsNothing);
      expect(t.takeException(), isNull);
    }, variant: ios);
  });
}
