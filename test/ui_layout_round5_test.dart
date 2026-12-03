// Bố cục và bàn phím trên iPhone, các lỗi còn lại sau vòng 4:
// - Form buổi chơi: gõ Ghi chú, cất bàn phím, chạm Ghi chú gõ tiếp (không cuộn)
//   nhiều lần: ô vẫn nằm sát nút ghim, chỗ trống giữ lại sau khi cất không lớn
//   dần qua từng lần.
// - Danh sách gợi ý Người tạo dừng trên nút "Lưu & tính lại tiền" ghim dưới đáy:
//   chạm nút là lưu, không chọn nhầm tên nằm đè lên nút.
// - Nộp quỹ "Tất cả (chia đều)": gõ Số tiền thì câu "mỗi người …" phía trên
//   không làm ô tụt xuống, dòng gợi ý không khuất sau nút ghim (chữ lớn).
// - Đổi sang tab Tổng quan / Cài đặt: nút nổi của tab cũ thôi nhận chạm ngay.
// - Câu hướng dẫn khi danh sách trống: chữ rất lớn vẫn cuộn đọc hết, dòng cuối
//   không nằm dưới nút nổi.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/screens/expenses/expense_form_screen.dart';
import 'package:pickleball_fund/screens/expenses/expenses_screen.dart';
import 'package:pickleball_fund/screens/fund/deposit_screen.dart';
import 'package:pickleball_fund/screens/home_screen.dart';
import 'package:pickleball_fund/screens/players/players_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/screens/sessions/sessions_screen.dart';
import 'package:pickleball_fund/screens/settings/zalo_bot_screen.dart';
import 'package:pickleball_fund/widgets/common.dart';

import 'support/harness.dart';

const _creatorLabel = 'Người tạo buổi chơi *';
const _titleLabel = 'Tiêu đề (VD: Thứ 7 sân A)';
const _saveLabel = 'Lưu & tính lại tiền';

Finder _field(String label) => find.widgetWithText(TextFormField, label);

/// Nút (FilledButton / OutlinedButton / TextButton, kể cả bản .icon) chứa [label].
Finder _button(String label) => find.ancestor(
    of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));

/// Màn trước form (để lưu xong form đóng về đây, như trong app).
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

/// Bàn phím trượt từ [from] tới [to] pt, mỗi khung hình một cỡ như iOS:
/// [frames] khung hình cách nhau [ms] (60 Hz: 15 × 16 ms; 120 Hz: 30 × 8 ms).
Future<void> _slideKeyboard(WidgetTester t, Device d, double from, double to,
    {int frames = 15, int ms = 16}) async {
  final dpr = t.view.devicePixelRatio;
  for (var i = 1; i <= frames; i++) {
    final k = 1 - (1 - i / frames) * (1 - i / frames);
    final h = from + (to - from) * k;
    t.view.viewInsets = FakeViewPadding(bottom: h * dpr);
    t.view.padding =
        FakeViewPadding(top: t.view.padding.top, bottom: h > 0 ? 0 : d.bottom * dpr);
    await t.pump(Duration(milliseconds: ms));
  }
}

/// Chỗ trống giữ chỗ ở cuối form ([KeepScrollExtentOnGrow.end]) đang cao bao nhiêu.
double _growSpace(WidgetTester t) => t.getSize(find.byWidget(KeepScrollExtentOnGrow.end)).height;

/// Gõ thêm [text] vào ô đang có con trỏ, từng chữ một như người dùng.
Future<void> _typeSlowly(WidgetTester t, TextEditingController c, String text) async {
  for (final ch in text.split('')) {
    t.testTextInput.updateEditingValue(TextEditingValue(
        text: c.text + ch, selection: TextSelection.collapsed(offset: c.text.length + 1)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

/// Cho thời gian trôi [ms] như máy thật 60 Hz: mỗi 16 ms một khung hình.
Future<void> _advance(WidgetTester t, int ms) async {
  var left = ms;
  while (left > 0) {
    final step = left >= 16 ? 16 : left;
    await t.pump(Duration(milliseconds: step));
    left -= step;
  }
}

Finder _tab(String label) =>
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

void main() {
  setUpAll(loadAppFonts);

  group('Form buổi chơi: gõ Ghi chú rồi cất bàn phím nhiều lần, không cuộn', () {
    for (final (name, d, scale, frames, ms, viaDone, edit) in [
      ('iPhone SE 60 Hz, phím Xong, Sửa buổi', Device.se, 1.0, 15, 16, true, true),
      ('iPhone SE 60 Hz, chạm "Ảnh đặt sân", Sửa buổi', Device.se, 1.0, 15, 16, false, true),
      ('iPhone 15 60 Hz, chạm "Ảnh đặt sân", Sửa buổi', Device.iphone15, 1.0, 15, 16, false, true),
      ('iPhone 15 120 Hz, phím Xong, Tạo buổi', Device.iphone15, 1.0, 30, 8, true, false),
      ('iPhone SE chữ x1.35 60 Hz, phím Xong, Tạo buổi', Device.se, 1.35, 15, 16, true, false),
    ]) {
      testWidgets(
          '$name: lần nào Ghi chú cũng sát nút ghim (cách 16pt), chỗ trống sau khi cất '
          'không lớn dần', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        if (edit) {
          final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
          await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
          await team.settle(t);
        } else {
          await t.pumpWidget(team.app(_opener(const SessionFormScreen())));
          await team.settle(t);
          await t.tap(find.text('Mở'));
        }
        await t.pumpAndSettle();
        // Người dùng tự kéo form lên tới cuối (không phải cuộn tự động).
        await t.drag(verticalList(), const Offset(0, -1500));
        await t.pumpAndSettle();
        final p = t.state<ScrollableState>(verticalList()).position;
        expect(p.pixels, closeTo(p.maxScrollExtent, 0.5), reason: 'đã ở cuối form');
        expect(_growSpace(t), 0);

        final note = _field('Ghi chú');
        final gaps = <double>[];
        final kept = <double>[];
        for (var round = 1; round <= 4; round++) {
          await t.tap(note);
          await t.pump();
          await _slideKeyboard(t, d, 0, d.keyboard, frames: frames, ms: ms);
          await t.pumpAndSettle();
          await _typeSlowly(t, t.widget<TextFormField>(note).controller!, ' l$round');
          await t.pumpAndSettle();
          gaps.add(t.getRect(find.byType(PinnedBar)).top - t.getRect(note).bottom);
          if (viaDone) {
            await t.testTextInput.receiveAction(TextInputAction.done);
          } else {
            await t.tapAt(t.getRect(find.text('Ảnh đặt sân')).centerLeft + const Offset(4, 0));
          }
          await t.pump();
          expect(t.testTextInput.isVisible, isFalse, reason: 'lần $round: bàn phím đã cất');
          await _slideKeyboard(t, d, d.keyboard, 0, frames: frames, ms: ms);
          await t.pumpAndSettle();
          kept.add(_growSpace(t));
        }
        final shown = 'khoảng dưới Ghi chú: ${gaps.map((g) => g.toStringAsFixed(1)).toList()}, '
            'chỗ trống sau khi cất: ${kept.map((k) => k.toStringAsFixed(1)).toList()}';
        for (var i = 0; i < gaps.length; i++) {
          expect(gaps[i], closeTo(16, 1),
              reason: 'lần ${i + 1}: form trôi lên, dải trống dưới Ghi chú lớn dần ($shown)');
          expect(kept[i], closeTo(kept.first, 1),
              reason: 'lần ${i + 1}: chỗ trống sau khi cất bàn phím lớn dần ($shown)');
        }
        expect(t.getRect(note).bottom, lessThanOrEqualTo(t.getRect(verticalList()).bottom + 0.5));
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'ô cuối bất kỳ có scrollPadding lớn (iPhone SE 60 Hz): gõ rồi cất bàn phím 5 lần, ô '
        'không trôi lên khỏi nút ghim', (t) async {
      useDevice(t, Device.se);
      final c = TextEditingController();
      addTearDown(c.dispose);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KeepScrollExtentOnGrow(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < 12; i++) SizedBox(height: 56, child: Text('Mục $i')),
                  TextField(
                    controller: c,
                    maxLines: 2,
                    textInputAction: TextInputAction.done,
                    scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
                    decoration: const InputDecoration(labelText: 'Ghi chú'),
                  ),
                  KeepScrollExtentOnGrow.end,
                ],
              ),
            ),
          ),
          bottomNavigationBar: PinnedBar(
            child: SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: FilledButton(onPressed: () {}, child: const Text('Lưu')),
            ),
          ),
        ),
      ));
      await t.drag(verticalList(), const Offset(0, -1500));
      await t.pumpAndSettle();
      final gaps = <double>[];
      for (var round = 1; round <= 5; round++) {
        await t.tap(find.byType(TextField));
        await t.pump();
        await _slideKeyboard(t, Device.se, 0, Device.se.keyboard);
        await t.pumpAndSettle();
        await _typeSlowly(t, c, ' l$round');
        await t.pumpAndSettle();
        gaps.add(t.getRect(verticalList()).bottom - t.getRect(find.byType(TextField)).bottom);
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pump();
        await _slideKeyboard(t, Device.se, Device.se.keyboard, 0);
        await t.pumpAndSettle();
      }
      for (var i = 0; i < gaps.length; i++) {
        expect(gaps[i], closeTo(16, 1),
            reason: 'lần ${i + 1}: ${gaps.map((g) => g.toStringAsFixed(1)).toList()}');
      }
    }, variant: ios);
  });

  group('Sửa buổi: danh sách gợi ý Người tạo không đè lên nút "$_saveLabel"', () {
    for (final d in [Device.se, Device.iphone15]) {
      for (final scale in [1.0, 1.35]) {
        for (final viaNext in [false, true]) {
          final how = viaNext ? 'sửa Tiêu đề rồi bấm phím Tiếp' : 'chạm ô Người tạo';
          testWidgets(
              '${d.name} chữ x$scale, $how: danh sách dừng trên nút ghim, chạm nút là lưu, '
              'người tạo vẫn là "Bình"', (t) async {
            useDevice(t, d, textScale: scale);
            final team = await FakeTeam.create(t);
            final s1 = await team.session(t, 's1');
            expect(s1.createdByName, 'Bình');
            await t.pumpWidget(team.app(_opener(SessionFormScreen(session: s1))));
            await team.settle(t);
            await t.tap(find.text('Mở'));
            await t.pumpAndSettle();
            final save = _button(_saveLabel);
            if (viaNext) {
              await t.tap(_field(_titleLabel));
              await t.pump();
              await _slideKeyboard(t, d, 0, d.keyboard);
              await t.pumpAndSettle();
              await t.enterText(_field(_titleLabel), 'Tối thứ 5 sân Mỹ Đình');
              await t.pump();
              expect(save.hitTestable(), findsOneWidget);
              // Phím Return của Tiêu đề là Tiếp: con trỏ sang Người tạo, danh sách mở.
              await t.testTextInput.receiveAction(TextInputAction.next);
              await t.pump();
              expect(find.byType(ListView), findsOneWidget, reason: 'danh sách gợi ý đã mở');
              expect(save.hitTestable(), findsOneWidget,
                  reason: 'ngay khung hình sau phím Tiếp, nút ghim bị danh sách che');
              await t.pumpAndSettle();
            } else {
              await t.tap(_field(_creatorLabel));
              await t.pump();
              // Danh sách mở trước, bàn phím trượt lên sau: khung hình nào danh
              // sách cũng phải dừng trên hàng nút (hàng nút đi lên theo bàn phím).
              final dpr = t.view.devicePixelRatio;
              for (var i = 1; i <= 15; i++) {
                final k = 1 - (1 - i / 15) * (1 - i / 15);
                t.view.viewInsets = FakeViewPadding(bottom: d.keyboard * k * dpr);
                t.view.padding = FakeViewPadding(top: t.view.padding.top, bottom: 0);
                await t.pump(const Duration(milliseconds: 16));
                expect(t.getRect(find.byType(ListView)).bottom,
                    lessThanOrEqualTo(t.getRect(find.byType(PinnedBar)).top + 0.5),
                    reason: 'khung hình $i của bàn phím: danh sách đè lên hàng nút ghim');
              }
              await t.pumpAndSettle();
            }
            expect(find.byType(ListView), findsOneWidget, reason: 'danh sách gợi ý đang mở');
            final list = t.getRect(find.byType(ListView));
            final bar = t.getRect(find.byType(PinnedBar));
            final button = t.getRect(save);
            expect(list.bottom, lessThanOrEqualTo(bar.top + 0.5),
                reason: 'danh sách $list chui xuống hàng nút ghim $bar');
            expect(list.bottom, lessThanOrEqualTo(button.top + 0.5),
                reason: 'danh sách $list che nút $button');
            expect(save.hitTestable(), findsOneWidget, reason: 'nút ghim bị danh sách che');
            var whole = 0;
            for (final e in find
                .descendant(of: find.byType(ListView), matching: find.byType(ListTile))
                .evaluate()) {
              final r = t.getRect(find.byElementPredicate((x) => identical(x, e)));
              if (r.top >= list.top - 0.5 && r.bottom <= list.bottom + 0.5) whole++;
            }
            expect(whole, greaterThanOrEqualTo(1), reason: 'không thấy trọn tên nào');
            // Chạm đúng chỗ nút đang hiện ngay trên bàn phím.
            await t.tapAt(t.getCenter(save));
            await t.pump();
            await team.settle(t);
            await t.pumpAndSettle();
            final after = await team.session(t, 's1');
            expect(after.createdByName, 'Bình', reason: 'chạm nút Lưu mà chọn nhầm tên');
            if (viaNext) expect(after.title, 'Tối thứ 5 sân Mỹ Đình', reason: 'chưa lưu');
            expect(find.byType(SessionFormScreen), findsNothing, reason: 'lưu xong thì form đóng');
            expect(t.takeException(), isNull);
            await t.pump(const Duration(seconds: 5));
          }, variant: ios);
        }
      }
    }
  });

  group('Nộp quỹ "Tất cả (chia đều)": gõ Số tiền ở chữ lớn', () {
    for (final (d, scale, keyboard) in [
      (Device.se, 1.65, 260.0),
      (Device.se, 1.65, 216.0),
      (Device.se, 2.0, 260.0),
      (Device.se, 2.0, 216.0),
      (Device.se, 2.35, 260.0),
      (Device.se, 2.35, 216.0),
      (Device.iphone15, 2.0, 336.0),
      (Device.iphone15, 2.35, 336.0),
      (Device.iphone15, 2.35, 291.0),
    ]) {
      testWidgets(
          '${d.name} chữ x$scale, bàn phím ${keyboard.toInt()}pt: câu "mỗi người …" hiện ra không '
          'làm ô Số tiền tụt xuống, dòng gợi ý không khuất sau nút ghim', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(_opener(const DepositScreen())));
        await team.settle(t);
        await t.tap(find.text('Mở'));
        await t.pumpAndSettle();
        await t.tap(find.text('Tất cả (chia đều)'));
        await t.pumpAndSettle();
        final amount = find.widgetWithText(TextField, 'Số tiền');
        await t.tap(amount);
        await t.pump();
        await _slideKeyboard(t, d, 0, keyboard);
        await t.pumpAndSettle();
        final hint =
            find.descendant(of: find.byType(AmountField), matching: find.text(AmountField.hint));
        double hidden() => t.getRect(hint).bottom - t.getRect(verticalList()).bottom;
        expect(hidden(), lessThanOrEqualTo(0.5), reason: 'vừa chạm ô: thấy trọn dòng gợi ý');
        final top = t.getRect(find.byType(AmountField)).top;
        for (final typed in ['5', '50', '50k', '500k', '1tr']) {
          await t.enterText(amount, typed);
          await t.pumpAndSettle();
          expect(hidden(), lessThanOrEqualTo(0.5),
              reason: 'gõ "$typed": dòng "${AmountField.hint}" khuất '
                  '${hidden().toStringAsFixed(1)}pt sau nút "Cập nhật quỹ"');
          expect(t.getRect(find.byType(AmountField)).top, closeTo(top, 0.5),
              reason: 'gõ "$typed": ô Số tiền tụt xuống dưới ngón tay');
        }
        // 1.000.000đ chia 9 người đang hoạt động.
        expect(find.text('Số tiền sẽ chia đều cho 9 người đang hoạt động: mỗi người 111.111đ.'),
            findsOneWidget);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  group('Đổi sang tab Tổng quan / Cài đặt: nút nổi của tab cũ thôi nhận chạm ngay', () {
    /// Màn chính ở tab [tab]; trả về chỗ nút nổi của tab đó.
    Future<Rect> openTab(WidgetTester t, Device d, String tab, {bool admin = true}) async {
      useDevice(t, d);
      final team = await FakeTeam.create(t, admin: admin);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      await t.tap(_tab(tab));
      await t.pumpAndSettle();
      return t.getRect(find.byType(FloatingActionButton).hitTestable());
    }

    /// Chạm thật vào nhãn tab [tab] (giữ ngón 70 ms): tab đổi lúc nhấc ngón.
    Future<void> tapTab(WidgetTester t, String tab) async {
      final g = await t.startGesture(t.getCenter(_tab(tab)));
      await _advance(t, 70);
      await g.up();
    }

    for (final (d, from, to) in [
      (Device.se, 'Buổi chơi', 'Tổng quan'),
      (Device.se, 'Chi phí', 'Cài đặt'),
      (Device.iphone15, 'Buổi chơi', 'Tổng quan'),
      (Device.iphone15, 'Chi phí', 'Cài đặt'),
    ]) {
      testWidgets('${d.name}, $from → $to: không khung hình nào còn nút nổi nhận chạm', (t) async {
        await openTab(t, d, from);
        await tapTab(t, to);
        final hits = <int>[];
        for (var ms = 16; ms <= 320; ms += 16) {
          await t.pump(const Duration(milliseconds: 16));
          if (find.byType(FloatingActionButton).hitTestable().evaluate().isNotEmpty) hits.add(ms);
        }
        await t.pumpAndSettle();
        expect(hits, isEmpty,
            reason: 'đã sang $to mà nút nổi của $from còn nhận chạm ở +${hits}ms');
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final (down, hold) in [(40, 60), (80, 80), (120, 60), (160, 50)]) {
      testWidgets(
          'iPhone SE, Buổi chơi → Tổng quan, chạm chỗ nút cũ sau ${down}ms (giữ ${hold}ms): '
          'không mở form tạo buổi', (t) async {
        final fab = await openTab(t, Device.se, 'Buổi chơi');
        await tapTab(t, 'Tổng quan');
        await _advance(t, down);
        final g = await t.startGesture(fab.center);
        await _advance(t, hold);
        await g.up();
        await t.pumpAndSettle();
        expect(find.byType(SessionFormScreen), findsNothing,
            reason: 'đang ở Tổng quan mà chạm lại mở "Tạo buổi / vote"');
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('iPhone SE máy chưa mở khoá, Buổi chơi → Tổng quan, chạm chỗ nút cũ sau 80ms: '
        'không hiện hộp nhập mã quản trị', (t) async {
      final fab = await openTab(t, Device.se, 'Buổi chơi', admin: false);
      await tapTab(t, 'Tổng quan');
      await _advance(t, 80);
      final g = await t.startGesture(fab.center);
      await _advance(t, 80);
      await g.up();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    }, variant: ios);

    for (final (down, hold) in [(60, 80), (100, 60), (140, 80)]) {
      testWidgets('iPhone SE, Chi phí → Cài đặt, chạm chỗ nút cũ sau ${down}ms (giữ ${hold}ms): '
          'mở đúng dòng Zalo Bot nằm dưới, không mở form chi phí', (t) async {
        final fab = await openTab(t, Device.se, 'Chi phí');
        await tapTab(t, 'Cài đặt');
        await _advance(t, down);
        final g = await t.startGesture(fab.center);
        await _advance(t, hold);
        await g.up();
        await t.pumpAndSettle();
        expect(find.byType(ExpenseFormScreen), findsNothing,
            reason: 'đang ở Cài đặt mà chạm lại mở "Thêm chi phí"');
        expect(find.byType(ZaloBotScreen), findsOneWidget, reason: 'chạm dòng Zalo Bot không mở');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final (from, to, down) in [
      ('Chi phí', 'Cài đặt', 60),
      ('Chi phí', 'Cài đặt', 150),
      ('Buổi chơi', 'Tổng quan', 150),
    ]) {
      testWidgets('iPhone SE, $from → $to, vuốt lên từ chỗ nút cũ sau ${down}ms: trang cuộn',
          (t) async {
        final fab = await openTab(t, Device.se, from);
        await tapTab(t, to);
        await _advance(t, down);
        final g = await t.startGesture(fab.center);
        for (var i = 0; i < 10; i++) {
          await g.moveBy(const Offset(0, -15));
          await t.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await t.pumpAndSettle();
        final page = find.descendant(
            of: find.byType(IndexedStack),
            matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down));
        expect(t.state<ScrollableState>(page.first).position.pixels, greaterThan(0),
            reason: 'vuốt mà trang không cuộn');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  group('Câu hướng dẫn khi danh sách trống, chữ trợ năng rất lớn', () {
    // iOS: hệ số chữ = cỡ chữ "body" của hạng chữ / 17.
    const sizes = [('AX4', 47 / 17), ('AX5', 53 / 17)];

    /// Tab đang mở có câu hướng dẫn [start]…: không tràn; vuốt hết xuống thì
    /// dòng cuối nằm trên nút nổi và trên thanh tab.
    Future<void> expectReadable(WidgetTester t, Type screen, String start) async {
      expect(t.takeException(), isNull, reason: 'câu hướng dẫn tràn khỏi màn hình');
      final hint = find.descendant(of: find.byType(screen), matching: find.byType(EmptyHint));
      expect(hint, findsOneWidget);
      final text = find.descendant(
          of: hint,
          matching: find.byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().startsWith(start)));
      expect(text, findsOneWidget);
      final nav = t.getRect(find.byType(NavigationBar));
      final appBar =
          t.getRect(find.descendant(of: find.byType(screen), matching: find.byType(AppBar)));
      // Người dùng vuốt lên để đọc tiếp.
      await t.dragFrom(Offset(nav.center.dx, (appBar.bottom + nav.top) / 2), const Offset(0, -900));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final p = t.renderObject<RenderParagraph>(text);
      final rect = MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
      final fab = t.getRect(find.byType(FloatingActionButton));
      expect(rect.bottom, lessThanOrEqualTo(nav.top + 0.5),
          reason: 'dòng cuối $rect nằm dưới thanh tab (${nav.top}), không đọc được');
      expect(rect.bottom, lessThanOrEqualTo(fab.top + 0.5),
          reason: 'dòng cuối $rect nằm dưới nút nổi $fab');
    }

    Future<FakeTeam> openHome(WidgetTester t, Device d, double scale) async {
      useDevice(t, d, textScale: scale);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      return team;
    }

    for (final d in [Device.se, Device.iphone15]) {
      for (final (name, scale) in sizes) {
        testWidgets('${d.name} $name, tab Chi phí chưa có chi phí: đọc hết câu hướng dẫn',
            (t) async {
          final team = await openHome(t, d, scale);
          expect(team.store.expenses, isEmpty);
          await t.tap(_tab('Chi phí'));
          await t.pumpAndSettle();
          await expectReadable(t, ExpensesScreen, 'Chưa có chi phí');
        }, variant: ios);
      }
    }

    testWidgets('iPhone SE AX5, tab Buổi chơi chưa có buổi: đọc hết câu hướng dẫn', (t) async {
      final team = await openHome(t, Device.se, 53 / 17);
      await t.runAsync(() async {
        for (final id in ['s0', 's1', 's2']) {
          await team.teamDoc.collection('sessions').doc(id).delete();
        }
      });
      await team.settle(t);
      expect(team.store.sessions, isEmpty);
      await t.tap(_tab('Buổi chơi'));
      await t.pumpAndSettle();
      await expectReadable(t, SessionsScreen, 'Chưa có buổi chơi');
    }, variant: ios);

    testWidgets('iPhone SE AX5, tab Người chơi chưa có ai: đọc hết câu hướng dẫn', (t) async {
      final team = await openHome(t, Device.se, 53 / 17);
      await t.runAsync(() async {
        for (var i = 0; i < kPlayerNames.length; i++) {
          await team.teamDoc.collection('players').doc('p$i').delete();
        }
      });
      await team.settle(t);
      expect(team.store.players, isEmpty);
      await t.tap(_tab('Người chơi'));
      await t.pumpAndSettle();
      await expectReadable(t, PlayersScreen, 'Chưa có người chơi');
    }, variant: ios);

    testWidgets('chữ thường: câu hướng dẫn không cuộn, nằm giữa như cũ; trong danh sách thì '
        'vẫn là một dòng của danh sách', (t) async {
      useDevice(t, Device.se);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('Trống')),
          body: const EmptyHint('Chưa có gì'),
        ),
      ));
      final body = t.getRect(find.byType(EmptyHint));
      expect(t.getRect(find.byType(Icon)).center.dy, lessThan(body.center.dy));
      expect(t.getRect(find.text('Chưa có gì')).center.dy, greaterThan(body.center.dy));
      final scroll = find.descendant(of: find.byType(EmptyHint), matching: find.byType(Scrollable));
      if (scroll.evaluate().isNotEmpty) {
        expect(t.state<ScrollableState>(scroll).position.maxScrollExtent, 0,
            reason: 'câu ngắn mà vẫn cuộn được');
      }

      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(children: const [Text('Lịch sử'), EmptyHint('Chưa có giao dịch')]),
        ),
      ));
      expect(t.takeException(), isNull);
      expect(find.descendant(of: find.byType(EmptyHint), matching: find.byType(Scrollable)),
          findsNothing, reason: 'trong danh sách thì không cần cuộn riêng');
      expect(t.getRect(find.byType(EmptyHint)).top,
          closeTo(t.getRect(find.text('Lịch sử')).bottom, 0.5));
    }, variant: ios);
  });
}
