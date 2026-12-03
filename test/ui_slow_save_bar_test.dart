// Lời dặn "Mạng yếu, đang lưu vào máy… Đừng tắt app." trên iPhone: nằm ở dải
// dưới cùng màn hình (SlowSaveBar), là một phần của bố cục. Không che ô đang
// gõ, không đẩy nút nổi đè lên dòng cuối danh sách, không chặn câu báo kết quả
// lưu; còn đó tới đúng lúc lệnh ghi vào máy, kể cả khi có câu báo khác.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/expenses/expense_form_screen.dart';
import 'package:pickleball_fund/screens/expenses/expenses_screen.dart';
import 'package:pickleball_fund/screens/fund/deposit_screen.dart';
import 'package:pickleball_fund/screens/home_screen.dart';
import 'package:pickleball_fund/screens/players/player_detail_screen.dart';
import 'package:pickleball_fund/screens/players/players_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_detail_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

// ------------------------------------------------------------------ bộ dựng

const _titleLabel = 'Tên chi phí * (VD: Mua bóng)';
const _feeLabel = 'Tiền sân (có thể nhập sau)';
const _depositNote = 'Ghi chú (tuỳ chọn)';

Finder _field(String label) => find.widgetWithText(TextField, label);

Finder _editableOf(String label) =>
    find.descendant(of: _field(label), matching: find.byType(EditableText));

Finder _tab(String label) =>
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

/// Sóng yếu: hàng đợi lưu chưa ghi được gì vào bộ nhớ máy tới khi cổng mở
/// (hay hỏng lúc đó với [failWith]); máy chủ không bao giờ xác nhận, trừ khi
/// [acked]: nhận ngay lúc lệnh vào máy (lần xoá người chơi xong hẳn, test sau
/// lại xoá được người đó).
Completer<void> _weakSignal(FakeTeam team, {Object? failWith, bool acked = false}) {
  final gate = Completer<void>();
  team.repo.sendBatch = (batch) {
    final applied = gate.future.then<void>((_) {
      if (failWith != null) throw failWith;
      return batch.commit();
    });
    return (
      applied: applied,
      acked: acked ? applied : applied.then((_) => Completer<void>().future),
    );
  };
  return gate;
}

/// Bàn phím iPhone trượt từ [from] tới [to] pt qua 15 khung hình.
Future<void> _keyboard(WidgetTester t, Device d, double from, double to) async {
  final dpr = t.view.devicePixelRatio;
  for (var i = 1; i <= 15; i++) {
    final k = 1 - (1 - i / 15) * (1 - i / 15);
    final h = from + (to - from) * k;
    t.view.viewInsets = FakeViewPadding(bottom: h * dpr);
    t.view.padding =
        FakeViewPadding(top: t.view.padding.top, bottom: h > 0 ? 0 : d.bottom * dpr);
    await t.pump(const Duration(milliseconds: 16));
  }
}

/// Bàn phím iPhone trượt từ [from] tới [to] pt qua 15 khung hình (nhanh dần rồi
/// chậm dần), báo đúng như iOS: mỗi khung hình padding dưới đáy = max(0, thanh
/// Home − bàn phím) (dart:ui tính padding như vậy), viewPadding giữ nguyên. Sau
/// mỗi khung hình gọi [frame] để đo.
Future<void> _slideLikeIos(
    WidgetTester t, Device d, double from, double to, void Function() frame) async {
  final dpr = t.view.devicePixelRatio;
  for (var i = 1; i <= 15; i++) {
    final x = i / 15;
    final k = x < 0.5 ? 2 * x * x : 1 - (2 - 2 * x) * (2 - 2 * x) / 2;
    final h = from + (to - from) * k;
    final home = d.bottom - h;
    t.view.viewInsets = FakeViewPadding(bottom: h * dpr);
    t.view.padding = FakeViewPadding(top: t.view.padding.top, bottom: (home > 0 ? home : 0) * dpr);
    await t.pump(const Duration(milliseconds: 16));
    frame();
  }
}

/// Bước đi ngược chiều bàn phím lớn nhất (pt) của cạnh dưới [ys] (đo từng khung
/// hình, [start] là trước khung đầu): bàn phím lên mà tụt xuống, bàn phím xuống
/// mà nảy lên.
double _against(List<double> ys, double start, {required bool rising}) {
  var worst = 0.0;
  var prev = start;
  for (final y in ys) {
    final step = rising ? y - prev : prev - y;
    if (step > worst) worst = step;
    prev = y;
  }
  return worst;
}

/// Thời gian thật trên máy: mỗi khung hình 16 ms.
Future<void> _frames(WidgetTester t, int ms) async {
  for (var done = 0; done < ms; done += 16) {
    await t.pump(Duration(milliseconds: ms - done < 16 ? ms - done : 16));
  }
}

/// Chữ chỉ để giữ chỗ (nằm trong Visibility ẩn): không vẽ.
bool _hidden(Element e) {
  var hidden = false;
  e.visitAncestorElements((a) {
    final w = a.widget;
    if (w is Visibility && !w.visible) {
      hidden = true;
      return false;
    }
    return true;
  });
  return hidden;
}

/// Chữ đang thấy (bỏ bản ẩn giữ chỗ) có chứa [part].
Finder _shownContaining(String part) => find.byElementPredicate((e) =>
    e.widget is Text && ((e.widget as Text).data ?? '').contains(part) && !_hidden(e));

/// Chữ trong thanh báo (SnackBar) đang hiện.
List<String> _snacks(WidgetTester t) => [
      for (final e in find
          .descendant(of: find.byType(SnackBar), matching: find.byType(Text))
          .evaluate())
        (e.widget as Text).data ?? '',
    ];

Rect _rectOf(Element e) {
  final box = e.renderObject! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Những gì đang nằm chồng ở đáy màn hình: thanh báo (SnackBar) và dải dặn.
List<Rect> _noteRects(WidgetTester t) => [
      for (final e
          in find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).evaluate())
        _rectOf(e),
      for (final e in find.byType(SlowSaveStrip).evaluate()) _rectOf(e),
    ];

String _r(Rect r) => '${r.top.toStringAsFixed(1)}..${r.bottom.toStringAsFixed(1)}';

/// Dòng đang gõ (cả chiều cao dòng có con trỏ) của ô [label].
Rect _caretRect(WidgetTester t, String label) {
  final re = t.state<EditableTextState>(_editableOf(label)).renderEditable;
  final local = re.getLocalRectForCaret(re.selection!.extent);
  final tl = re.localToGlobal(Offset(0, local.top));
  final br = re.localToGlobal(Offset(re.size.width, local.top + re.preferredLineHeight));
  return Rect.fromPoints(tl, br);
}

/// Chạm ở [p] thì trúng [target] (hit test thật của Flutter, thứ nằm trên cùng).
bool _hits(WidgetTester t, Offset p, RenderObject target) {
  final result = HitTestResult();
  t.binding.hitTestInView(result, p, t.view.viewId);
  return result.path.any((e) => identical(e.target, target));
}

/// Ô [label] đang gõ: dòng đang gõ (và dòng gợi ý số tiền) không nằm dưới thanh
/// báo / dải dặn, chạm vào là trúng ô, nằm trên bàn phím.
void _checkTyping(WidgetTester t, Device d, String what, String label, List<String> problems,
    {bool hint = false}) {
  final state = t.state<EditableTextState>(_editableOf(label));
  if (!state.widget.focusNode.hasFocus) problems.add('$what: tiền đề: ô không còn con trỏ');
  final caret = _caretRect(t, label);
  for (final n in _noteRects(t)) {
    if (caret.overlaps(n)) problems.add('$what: dòng đang gõ ${_r(caret)} nằm dưới ${_r(n)}');
  }
  if (!_hits(t, caret.center, state.renderEditable)) {
    problems.add('$what: chạm vào dòng đang gõ không trúng ô (có gì đè lên)');
  }
  final keyboardTop = d.size.height - t.view.viewInsets.bottom / t.view.devicePixelRatio;
  if (caret.bottom > keyboardTop + 0.5) {
    problems.add('$what: dòng đang gõ ${_r(caret)} khuất sau bàn phím (từ $keyboardTop)');
  }
  if (hint) {
    final h = t.getRect(
        find.descendant(of: find.byType(AmountField), matching: find.text(AmountField.hint)));
    for (final n in _noteRects(t)) {
      if (h.overlaps(n)) problems.add('$what: dòng gợi ý ${_r(h)} nằm dưới ${_r(n)}');
    }
  }
}

/// Kéo form lên từng chút (như ngón tay) tới khi [target] nằm trọn trong vùng cuộn.
Future<void> _swipeUntilVisible(WidgetTester t, Finder target) async {
  for (var i = 0; i < 30; i++) {
    final view = t.getRect(verticalList());
    final r = t.getRect(target);
    if (r.top >= view.top && r.bottom <= view.bottom) return;
    await t.drag(verticalList(), Offset(0, r.top < view.top ? 120 : -120));
    await t.pumpAndSettle();
  }
  fail('không kéo được $target vào vùng nhìn thấy');
}

/// Màn gốc mở được các màn cần thử (như đi qua lại giữa các tab ở sân).
Widget _launcher() => Builder(
      builder: (context) {
        Widget open(String label, Widget Function() screen) => TextButton(
              onPressed: () =>
                  Navigator.push(context, MaterialPageRoute(builder: (_) => screen())),
              child: Text(label),
            );
        return Scaffold(
          body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              open('Mở chi phí', () => const ExpensesScreen()),
              open('Mở nộp quỹ', () => const DepositScreen()),
              open('Mở sửa buổi',
                  () => SessionFormScreen(session: TeamScope.of(context).sessionView('s1'))),
              open('Mở thêm chi phí', () => const ExpenseFormScreen()),
            ]),
          ),
        );
      },
    );

/// Như [FakeTeam.app] (cùng MaterialApp, cùng dải dặn) nhưng với [store] riêng.
Widget _appWith(FakeTeam team, TeamStore store, Widget home) =>
    TeamScope(store: store, child: (team.app(home) as TeamScope).child);

/// TeamStore thật trên dữ liệu mẫu của [team], lưu qua [repo].
Future<TeamStore> _storeFor(WidgetTester t, FakeTeam team, TeamRepository repo) async {
  late TeamStore store;
  await t.runAsync(() async {
    store = TeamStore(repo, auth: team.auth);
    for (var i = 0;
        i < 100 &&
            (store.players.isEmpty ||
                store.sessions.isEmpty ||
                store.drinkTypes.isEmpty ||
                store.settings.adminUid.isEmpty);
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return store;
}

/// Xoá chi phí "Mua bóng" lúc sóng yếu (chưa vào máy): quá 8 giây thì app dặn
/// đừng tắt app; đóng bảng, quay về màn gốc. Trả về cổng (mở = lệnh xoá vào máy).
Future<(FakeTeam, Completer<void>)> _warnFromExpenseDelete(
    WidgetTester t, Device d, double scale) async {
  useDevice(t, d, textScale: scale);
  final team = await FakeTeam.create(t);
  await t.runAsync(() => team.repo.saveAndSettleExpense(Expense(
      id: 'e1',
      title: 'Mua bóng',
      amount: 900000,
      date: DateTime.now(),
      createdAt: DateTime.now())));
  await team.settle(t);
  await t.pumpWidget(team.app(_launcher()));
  await team.settle(t);
  await t.tap(find.text('Mở chi phí'));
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
  // Chạm vùng tối phía trên bảng: bảng đóng, việc xoá vẫn chạy tiếp.
  await t.tapAt(const Offset(200, 30));
  await t.pumpAndSettle();
  await t.tap(find.byType(BackButton));
  await t.pumpAndSettle();
  expect(_shownContaining(savingSlowly), findsOneWidget, reason: 'tiền đề: đang dặn đừng tắt app');
  return (team, gate);
}

/// Cho lệnh xoá đang chờ vào máy rồi chạy hết các việc còn lại.
Future<void> _land(WidgetTester t, FakeTeam team, Completer<void> gate) async {
  if (!gate.isCompleted) gate.complete();
  await t.pump();
  await team.settle(t);
  await t.pumpAndSettle();
}

/// App tối giản có dải dặn, để thử riêng dải.
Widget _plainApp(Widget home) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      builder: SlowSaveBar.builder,
      home: home,
    );

void main() {
  setUpAll(loadAppFonts);

  // ============================================================ cơ chế của dải
  group('Dải dặn đừng tắt app', () {
    for (final (d, scale) in [
      (Device.se, 1.0),
      (Device.iphone15, 1.0),
      (Device.se, 1.35),
      (Device.iphone15, 2.0),
    ]) {
      testWidgets(
          '${d.name} x$scale, đang gõ (bàn phím mở): lời dặn hiện rồi mất thì ô đang gõ, nút Lưu, '
          'vùng cuộn không xê dịch; dải nằm sau bàn phím; màn vẫn biết bàn phím đang mở',
          (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(_launcher()));
        await team.settle(t);
        await t.tap(find.text('Mở thêm chi phí'));
        await t.pumpAndSettle();
        await _keyboard(t, d, 0, d.keyboard);
        await t.pumpAndSettle();
        await t.enterText(_field(_titleLabel), 'Mua bóng');
        await t.pumpAndSettle();
        final button = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
        final form = t.element(find.byType(ExpenseFormScreen));
        final caret = _caretRect(t, _titleLabel);
        final buttonRect = t.getRect(button);
        final view = t.getRect(verticalList());

        final note = SlowSaves.of(form).begin();
        await t.pump();
        expect(find.byType(SlowSaveStrip), findsOneWidget);
        final strip = t.getRect(find.byType(SlowSaveStrip));
        expect(strip.top, greaterThanOrEqualTo(d.size.height - d.keyboard),
            reason: 'bàn phím đang mở thì dải nằm sau bàn phím');
        expect(strip.bottom, moreOrLessEquals(d.size.height));
        expect(_caretRect(t, _titleLabel), caret, reason: 'ô đang gõ nhảy khi lời dặn hiện');
        expect(t.getRect(button), buttonRect, reason: 'nút Lưu rời khỏi bàn phím');
        expect(t.getRect(verticalList()), view);
        expect(MediaQuery.viewInsetsOf(form).bottom, greaterThan(0),
            reason: 'màn phải vẫn thấy bàn phím đang mở');
        // Gõ tiếp vẫn đúng ô, đúng chỗ.
        await t.enterText(_field(_titleLabel), 'Mua bóng mới');
        await t.pump();
        expect(_caretRect(t, _titleLabel).top, caret.top);

        note.end();
        await t.pump();
        expect(find.byType(SlowSaveStrip), findsNothing);
        expect(_caretRect(t, _titleLabel).top, caret.top);
        expect(t.getRect(button), buttonRect);
        expect(t.getRect(verticalList()), view);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final d in [Device.se, Device.iphone15]) {
      testWidgets(
          '${d.name}, bàn phím cất: dải nằm ngay trên thanh Home, thân form và hàng nút ghim nằm '
          'trên dải; thanh báo thường cũng nằm trên dải, không chồng lên nhau', (t) async {
        useDevice(t, d);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(_launcher()));
        await team.settle(t);
        await t.tap(find.text('Mở thêm chi phí'));
        await t.pumpAndSettle();
        final form = t.element(find.byType(ExpenseFormScreen));
        final note = SlowSaves.of(form).begin();
        await t.pumpAndSettle();

        final strip = t.getRect(find.byType(SlowSaveStrip));
        final text = t.getRect(find.descendant(
            of: find.byType(SlowSaveStrip), matching: find.text(savingSlowly)));
        expect(strip.bottom, moreOrLessEquals(d.size.height));
        expect(text.bottom, lessThanOrEqualTo(d.size.height - d.bottom),
            reason: 'chữ của dải nằm trên thanh Home');
        final button = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
        expect(t.getRect(find.byType(PinnedBar)).bottom, lessThanOrEqualTo(strip.top));
        expect(t.getRect(button).bottom, lessThanOrEqualTo(strip.top));
        expect(button.hitTestable(), findsOneWidget);
        expect(t.getRect(verticalList()).bottom, lessThanOrEqualTo(strip.top));

        showSnack(form, 'Nhập tên chi phí');
        await t.pumpAndSettle();
        final snack = _noteRects(t).first;
        expect(snack.bottom, lessThanOrEqualTo(t.getRect(button).top),
            reason: 'thanh báo đè lên nút Lưu');
        expect(snack.overlaps(strip), isFalse);

        note.end();
        await t.pumpAndSettle();
        expect(find.byType(SlowSaveStrip), findsNothing);
        expect(t.getRect(find.byType(PinnedBar)).bottom, moreOrLessEquals(d.size.height),
            reason: 'hết lời dặn thì hàng nút về sát đáy như cũ');
        expect(t.takeException(), isNull);
      }, variant: ios);

      testWidgets(
          '${d.name}, màn chính: nút nổi và thanh tab nằm trên dải, bấm được; bảng thao tác cũng '
          'nằm trên dải', (t) async {
        useDevice(t, d);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
        await team.settle(t);
        await t.tap(_tab('Người chơi'));
        await t.pumpAndSettle();
        final note = SlowSaves.of(t.element(find.byType(HomeScreen))).begin();
        await t.pumpAndSettle();
        final strip = t.getRect(find.byType(SlowSaveStrip));
        final fab = find.widgetWithText(FloatingActionButton, 'Thêm');
        expect(t.getRect(fab).bottom, lessThanOrEqualTo(strip.top));
        expect(t.getRect(find.byType(NavigationBar)).bottom, lessThanOrEqualTo(strip.top));
        expect(_tab('Chi phí').hitTestable(), findsOneWidget);
        await t.tap(fab);
        await t.pumpAndSettle();
        expect(find.text('Thêm người chơi'), findsOneWidget);
        await t.tap(find.text('Huỷ'));
        await t.pumpAndSettle();
        note.end();
        await t.pumpAndSettle();
        expect(find.byType(SlowSaveStrip), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'chữ đang gõ trong form còn nguyên khi dải hiện / mất nhiều lần (form không bị dựng lại '
        'từ đầu), con trỏ vẫn ở ô đó', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(_launcher()));
      await team.settle(t);
      await t.tap(find.text('Mở thêm chi phí'));
      await t.pumpAndSettle();
      await t.enterText(_field(_titleLabel), 'Mua bóng');
      await t.enterText(_field('Số tiền'), '90k');
      await t.pump();
      final state = t.state(find.byType(ExpenseFormScreen));
      final saves = SlowSaves.of(t.element(find.byType(ExpenseFormScreen)));
      for (final keyboard in [0.0, Device.iphone15.keyboard, 0.0]) {
        await setKeyboard(t, keyboard);
        for (var i = 0; i < 3; i++) {
          final note = saves.begin();
          await t.pump();
          expect(find.byType(SlowSaveStrip), findsOneWidget);
          note.end();
          await t.pump();
          expect(find.byType(SlowSaveStrip), findsNothing);
        }
      }
      expect(identical(t.state(find.byType(ExpenseFormScreen)), state), isTrue,
          reason: 'form bị dựng lại từ đầu');
      expect(find.text('Mua bóng'), findsOneWidget);
      expect(find.text('90k'), findsOneWidget);
      expect(t.state<EditableTextState>(_editableOf('Số tiền')).widget.focusNode.hasFocus, isTrue);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'không có lần lưu chậm nào: các màn nhận đúng MediaQuery gốc; có thì phần của các màn '
        'kết thúc ngay trên dải', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      final root = MediaQuery.of(t.element(find.byType(SlowSaveBar)));
      MediaQueryData nav() => MediaQuery.of(t.element(find.byType(Navigator)));
      MediaQueryData home() => MediaQuery.of(t.element(find.byType(HomeScreen)));
      expect(identical(nav(), root), isTrue);
      expect(home(), root);

      final note = SlowSaves.of(t.element(find.byType(HomeScreen))).begin();
      await t.pump();
      final strip = t.getRect(find.byType(SlowSaveStrip));
      expect(home().size, Size(393, strip.top));
      expect(home().padding.bottom, 0, reason: 'thanh Home nằm trong dải');
      expect(home().viewPadding.bottom, 0);
      expect(home().viewInsets.bottom, 0);
      expect(home().padding.top, root.padding.top);

      await setKeyboard(t, 336);
      final open = t.getRect(find.byType(SlowSaveStrip));
      expect(home().viewInsets.bottom, moreOrLessEquals(336 - open.height));
      expect(home().size.height - home().viewInsets.bottom, moreOrLessEquals(852 - 336),
          reason: 'phần nhìn thấy trên bàn phím phải y như khi không có dải');

      note.end();
      await setKeyboard(t, 0);
      expect(identical(nav(), MediaQuery.of(t.element(find.byType(SlowSaveBar)))), isTrue);
      expect(t.takeException(), isNull);
    }, variant: ios);

    test('MediaQuery cho phần của các màn: bớt đúng phần dải, không âm', () {
      const media = MediaQueryData(
        size: Size(393, 852),
        padding: EdgeInsets.only(top: 59, bottom: 34),
        viewPadding: EdgeInsets.only(top: 59, bottom: 34),
        viewInsets: EdgeInsets.zero,
      );
      expect(identical(SlowSaveBar.forChild(media, 852), media), isTrue);
      final down = SlowSaveBar.forChild(media, 782);
      expect(down.size, const Size(393, 782));
      expect(down.padding, const EdgeInsets.only(top: 59));
      expect(down.viewPadding, const EdgeInsets.only(top: 59));
      expect(down.viewInsets, EdgeInsets.zero);
      final typing = SlowSaveBar.forChild(
          media.copyWith(
              viewInsets: const EdgeInsets.only(bottom: 336),
              padding: const EdgeInsets.only(top: 59)),
          812);
      expect(typing.viewInsets.bottom, 296);
      expect(typing.size.height - typing.viewInsets.bottom, 852 - 336);
      expect(typing.viewPadding.bottom, 0);
      // Bàn phím mới nhô lên một chút (thấp hơn dải): chưa đè gì lên phần của các màn.
      final rising = SlowSaveBar.forChild(
          media.copyWith(viewInsets: const EdgeInsets.only(bottom: 20)), 812);
      expect(rising.viewInsets.bottom, 0);
    });

    testWidgets(
        'hiện câu của lần lưu chậm mới nhất, đổi chữ ngay tại chỗ, kết thúc nhiều lần không '
        'sao; chữ trợ năng rất lớn thì dải không phóng quá 1.3 lần, không quá 3 dòng; VoiceOver '
        'đọc ngay; không vuốt tắt được', (t) async {
      useDevice(t, Device.se, textScale: 3.0);
      await t.pumpWidget(_plainApp(const Scaffold(body: Text('Trang'))));
      final saves = SlowSaves.of(t.element(find.text('Trang')));
      final a = saves.begin();
      await t.pump();
      expect(find.text(savingSlowly), findsOneWidget);
      final b = saves.begin('Xoá Cường: mạng yếu, đang lưu vào máy… Đừng tắt app.');
      await t.pump();
      expect(find.text(savingSlowly), findsNothing);
      expect(find.textContaining('Xoá Cường'), findsOneWidget);
      final stripElement = t.element(find.byType(SlowSaveStrip));
      a.text = 'Chi phí "Mua bóng": mạng yếu';
      b.text = 'Chi phí "${'Mua rất nhiều bóng ' * 6}": mạng yếu, đang lưu vào máy… Đừng tắt app.';
      await t.pump();
      expect(identical(t.element(find.byType(SlowSaveStrip)), stripElement), isTrue,
          reason: 'đổi chữ thì dải không tắt rồi hiện lại');
      final text = find.descendant(
          of: find.descendant(of: find.byType(SlowSaveStrip), matching: find.byType(Text)),
          matching: find.byType(RichText));
      final rich = t.widget<RichText>(text);
      expect(rich.textScaler.scale(14), lessThanOrEqualTo(14 * 1.3 + 0.01),
          reason: 'chữ trợ năng x3.0 mà dải phóng to theo, chiếm nửa màn');
      final paragraph = t.renderObject<RenderParagraph>(text);
      final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: rich.text.toPlainText().length));
      expect({for (final b in boxes) b.top.round()}.length, lessThanOrEqualTo(3));
      expect(
          find.descendant(
              of: find.byType(SlowSaveStrip),
              matching: find.byWidgetPredicate(
                  (w) => w is Semantics && w.properties.liveRegion == true)),
          findsOneWidget);
      await t.drag(find.byType(SlowSaveStrip), const Offset(0, 200));
      await t.pumpAndSettle();
      expect(find.byType(SlowSaveStrip), findsOneWidget, reason: 'lời dặn không vuốt tắt được');

      b.end();
      b.end();
      await t.pump();
      expect(find.text('Chi phí "Mua bóng": mạng yếu'), findsOneWidget);
      b.text = 'đã kết thúc';
      await t.pump();
      expect(find.text('đã kết thúc'), findsNothing);
      a.end();
      await t.pump();
      expect(find.byType(SlowSaveStrip), findsNothing);
      expect(saves.text, isNull);
      expect(t.takeException(), isNull);
    });

    testWidgets(
        'xoá chi phí lúc sóng yếu, bảng còn mở: quá 8 giây thì bảng tự dặn, bảng không bị đẩy lên '
        '(chưa có dải); đóng bảng thì dặn ở dải dưới cùng tới khi lệnh xoá vào máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.runAsync(() => team.repo.saveAndSettleExpense(Expense(
          id: 'e1',
          title: 'Mua bóng',
          amount: 900000,
          date: DateTime.now(),
          createdAt: DateTime.now())));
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
      await t.pump(const Duration(seconds: 7));
      final sheet = find.byType(BottomSheet);
      final before = t.getRect(sheet);
      await t.pump(const Duration(seconds: 2));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.descendant(of: sheet, matching: find.text(savingSlowly)), findsOneWidget);
      expect(find.byType(SlowSaveStrip), findsNothing, reason: 'bảng đã tự dặn');
      expect(t.getRect(sheet).bottom, before.bottom, reason: 'bảng bị đẩy lên dưới ngón tay');

      await t.tapAt(const Offset(200, 30));
      await t.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.descendant(of: find.byType(SlowSaveStrip), matching: find.text(savingSlowly)),
          findsOneWidget, reason: 'đóng bảng rồi vẫn phải dặn đừng tắt app');
      await t.pump(const Duration(minutes: 5));
      expect(find.byType(SlowSaveStrip), findsOneWidget);

      await _land(t, team, gate);
      expect(find.byType(SlowSaveStrip), findsNothing);
      expect(_snacks(t), [deletedOnDevice]);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'xoá người chơi lúc sóng yếu, hộp chờ còn mở: quá 8 giây thì hộp tự dặn, nút "Ẩn đi" đứng '
        'yên (chưa có dải); ẩn hộp thì dặn ở dải dưới cùng tới khi xoá xong', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      final gate = _weakSignal(team, acked: true);
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá người chơi'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(seconds: 7));
      final hide = t.getRect(find.text('Ẩn đi'));
      await t.pump(const Duration(seconds: 2));
      await t.pump(const Duration(milliseconds: 300));
      expect(
          find.descendant(of: find.byType(AlertDialog), matching: _shownContaining(savingSlowly)),
          findsOneWidget);
      expect(find.byType(SlowSaveStrip), findsNothing, reason: 'hộp chờ đã tự dặn');
      expect(t.getRect(find.text('Ẩn đi')), hide, reason: 'nút "Ẩn đi" nhảy dưới ngón tay');

      await t.tap(find.text('Ẩn đi'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(find.byType(PlayersScreen), findsOneWidget);
      expect(find.descendant(of: find.byType(SlowSaveStrip), matching: find.text(savingSlowly)),
          findsOneWidget, reason: 'ẩn hộp rồi vẫn phải dặn đừng tắt app');

      gate.complete();
      for (var i = 0; i < 4; i++) {
        await team.settle(t);
        await t.pump(const Duration(milliseconds: 500));
      }
      await t.pumpAndSettle();
      expect(find.byType(SlowSaveStrip), findsNothing);
      expect(_snacks(t), ['Đã xoá Cường và tính lại tiền các buổi liên quan']);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'xoá buổi lúc sóng yếu (màn đã đóng): quá 8 giây dặn ở dải dưới cùng tới khi lệnh xoá vào '
        'máy, rồi báo đã xoá trên máy', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const SessionDetailScreen(sessionId: 's2'))),
              child: const Text('Mở buổi'),
            ),
          ),
        ),
      )));
      await team.settle(t);
      await t.tap(find.text('Mở buổi'));
      await t.pumpAndSettle();
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá buổi chơi'));
      await t.pumpAndSettle();
      final gate = _weakSignal(team);
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      expect(find.byType(SessionDetailScreen), findsNothing);
      await t.pump(const Duration(seconds: 7));
      expect(find.byType(SlowSaveStrip), findsNothing, reason: 'chưa quá 8 giây');
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      expect(_shownContaining(savingSlowly), findsOneWidget);
      expect(_snacks(t), isEmpty);
      await _land(t, team, gate);
      expect(find.byType(SlowSaveStrip), findsNothing);
      expect(_snacks(t), [deletedOnDevice]);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'tích tên lúc sóng yếu: quá 8 giây dặn ở dải dưới cùng (không phải thanh báo), vào máy '
        'rồi hết dặn, báo đã lưu trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionDetailScreen(sessionId: 's1')));
      await team.settle(t);
      await t.scrollUntilVisible(find.text('Cường'), 100, scrollable: verticalList());
      await t.pumpAndSettle();
      final gate = _weakSignal(team);
      await t.tap(find.text('Cường'));
      await t.pump();
      await t.pump(const Duration(seconds: 9));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(_shownContaining(savingSlowly), findsOneWidget);
      expect(find.byType(SlowSaveStrip), findsOneWidget);
      expect(_snacks(t), isEmpty);
      await t.pump(const Duration(minutes: 5));
      expect(find.byType(SlowSaveStrip), findsOneWidget, reason: 'chưa vào máy thì còn dặn');
      gate.complete();
      for (var i = 0; i < 6; i++) {
        await team.settle(t);
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(SlowSaveStrip), findsNothing);
      expect(_snacks(t), [savedOnDevice]);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets('màn dựng riêng (không có dải): lời dặn không đi đâu, không lỗi', (t) async {
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Trang'))));
      final note = SlowSaves.of(t.element(find.text('Trang'))).begin();
      note.text = 'khác';
      note.end();
      await t.pump();
      expect(find.byType(SlowSaveStrip), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  // =================================== lời dặn không che ô đang gõ (00 / 04)
  group('Lời dặn của việc khác còn đó: ô đang gõ không bị che', () {
    for (final d in [Device.se, Device.iphone15]) {
      for (final scale in [1.0, 1.35, 2.0]) {
        testWidgets(
            '${d.name} x$scale, Nộp quỹ: chọn người nộp, gõ số tiền rồi ghi chú lúc lời dặn của '
            'lần xoá chi phí còn đó: chữ đang gõ và dòng gợi ý không bị che, nút Cập nhật quỹ '
            'bấm được', (t) async {
          final (team, gate) = await _warnFromExpenseDelete(t, d, scale);
          await t.tap(find.text('Mở nộp quỹ'));
          await t.pumpAndSettle();
          await t.tap(find.byType(DropdownButtonFormField<String>));
          await t.pumpAndSettle();
          await t.tap(find.text('Bình').last);
          await t.pumpAndSettle();
          await _keyboard(t, d, 0, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(_field('Số tiền'), '50k');
          await t.pumpAndSettle();
          final problems = <String>[];
          _checkTyping(t, d, 'Số tiền', 'Số tiền', problems, hint: true);
          await t.testTextInput.receiveAction(TextInputAction.next);
          await t.pumpAndSettle();
          await t.enterText(_field(_depositNote), 'Tiền quỹ tháng 12');
          await t.pumpAndSettle();
          _checkTyping(t, d, 'Ghi chú', _depositNote, problems);
          final button = find.widgetWithText(FilledButton, 'Cập nhật quỹ');
          if (button.hitTestable().evaluate().isEmpty) problems.add('nút Cập nhật quỹ bị che');
          expect(_shownContaining(savingSlowly), findsOneWidget,
              reason: 'lời dặn phải còn tới khi lệnh xoá vào máy');
          await _land(t, team, gate);
          expect(_shownContaining('Đừng tắt app'), findsNothing);
          expect(problems, isEmpty);
          expect(t.takeException(), isNull);
        }, variant: ios);

        testWidgets(
            '${d.name} x$scale, Sửa buổi: gõ tiền sân rồi ghi chú lúc lời dặn còn đó: chữ đang '
            'gõ không bị che', (t) async {
          final (team, gate) = await _warnFromExpenseDelete(t, d, scale);
          await t.tap(find.text('Mở sửa buổi'));
          await t.pumpAndSettle();
          await _swipeUntilVisible(t, _field(_feeLabel));
          await t.tap(_field(_feeLabel));
          await t.pump();
          await _keyboard(t, d, 0, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(_field(_feeLabel), '500k');
          await t.pumpAndSettle();
          final problems = <String>[];
          _checkTyping(t, d, 'Tiền sân', _feeLabel, problems);
          // Cất bàn phím, kéo xuống tới Ghi chú, chạm vào gõ.
          FocusManager.instance.primaryFocus?.unfocus();
          await _keyboard(t, d, d.keyboard, 0);
          await t.pumpAndSettle();
          await _swipeUntilVisible(t, _field('Ghi chú'));
          await t.tap(_field('Ghi chú'));
          await t.pump();
          await _keyboard(t, d, 0, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(
              _field('Ghi chú'), 'Mang thêm bóng và nước cho cả nhóm, nhớ đặt sân sớm');
          await t.pumpAndSettle();
          _checkTyping(t, d, 'Ghi chú', 'Ghi chú', problems);
          expect(_shownContaining(savingSlowly), findsOneWidget);
          await _land(t, team, gate);
          expect(problems, isEmpty);
          expect(t.takeException(), isNull);
        }, variant: ios);

        testWidgets(
            '${d.name} x$scale, Thêm chi phí: gõ tên, số tiền, kéo xuống gõ ghi chú lúc lời dặn '
            'còn đó: ghi chú đang gõ không bị che', (t) async {
          final (team, gate) = await _warnFromExpenseDelete(t, d, scale);
          await t.tap(find.text('Mở thêm chi phí'));
          await t.pumpAndSettle();
          await _keyboard(t, d, 0, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(_field(_titleLabel), 'Mua bóng');
          await t.pumpAndSettle();
          await t.tap(_field('Số tiền'));
          await t.pumpAndSettle();
          await t.enterText(_field('Số tiền'), '600k');
          await t.pumpAndSettle();
          await t.testTextInput.receiveAction(TextInputAction.done);
          await t.pump();
          await _keyboard(t, d, d.keyboard, 0);
          await t.pumpAndSettle();
          await _swipeUntilVisible(t, _field('Ghi chú'));
          await t.tap(_field('Ghi chú'));
          await t.pump();
          await _keyboard(t, d, 0, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(_field('Ghi chú'), 'Mua 2 hộp bóng Franklin');
          await t.pumpAndSettle();
          final problems = <String>[];
          _checkTyping(t, d, 'Ghi chú', 'Ghi chú', problems);
          expect(_shownContaining(savingSlowly), findsOneWidget);
          await _land(t, team, gate);
          expect(problems, isEmpty);
          expect(t.takeException(), isNull);
        }, variant: ios);
      }
    }
  });

  // ============================ màn chính: nút nổi không che dòng cuối (05)
  group('Màn chính lúc lời dặn còn đó', () {
    for (final (d, scale, oneLine) in [
      (Device.se, 1.0, true),
      (Device.iphone15, 1.0, true),
      (Device.se, 1.35, false),
      (Device.iphone15, 1.35, false),
    ]) {
      testWidgets(
          '${d.name} x$scale: xoá Cường lúc sóng yếu, "Ẩn đi"; cuộn hết danh sách ở các tab thì '
          'dòng cuối không bị nút nổi che, chạm vào mở đúng dòng đó', (t) async {
        useDevice(t, d, textScale: scale);
        final now = DateTime.now();
        final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
          // Dữ liệu thường gặp: không ai ngưng, mỗi dòng một hàng.
          if (oneLine) await teamDoc.collection('players').doc('p7').update({'active': true});
          for (var i = 0; i < 8; i++) {
            await teamDoc.collection('expenses').doc('x$i').set({
              'title': 'Mua bóng lần ${i + 1}',
              'amount': 120000 + i * 1000,
              'date': Timestamp.fromDate(now.subtract(Duration(days: i + 1))),
              'playerIds': <String>[],
              'note': '',
              'commonUsed': 0,
              'perPlayer': <String, int>{},
              'createdAt': Timestamp.fromDate(now.subtract(Duration(days: i + 1))),
            });
          }
        });
        await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
        await team.settle(t);
        await t.tap(_tab('Người chơi'));
        await t.pumpAndSettle();
        await t.tap(find.text('Cường'));
        await t.pumpAndSettle();
        final gate = _weakSignal(team, acked: true);
        await t.tap(find.byType(PopupMenuButton<String>));
        await t.pumpAndSettle();
        await t.tap(find.text('Xoá người chơi'));
        await t.pumpAndSettle();
        await t.tap(find.text('Xoá'));
        await t.pump();
        await t.pump(const Duration(seconds: 9));
        await t.tap(find.text('Ẩn đi'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        await t.pumpAndSettle();
        expect(find.byType(PlayerDetailScreen), findsNothing);
        expect(_shownContaining(savingSlowly), findsOneWidget, reason: 'tiền đề: đang dặn');
        expect(find.text('Cường'), findsOneWidget, reason: 'tiền đề: lệnh xoá chưa vào máy');

        final problems = <String>[];
        Future<void> scrollToEnd() async {
          for (var i = 0; i < 10; i++) {
            await t.drag(verticalList(), const Offset(0, -500));
            await t.pumpAndSettle();
          }
        }

        /// Chữ trong [row] bị nút nổi che (phần diện tích); dòng cuối phải nằm
        /// trọn trên thanh tab và dải dặn.
        Map<String, double> covered(String tab, Finder row) {
          final fab = t.getRect(find.byType(FloatingActionButton));
          final out = <String, double>{};
          for (final e in find.descendant(of: row, matching: find.byType(RichText)).evaluate()) {
            final r = _rectOf(e);
            final hit = r.intersect(fab);
            if (hit.width <= 0 || hit.height <= 0) continue;
            out[(e.widget as RichText).text.toPlainText()] =
                (hit.width * hit.height) / (r.width * r.height);
          }
          if (out.isNotEmpty) problems.add('tab $tab: nút nổi che dòng cuối: $out');
          final bottom = t.getRect(row).bottom;
          for (final r in [t.getRect(find.byType(NavigationBar)), ..._noteRects(t)]) {
            if (bottom > r.top + 0.5) {
              problems.add('tab $tab: dòng cuối (tới $bottom) bị che ở ${_r(r)}');
            }
          }
          return out;
        }

        // Người chơi: chạm số dư người cuối danh sách.
        await scrollToEnd();
        final lastPlayer =
            find.descendant(of: verticalList(), matching: find.byType(ListTile)).last;
        final name = (t.widget<ListTile>(lastPlayer).title! as Text).data!;
        covered('Người chơi', lastPlayer);
        final balance = _rectOf(
            find.descendant(of: lastPlayer, matching: find.byType(RichText)).evaluate().last);
        await t.tapAt(balance.center);
        await t.pumpAndSettle();
        if (find.text('Thêm người chơi').evaluate().isNotEmpty) {
          problems.add('chạm số dư người cuối ($name) lại mở "Thêm người chơi"');
          await t.tap(find.text('Huỷ'));
          await t.pumpAndSettle();
        } else if (find.byType(PlayerDetailScreen).evaluate().isEmpty) {
          problems.add('chạm số dư người cuối ($name) không mở trang người đó');
        } else {
          expect(find.descendant(of: find.byType(AppBar), matching: find.text(name)),
              findsOneWidget);
          await t.tap(find.byType(BackButton));
          await t.pumpAndSettle();
        }

        // Buổi chơi: chạm dòng cuối của thẻ cuối.
        await t.tap(_tab('Buổi chơi'));
        await t.pumpAndSettle();
        await scrollToEnd();
        final lastCard = find.descendant(of: verticalList(), matching: find.byType(Card)).last;
        covered('Buổi chơi', lastCard);
        final cardTexts = find.descendant(of: lastCard, matching: find.byType(RichText));
        await t.tapAt(_rectOf(cardTexts.evaluate().last).center);
        await t.pumpAndSettle();
        if (find.byType(SessionFormScreen).evaluate().isNotEmpty) {
          problems.add('chạm thẻ buổi cuối lại mở form Tạo buổi');
          await t.tap(find.byType(BackButton));
          await t.pumpAndSettle();
        } else if (find.byType(SessionDetailScreen).evaluate().isEmpty) {
          problems.add('chạm thẻ buổi cuối không mở buổi đó');
        } else {
          await t.tap(find.byType(BackButton));
          await t.pumpAndSettle();
        }

        // Chi phí: chạm dòng cuối của chi phí cuối.
        await t.tap(_tab('Chi phí'));
        await t.pumpAndSettle();
        await scrollToEnd();
        final lastExpense = find.descendant(of: verticalList(), matching: find.byType(Card)).last;
        covered('Chi phí', lastExpense);
        final expenseTexts = find.descendant(of: lastExpense, matching: find.byType(RichText));
        await t.tapAt(_rectOf(expenseTexts.evaluate().last).center);
        await t.pumpAndSettle();
        if (find.byType(ExpenseFormScreen).evaluate().isNotEmpty) {
          problems.add('chạm chi phí cuối lại mở form Thêm chi phí');
          await t.tap(find.byType(BackButton));
          await t.pumpAndSettle();
        } else if (find.byType(BottomSheet).evaluate().isEmpty) {
          problems.add('chạm chi phí cuối không mở bảng thao tác');
        } else {
          await t.tapAt(const Offset(200, 30));
          await t.pumpAndSettle();
        }

        expect(_shownContaining(savingSlowly), findsOneWidget,
            reason: 'lời dặn phải còn tới khi lệnh xoá vào máy');
        gate.complete();
        await t.pump();
        for (var i = 0; i < 4; i++) {
          await team.settle(t);
          await t.pump(const Duration(milliseconds: 500));
        }
        await t.pumpAndSettle();
        expect(_shownContaining('Đừng tắt app'), findsNothing);
        expect(problems, isEmpty);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  // ===================== lưu chi phí chậm, rời form, kết quả về ngay sau (08)
  group('Lưu chi phí lúc sóng yếu rồi rời form', () {
    /// Màn như tab Chi phí: nút mở form Thêm chi phí.
    Widget home() => Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.push(
                    context, MaterialPageRoute(builder: (_) => const ExpenseFormScreen())),
                child: const Text('Thêm chi phí'),
              ),
            ),
          ),
        );
    const named = 'Chi phí "Mua bóng": mạng yếu, đang lưu vào máy… Đừng tắt app.';

    /// Lưu "Mua bóng" 90k lúc sóng yếu, chờ tới khi app dặn đừng tắt app, bấm
    /// quay lại và chạy từng khung hình tới khi form đóng hẳn.
    Future<(FakeTeam, Completer<void>)> saveSlowThenLeave(WidgetTester t,
        {Object? failWith}) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(home()));
      await team.settle(t);
      await t.tap(find.text('Thêm chi phí'));
      await t.pumpAndSettle();
      await t.enterText(_field(_titleLabel), 'Mua bóng');
      await t.enterText(_field('Số tiền'), '90k');
      await t.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final gate = _weakSignal(team, failWith: failWith);
      await t.tap(find.widgetWithText(FilledButton, 'Lưu & trừ quỹ'));
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300));
      expect(_shownContaining(savingSlowly), findsOneWidget,
          reason: 'tiền đề: dặn đừng tắt app trên form');
      await t.tap(find.byType(BackButton));
      var ms = 0;
      while (find.byType(ExpenseFormScreen).evaluate().isNotEmpty && ms < 3000) {
        await t.pump(const Duration(milliseconds: 16));
        ms += 16;
      }
      expect(find.byType(ExpenseFormScreen), findsNothing, reason: 'tiền đề: form đã đóng');
      return (team, gate);
    }

    for (final landMs in [0, 50, 100, 150, 200, 250, 300]) {
      testWidgets(
          'chi phí vào máy ${landMs}ms sau khi form đóng: trong 1 giây báo đã lưu trên máy, '
          'không còn lời dặn đừng tắt app', (t) async {
        final (team, gate) = await saveSlowThenLeave(t);
        expect(_shownContaining('Đừng tắt app'), findsOneWidget, reason: 'tiền đề: vẫn đang dặn');
        await _frames(t, landMs);
        gate.complete();
        await t.pump();
        await team.settle(t, rounds: 6);
        final docs = await t.runAsync(() => team.teamDoc.collection('expenses').get());
        expect(docs!.docs.map((d) => d.data()['title']), ['Mua bóng'],
            reason: 'tiền đề: chi phí đã vào bộ nhớ máy');
        await _frames(t, 1000);
        expect(_snacks(t), [savedOnDevice]);
        expect(_shownContaining('Đừng tắt app'), findsNothing);
        await t.pump(const Duration(minutes: 60));
        expect(_shownContaining('Đừng tắt app'), findsNothing,
            reason: 'chi phí đã vào máy mà vẫn bảo đừng tắt app');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'rời form lúc còn chậm: lời dặn đổi ngay tại chỗ thành câu ghi rõ chi phí nào, lúc nào '
        'cũng còn một lời dặn, tới khi chi phí vào máy', (t) async {
      final (team, gate) = await saveSlowThenLeave(t);
      for (var i = 0; i < 20; i++) {
        expect(_shownContaining('Đừng tắt app'), findsOneWidget, reason: 'khung hình $i');
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(_shownContaining(named), findsOneWidget);
      expect(_snacks(t), isEmpty, reason: 'lời dặn không phải thanh báo vuốt tắt được');
      await t.pump(const Duration(minutes: 30));
      expect(_shownContaining(named), findsOneWidget, reason: 'chưa vào máy thì còn dặn');
      gate.complete();
      await t.pump();
      await team.settle(t, rounds: 6);
      await _frames(t, 1000);
      expect(_snacks(t), [savedOnDevice]);
      expect(_shownContaining('Đừng tắt app'), findsNothing);
      expect(t.takeException(), isNull);
    }, variant: ios);

    for (final landMs in [100, 300]) {
      testWidgets(
          'lưu hỏng ${landMs}ms sau khi form đóng: báo "Không lưu được", không còn bảo đang lưu',
          (t) async {
        final (team, gate) = await saveSlowThenLeave(t,
            failWith: FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
        await _frames(t, landMs);
        gate.complete();
        await t.pump();
        await team.settle(t, rounds: 6);
        await _frames(t, 1000);
        expect(_snacks(t), ['Không lưu được: Cần mã bảo mật quản trị để sửa']);
        await t.pump(const Duration(minutes: 60));
        expect(_shownContaining('đang lưu vào máy'), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  // =========================== xoá lại người đang xoá lúc sóng yếu (10)
  group('Xoá lại người chơi đang xoá lúc sóng yếu', () {
    Future<(_StepRepo, TeamStore)> deleteAndHide(WidgetTester t, FakeTeam team) async {
      // Chỉ máy này mở app: máy quản trị khác đang mở (TeamStore sẵn có của
      // FakeTeam) sẽ tự gỡ Cường khỏi các buổi trước bước 2 của máy này.
      team.store.dispose();
      final repo = _StepRepo(team.db);
      final store = await _storeFor(t, team, repo);
      await t.pumpWidget(_appWith(team, store, const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      repo.first = Completer<void>();
      repo.later = Completer<void>();
      repo.armed = true;
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá người chơi'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Ẩn đi'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(find.byType(PlayersScreen), findsOneWidget);
      expect(_shownContaining(savingSlowly), findsOneWidget, reason: 'tiền đề: đang dặn');
      expect(find.text('Cường'), findsOneWidget, reason: 'tiền đề: chưa có gì vào máy');
      // Cường còn trong danh sách: mở lại, xoá lần nữa.
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá người chơi'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Đang xoá Cường, chờ xong đã'), findsOneWidget);
      expect(repo.deleteCalls, 1, reason: 'không xoá hai lần');
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      return (repo, store);
    }

    Future<bool> playerOnDevice(WidgetTester t, FakeTeam team) async {
      late bool exists;
      await t.runAsync(() async {
        exists = (await team.teamDoc.collection('players').doc('p2').get()).exists;
      });
      return exists;
    }

    Future<void> finish(WidgetTester t, FakeTeam team, _StepRepo repo) async {
      if (!repo.first!.isCompleted) repo.first!.complete();
      if (!repo.later!.isCompleted) repo.later!.complete();
      for (var i = 0; i < 6; i++) {
        await team.settle(t);
        await t.pump(const Duration(milliseconds: 500));
      }
      await t.pumpAndSettle();
    }

    testWidgets(
        'chưa bước nào vào máy: câu "Đang xoá Cường, chờ xong đã" không cất lời dặn, 30 giây sau '
        'vẫn dặn đừng tắt app; xoá xong mới hết', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, _) = await deleteAndHide(t, team);
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 5));
      }
      await t.pumpAndSettle();
      expect(await playerOnDevice(t, team), isTrue, reason: 'tiền đề: lệnh xoá chưa vào máy');
      expect(_shownContaining('Đừng tắt app'), findsOneWidget,
          reason: 'lệnh xoá chưa vào máy mà không còn lời dặn đừng tắt app');
      await finish(t, team, repo);
      expect(_shownContaining('Đừng tắt app'), findsNothing);
      expect(_snacks(t), ['Đã xoá Cường và tính lại tiền các buổi liên quan']);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        'bước xoá người đã vào máy (Cường rời danh sách) mà các buổi còn chưa tính lại: vẫn dặn '
        'đừng tắt app', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, _) = await deleteAndHide(t, team);
      await t.pump(const Duration(seconds: 5));
      repo.first!.complete();
      for (var i = 0; i < 4; i++) {
        await team.settle(t);
        await t.pump(const Duration(milliseconds: 500));
      }
      await t.pump(const Duration(seconds: 5));
      expect(await playerOnDevice(t, team), isFalse, reason: 'tiền đề: bước 1 đã vào máy');
      expect((await team.session(t, 's0')).mentions('p2'), isTrue,
          reason: 'tiền đề: buổi chưa tính lại trên máy');
      expect(_shownContaining('Đừng tắt app'), findsOneWidget,
          reason: 'tắt app lúc này là các buổi vẫn trừ tiền người đã xoá');
      await finish(t, team, repo);
      expect(_shownContaining('Đừng tắt app'), findsNothing);
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  // ============ gán tin Zalo lúc sóng yếu, buổi bị xoá ở máy khác (11)
  group('Gán tin Zalo lúc sóng yếu', () {
    const gone =
        'Không gán được "Long Phạm" cho Phạm Hoàng Long: buổi "Tối thứ 5 sân Cầu Giấy" đã bị xoá';

    Future<(FakeTeam, TeamStore, _ZaloRepo)> slowAssign(WidgetTester t,
        {required bool holdPlayerAck}) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: const {
            'zaloBotToken': 'tok',
            'zaloBotName': 'Bot Quỹ',
            'zaloGroupId': 'g1',
            'zaloWebhookEnabled': true,
            'zaloWebhookUrl': 'https://hook.test',
          },
          extra: (db, teamDoc) => teamDoc.collection('sessions').doc('s1').update({
                'zaloPending': [
                  ZaloPendingVote(
                          zaloId: 'z-long',
                          name: 'Long Phạm',
                          text: '1',
                          vote: true,
                          date: DateTime.now())
                      .toMap(),
                ],
              }));
      final repo = _ZaloRepo(team.db);
      final store = await _storeFor(t, team, repo);
      await t.pumpWidget(_appWith(team, store, const SessionDetailScreen(sessionId: 's1')));
      for (var i = 0; i < 6; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 50));
      }
      repo.gate = Completer<void>();
      if (holdPlayerAck) repo.playerAck = Completer<void>();
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(
          find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pump(const Duration(seconds: 9));
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(_shownContaining(savingSlowly), findsOneWidget, reason: 'tiền đề: hàng đợi còn đọc');
      return (team, store, repo);
    }

    for (final hold in [true, false]) {
      testWidgets(
          'buổi đã bị xoá ở máy khác (máy này chưa nhận tin), lệnh nhớ Zalo id '
          '${hold ? 'còn chờ máy chủ' : 'đã được nhận'}: báo "đã bị xoá", không báo đã gán; '
          'hết lời dặn', (t) async {
        final (team, store, repo) = await slowAssign(t, holdPlayerAck: hold);
        // Kết quả đọc máy chủ (buổi không còn) tới trước tin buổi bị xoá.
        repo.sessionGoneOnServer = true;
        repo.gate!.complete();
        repo.gate = null;
        await t.pump();
        for (var i = 0; i < 20; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(store.sessionView('s1'), isNotNull, reason: 'tiền đề: máy này chưa nhận tin xoá');
        expect(_snacks(t), [gone]);
        expect(_shownContaining('Đừng tắt app'), findsNothing);
        expect((await team.session(t, 's1')).votes['p8'], isNull);
        // Lát sau mới nhận tin buổi bị xoá, rồi máy chủ nhận lệnh nhớ Zalo id.
        await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').delete());
        await team.settle(t);
        repo.playerAck?.complete();
        await team.settle(t);
        await t.pump(const Duration(seconds: 1));
        expect(_snacks(t).where((s) => s.startsWith('Đã gán')), isEmpty);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  // ============ bàn phím trượt lên / xuống lúc lời dặn còn đó (iPhone có thanh Home)
  group('Bàn phím trượt lúc lời dặn còn đó', () {
    /// Đang ở form Thêm chi phí (bàn phím cất), lời dặn ở dải: chạm Ghi chú, bàn
    /// phím trượt lên rồi cất, từng khung hình như iOS. Nút "Lưu & trừ quỹ" chỉ
    /// được đi theo bàn phím; dải giữ nguyên cỡ suốt lúc đó.
    Future<void> slideOnExpenseForm(WidgetTester t, Device d) async {
      final button = find.widgetWithText(FilledButton, 'Lưu & trừ quỹ');
      final strip = find.byType(SlowSaveStrip);
      expect(strip, findsOneWidget, reason: 'tiền đề: đang dặn ở dải');
      await _swipeUntilVisible(t, _field('Ghi chú'));
      final rest = t.getRect(button).bottom;
      final heights = <double>{t.getSize(strip).height};
      final ys = <double>[];
      void measure() {
        ys.add(t.getRect(button).bottom);
        heights.add(t.getSize(strip).height);
      }

      await t.tap(_field('Ghi chú'));
      await t.pump();
      await _slideLikeIos(t, d, 0, d.keyboard, measure);
      final up = [...ys];
      ys.clear();
      await t.pumpAndSettle();
      final top = t.getRect(button).bottom;
      FocusManager.instance.primaryFocus?.unfocus();
      await _slideLikeIos(t, d, d.keyboard, 0, measure);
      final down = [...ys];
      await t.pumpAndSettle();
      final path = 'nghỉ $rest, lên ${up.map((y) => y.round()).join(',')}, '
          'xuống ${down.map((y) => y.round()).join(',')}';
      expect(top, lessThanOrEqualTo(d.size.height - d.keyboard + 0.5),
          reason: 'tiền đề: nút nằm trên bàn phím');
      expect(_against(up, rest, rising: true), lessThan(0.5),
          reason: 'bàn phím lên mà nút tụt xuống: $path');
      expect(_against(down, top, rising: false), lessThan(0.5),
          reason: 'bàn phím xuống mà nút nảy lên: $path');
      expect(t.getRect(button).bottom, moreOrLessEquals(rest), reason: 'nút về đúng chỗ cũ');
      expect(heights, hasLength(1), reason: 'dải đổi cỡ giữa lúc bàn phím trượt: $heights');
    }

    for (final d in [Device.iphone15, Device.se]) {
      testWidgets(
          '${d.name}, Thêm chi phí lúc lời dặn còn đó: chạm Ghi chú rồi cất bàn phím, nút "Lưu & '
          'trừ quỹ" chỉ đi theo bàn phím, không tụt xuống hay nảy lên ngược chiều', (t) async {
        useDevice(t, d);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(_launcher()));
        await team.settle(t);
        await t.tap(find.text('Mở thêm chi phí'));
        await t.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        final note = SlowSaves.of(t.element(find.byType(ExpenseFormScreen))).begin();
        await t.pumpAndSettle();
        await slideOnExpenseForm(t, d);
        note.end();
        await t.pumpAndSettle();
        expect(find.byType(SlowSaveStrip), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);

      testWidgets(
          '${d.name}: lời dặn của lần xoá chi phí lúc sóng yếu (bảng đã đóng) còn đó, mở Thêm '
          'chi phí, chạm Ghi chú rồi cất bàn phím: nút Lưu không đi ngược chiều bàn phím',
          (t) async {
        final (team, gate) = await _warnFromExpenseDelete(t, d, 1.0);
        await t.tap(find.text('Mở thêm chi phí'));
        await t.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await slideOnExpenseForm(t, d);
        expect(_shownContaining(savingSlowly), findsOneWidget,
            reason: 'lời dặn còn tới khi lệnh xoá vào máy');
        await _land(t, team, gate);
        expect(find.byType(SlowSaveStrip), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);

      testWidgets(
          '${d.name}, hộp "Thêm người chơi" lúc lời dặn còn đó: bàn phím trượt lên rồi cất, hộp '
          'thoại chỉ đi theo bàn phím', (t) async {
        useDevice(t, d);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const PlayersScreen()));
        await team.settle(t);
        final note = SlowSaves.of(t.element(find.byType(PlayersScreen))).begin();
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FloatingActionButton, 'Thêm'));
        await t.pumpAndSettle();
        expect(find.text('Thêm người chơi'), findsOneWidget);
        final save = find.widgetWithText(FilledButton, 'Lưu');
        final rest = t.getRect(save).bottom;
        final ys = <double>[];
        await _slideLikeIos(t, d, 0, d.keyboard, () => ys.add(t.getRect(save).bottom));
        final up = [...ys];
        ys.clear();
        await t.pumpAndSettle();
        final top = t.getRect(save).bottom;
        FocusManager.instance.primaryFocus?.unfocus();
        await _slideLikeIos(t, d, d.keyboard, 0, () => ys.add(t.getRect(save).bottom));
        final down = [...ys];
        await t.pumpAndSettle();
        final path = 'nghỉ $rest, lên ${up.map((y) => y.round()).join(',')}, '
            'xuống ${down.map((y) => y.round()).join(',')}';
        expect(top, lessThanOrEqualTo(d.size.height - d.keyboard + 0.5),
            reason: 'tiền đề: nút Lưu nằm trên bàn phím');
        expect(_against(up, rest, rising: true), lessThan(0.5),
            reason: 'bàn phím lên mà hộp thoại tụt xuống: $path');
        expect(_against(down, top, rising: false), lessThan(0.5),
            reason: 'bàn phím xuống mà hộp thoại nảy lên: $path');
        await t.tap(find.text('Huỷ'));
        await t.pumpAndSettle();
        note.end();
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });
}

/// Hàng đợi thật; chỉ điều khiển lúc từng lô ghi vào máy (đọc máy chủ còn chờ
/// lúc sóng yếu): lô 1 của lần xoá người (người + sổ quỹ) chờ [first], các lô
/// sau (tính lại các buổi) chờ [later].
class _StepRepo extends TeamRepository {
  _StepRepo(FakeFirebaseFirestore db) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = (batch) {
      if (!armed) return FakeTeam.fakeSend(batch);
      final n = ++batches;
      final gate = n == 1 ? first!.future : later!.future;
      final applied = gate.then((_) => batch.commit());
      return (applied: applied, acked: applied);
    };
  }

  bool armed = false;
  int batches = 0;
  Completer<void>? first;
  Completer<void>? later;
  int deleteCalls = 0;

  @override
  SentWrite queuePlayerDelete(String id) {
    deleteCalls++;
    return super.queuePlayerDelete(id);
  }
}

/// Gán tin Zalo: hàng đợi còn đọc ([gate]), máy chủ đã xoá buổi
/// ([sessionGoneOnServer]), lệnh nhớ Zalo id vào máy ngay nhưng máy chủ chưa
/// nhận tới khi [playerAck] xong.
class _ZaloRepo extends TeamRepository {
  _ZaloRepo(FakeFirebaseFirestore db) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }

  Completer<void>? gate;
  Completer<void>? playerAck;
  bool sessionGoneOnServer = false;

  @override
  Future<Session?> editSessionFresh(String id, Session? Function(Session fresh) edit,
      {bool keepRemoteVotes = true, void Function()? onSent, bool serverOnly = false}) async {
    final g = gate;
    if (g != null) await g.future;
    if (sessionGoneOnServer) return null;
    return super.editSessionFresh(id, edit,
        keepRemoteVotes: keepRemoteVotes, onSent: onSent, serverOnly: serverOnly);
  }

  @override
  Future<void> updatePlayer(String id, Map<String, dynamic> data) {
    final ack = playerAck;
    if (ack == null) return super.updatePlayer(id, data);
    return super.updatePlayer(id, data).then((_) => ack.future);
  }
}
