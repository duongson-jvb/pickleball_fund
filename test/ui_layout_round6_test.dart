// Bố cục ở chữ trợ năng rất lớn trên iPhone, các lỗi còn lại sau vòng 5:
// - Nút nổi có chữ ("Tạo buổi / vote", "Thêm loại nước", "Nộp quỹ chung"…): tới
//   cỡ AX5, có hay không bật Chữ đậm, nút nằm trọn trong màn hình (cách hai mép
//   16pt như mép phải), nhãn đọc được hết, chạm vẫn trúng; chữ vừa thì nút y như
//   trước.
// - Loại nước & giá chưa có loại nào: chữ rất lớn vẫn vuốt đọc hết câu hướng
//   dẫn, dòng cuối nằm trên nút "Thêm loại nước".
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/screens/expenses/expense_form_screen.dart';
import 'package:pickleball_fund/screens/expenses/expenses_screen.dart';
import 'package:pickleball_fund/screens/fund/common_fund_screen.dart';
import 'package:pickleball_fund/screens/fund/deposit_screen.dart';
import 'package:pickleball_fund/screens/home_screen.dart';
import 'package:pickleball_fund/screens/players/player_detail_screen.dart';
import 'package:pickleball_fund/screens/players/players_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/screens/sessions/sessions_screen.dart';
import 'package:pickleball_fund/screens/settings/drink_types_screen.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

/// Cỡ chữ của iOS: hệ số = cỡ chữ "body" của hạng chữ / 17.
const _sizes = [
  ('x1.0', 1.0),
  ('x1.35', 1.35),
  ('x2.0', 2.0),
  ('AX3', 40 / 17),
  ('AX4', 47 / 17),
  ('AX5', 53 / 17),
];

/// Máy bật Phóng to màn hình (iPhone SE / mini): chỉ rộng 320pt.
const _zoomed = Device('iPhone phóng to màn hình', Size(320, 568), 20, 0, 216);

/// Lề của nút nổi tới mép màn hình (như mép phải).
const _margin = kFloatingActionButtonMargin;

/// Một nút nổi có chữ của app: ở màn nào ([tab] của màn chính, hay màn riêng),
/// chạm vào thì mở ra gì.
class _Fab {
  const _Fab(this.where, this.label, this.icon, this.screen, this.opened, {this.tab});
  final String where;
  final String label;
  final IconData icon;
  final Widget Function() screen;
  final Finder opened;
  final String? tab;
}

Widget _home() => HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {});

/// Mọi `FloatingActionButton.extended` trong app.
final _fabs = [
  _Fab('tab Buổi chơi', 'Tạo buổi / vote', Icons.add, _home, find.byType(SessionFormScreen),
      tab: 'Buổi chơi'),
  _Fab('tab Người chơi', 'Thêm', Icons.person_add, _home, find.text('Thêm người chơi'),
      tab: 'Người chơi'),
  _Fab('tab Chi phí', 'Thêm chi phí', Icons.add, _home, find.byType(ExpenseFormScreen),
      tab: 'Chi phí'),
  _Fab('màn Buổi chơi riêng', 'Tạo buổi / vote', Icons.add, () => const SessionsScreen(),
      find.byType(SessionFormScreen)),
  _Fab('màn Người chơi riêng', 'Thêm', Icons.person_add, () => const PlayersScreen(),
      find.text('Thêm người chơi')),
  _Fab('màn Chi phí riêng', 'Thêm chi phí', Icons.add, () => const ExpensesScreen(),
      find.byType(ExpenseFormScreen)),
  _Fab('Loại nước & giá', 'Thêm loại nước', Icons.add, () => const DrinkTypesScreen(),
      find.byType(AlertDialog)),
  _Fab('Loại nước Revive', 'Đổi giá', Icons.price_change,
      () => const DrinkTypeDetailScreen(typeId: 'd1'), find.byType(AlertDialog)),
  _Fab('trang của An', 'Nộp quỹ', Icons.add_card, () => const PlayerDetailScreen(playerId: 'p0'),
      find.byType(DepositScreen)),
  _Fab('Quỹ chung', 'Nộp quỹ chung', Icons.add, () => const CommonFundScreen(),
      find.text('Nộp vào quỹ chung')),
];

String _r(Rect r) => '${r.left.toStringAsFixed(1)},${r.top.toStringAsFixed(1)}'
    '..${r.right.toStringAsFixed(1)},${r.bottom.toStringAsFixed(1)}';

bool _same(Rect a, Rect b) =>
    (a.left - b.left).abs() < 0.01 &&
    (a.top - b.top).abs() < 0.01 &&
    (a.right - b.right).abs() < 0.01 &&
    (a.bottom - b.bottom).abs() < 0.01;

/// Đoạn chữ nhãn [label] của nút [fab] và khung nó chiếm trên màn hình (đã tính
/// phần thu nhỏ, nếu có).
(RenderParagraph, Rect) _label(WidgetTester t, Finder fab, String label) {
  final p = t.renderObject<RenderParagraph>(find.descendant(
      of: fab,
      matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == label)));
  return (p, MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size));
}

/// Nút nổi như trước khi sửa (nhãn là chữ trần), cùng máy và cỡ chữ: cỡ nút và
/// chỗ của nhãn trong nút.
Future<(Size, Rect)> _plain(WidgetTester t, FakeTeam team, _Fab f) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpWidget(team.app(Scaffold(
    floatingActionButton: FloatingActionButton.extended(
        onPressed: () {}, icon: Icon(f.icon), label: Text(f.label)),
  )));
  await t.pump();
  final fab = find.byType(FloatingActionButton);
  final r = t.getRect(fab);
  return (r.size, _label(t, fab, f.label).$2.shift(-r.topLeft));
}

/// Mở màn của [f] (tab đúng chỗ, nếu là tab của màn chính) trong app mới.
Future<void> _open(WidgetTester t, FakeTeam team, _Fab f) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpWidget(team.app(f.screen()));
  await team.settle(t);
  await t.pumpAndSettle();
  if (f.tab != null) {
    await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(f.tab!)));
    await t.pumpAndSettle();
  }
}

/// Chạm ở [p] thì trúng [target] (hit test thật, thứ nằm trên cùng).
bool _hits(WidgetTester t, Offset p, RenderObject target) =>
    t.hitTestOnBinding(p).path.any((e) => identical(e.target, target));

/// Nút nổi của [f] đang hiện: nằm trọn trong màn hình, cách hai mép 16pt, vẫn
/// cao 56pt, chạm đâu trên nút cũng trúng; nhãn một dòng, không mất chữ nào,
/// nằm trọn trong nút, nếu phải thu nhỏ thì không nhỏ đi quá [minScale]. [plain]
/// là nút như trước khi sửa (xem [_plain]): vừa chỗ thì nút phải y như vậy.
void _check(WidgetTester t, Device d, _Fab f, (Size, Rect) plain, List<String> problems,
    {double minScale = 0.85}) {
  final what = '${f.where} "${f.label}"';
  final fab = find.widgetWithText(FloatingActionButton, f.label);
  if (fab.evaluate().length != 1) {
    problems.add('$what: không thấy đúng một nút');
    return;
  }
  final r = t.getRect(fab);
  final (p, l) = _label(t, fab, f.label);
  final k = l.width / p.size.width;
  // Lề an toàn hai bên của màn hình thật (máy xoay ngang có tai thỏ).
  final dpr = t.view.devicePixelRatio;
  final left = _margin + t.view.padding.left / dpr;
  final right = d.size.width - _margin - t.view.padding.right / dpr;
  if (r.left < left - 0.5 || r.right > right + 0.5) {
    problems.add('$what: nút ${_r(r)} lòi ra ngoài lề ($left..$right)');
  }
  if ((r.height - 56).abs() > 0.01) problems.add('$what: nút cao ${r.height}, không còn 56pt');
  final target = t.renderObject(fab);
  for (final x in [r.left + 4, r.center.dx, r.right - 4]) {
    if (!_hits(t, Offset(x, r.center.dy), target)) {
      problems.add('$what: chạm ở x=${x.toStringAsFixed(1)} không trúng nút');
    }
  }
  final lines = p
      .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: f.label.length))
      .map((b) => b.top.round())
      .toSet()
      .length;
  if (lines != 1) problems.add('$what: nhãn xuống $lines dòng (nút chỉ cao 56pt)');
  if (p.size.width < p.getMaxIntrinsicWidth(double.infinity) - 0.5) {
    problems.add('$what: nhãn bị cắt bớt chữ');
  }
  if (l.left < r.left - 0.5 || l.right > r.right + 0.5) {
    problems.add('$what: nhãn ${_r(l)} lòi ra ngoài nút ${_r(r)}');
  }
  if (k < minScale) problems.add('$what: nhãn bị thu nhỏ quá (x${k.toStringAsFixed(3)})');
  final (plainSize, plainLabel) = plain;
  if (plainSize.width <= right - left + 0.01) {
    // Nhãn vừa chỗ: nút y như trước, cùng cỡ, cùng chỗ, nhãn không thu nhỏ.
    if ((r.width - plainSize.width).abs() > 0.01 || (r.height - plainSize.height).abs() > 0.01) {
      problems.add('$what: nút đổi cỡ ${r.size} (trước: $plainSize)');
    }
    if ((r.right - right).abs() > 0.01) problems.add('$what: nút dời chỗ (mép phải ${r.right})');
    final inside = l.shift(-r.topLeft);
    if (!_same(inside, plainLabel)) {
      problems.add('$what: nhãn dời chỗ / đổi cỡ ${_r(inside)} (trước: ${_r(plainLabel)})');
    }
  }
  if (f.tab != null) {
    final nav = t.getRect(find.byType(NavigationBar));
    if (r.bottom > nav.top + 0.5) problems.add('$what: nút ${_r(r)} đè lên thanh tab');
  }
}

void main() {
  setUpAll(loadAppFonts);

  // ===================================== nút nổi có chữ ở chữ rất lớn (A3)
  group('Nút nổi có chữ, chữ tới AX5', () {
    for (final d in [Device.se, Device.iphone15]) {
      for (final bold in [false, true]) {
        for (final (name, scale) in _sizes) {
          final big = name == 'AX5';
          testWidgets(
              '${d.name} $name${bold ? ', Chữ đậm' : ''}: mọi nút nổi có chữ nằm trọn trong màn '
              'hình (cách hai mép 16pt), đọc hết nhãn${big ? ', chạm là mở đúng chỗ' : ''}; '
              'nhãn vừa chỗ thì nút y như trước', (t) async {
            useDevice(t, d, textScale: scale);
            if (bold) {
              t.platformDispatcher.accessibilityFeaturesTestValue =
                  FakeAccessibilityFeatures(boldText: true);
              addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
            }
            final team = await FakeTeam.create(t);
            final problems = <String>[];
            for (final f in _fabs) {
              final plain = await _plain(t, team, f);
              await _open(t, team, f);
              _check(t, d, f, plain, problems);
              if (big) {
                // Chạm vào nhãn (đã thu nhỏ, nếu phải) là mở đúng việc của nút.
                await t.tap(find.widgetWithText(FloatingActionButton, f.label));
                await t.pumpAndSettle();
                if (f.opened.evaluate().isEmpty) problems.add('${f.where}: chạm nút không mở');
              }
            }
            await t.pumpWidget(const SizedBox());
            expect(problems, isEmpty);
            expect(t.takeException(), isNull);
          }, variant: ios);
        }
      }
    }

    testWidgets(
        '${_zoomed.name} AX5, Chữ đậm: nút nổi vẫn nằm trọn trong màn hình, nhãn một dòng '
        'không mất chữ', (t) async {
      useDevice(t, _zoomed, textScale: 53 / 17);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(boldText: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final team = await FakeTeam.create(t);
      final problems = <String>[];
      for (final f in _fabs) {
        final plain = await _plain(t, team, f);
        await _open(t, team, f);
        // Màn hẹp hơn iPhone SE: nhãn dài phải nhỏ hơn nữa (vẫn to hơn cỡ AX2).
        _check(t, _zoomed, f, plain, problems, minScale: 0.65);
      }
      await t.pumpWidget(const SizedBox());
      expect(problems, isEmpty);
      expect(t.takeException(), isNull);
    }, variant: ios);

    for (final d in [Device.se, Device.iphone15]) {
      testWidgets(
          '${d.name} AX5, lời dặn đang ở dải: nút nổi của các tab nằm trọn trong màn hình, trên '
          'thanh tab và dải, chạm là mở đúng chỗ', (t) async {
        useDevice(t, d, textScale: 53 / 17);
        final team = await FakeTeam.create(t);
        final problems = <String>[];
        for (final f in _fabs.where((f) => f.tab != null)) {
          final plain = await _plain(t, team, f);
          await _open(t, team, f);
          final note = SlowSaves.of(t.element(find.byType(HomeScreen))).begin();
          await t.pumpAndSettle();
          _check(t, d, f, plain, problems);
          final strip = t.getRect(find.byType(SlowSaveStrip));
          final fab = t.getRect(find.widgetWithText(FloatingActionButton, f.label));
          if (fab.bottom > strip.top + 0.5) problems.add('${f.where}: nút đè lên dải dặn');
          await t.tap(find.widgetWithText(FloatingActionButton, f.label));
          await t.pumpAndSettle();
          if (f.opened.evaluate().isEmpty) problems.add('${f.where}: chạm nút không mở');
          note.end();
          await t.pumpAndSettle();
        }
        await t.pumpWidget(const SizedBox());
        expect(problems, isEmpty);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  // ====================== Loại nước & giá chưa có loại nào, chữ rất lớn (A2)
  group('Loại nước & giá chưa có loại nào, chữ rất lớn', () {
    for (final (d, name, scale) in [
      (Device.se, 'AX5', 53 / 17),
      (Device.se, 'AX4', 47 / 17),
      (Device.iphone15, 'AX5', 53 / 17),
    ]) {
      testWidgets(
          '${d.name} $name: vuốt đọc hết câu hướng dẫn, dòng cuối nằm trên nút "Thêm loại nước"',
          (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.runAsync(() async {
          for (final id in ['d1', 'd2', 'd3']) {
            await team.teamDoc.collection('drinkTypes').doc(id).delete();
          }
        });
        await t.pumpWidget(team.app(const DrinkTypesScreen()));
        await team.settle(t);
        await t.pumpAndSettle();
        expect(team.store.drinkTypes, isEmpty, reason: 'tiền đề: chưa có loại nước nào');
        expect(t.takeException(), isNull, reason: 'câu hướng dẫn tràn khỏi màn hình');
        final text = find.descendant(
            of: find.byType(EmptyHint),
            matching: find.byWidgetPredicate(
                (w) => w is RichText && w.text.toPlainText().startsWith('Chưa có loại nước')));
        expect(text, findsOneWidget);
        Rect shown() {
          final p = t.renderObject<RenderParagraph>(text);
          return MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
        }

        final appBar = t.getRect(find.byType(AppBar));
        expect(shown().top, greaterThanOrEqualTo(appBar.bottom - 0.5),
            reason: 'dòng đầu nằm dưới thanh tiêu đề');
        // Người dùng vuốt lên để đọc tiếp, tới hết.
        final fab = t.getRect(find.byType(FloatingActionButton));
        await t.dragFrom(Offset(d.size.width / 2, (appBar.bottom + fab.top) / 2),
            const Offset(0, -900));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final end = shown();
        expect(end.bottom, lessThanOrEqualTo(fab.top + 0.5),
            reason: 'dòng cuối ${_r(end)} nằm dưới nút "Thêm loại nước" ${_r(fab)}, không đọc '
                'được');
        expect(end.bottom, lessThanOrEqualTo(d.size.height - d.bottom + 0.5));
      }, variant: ios);
    }
  });
}
