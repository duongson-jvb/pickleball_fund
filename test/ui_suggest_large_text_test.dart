// Danh sách gợi ý "Người tạo" (Sửa buổi / Tạo buổi) ở chữ trợ năng rất lớn
// (AX3 x2.353, AX4 x2.765, AX5 x3.118), khi người dùng đã kéo form cho ô lên
// gần đầu màn hình rồi mới chạm ô, bàn phím trượt lên từng khung hình:
// - danh sách luôn cao ít nhất trọn một dòng tên, đọc trọn được một tên;
// - còn chỗ thì không đè lên hàng nút ghim: mở về phía còn đủ một dòng, hay
//   cuộn form vừa đủ khi bàn phím đã lên hẳn; chạm nút "Lưu & tính lại tiền"
//   là lưu, không chọn nhầm tên;
// - chỉ iPhone SE AX5 (ô cao hơn cả phần nhìn thấy) là không chỗ nào vừa:
//   danh sách đè phần ít nhất, nút lưu vẫn bấm được;
// - chạm tên đang thấy là chọn và đóng; chạm ra ngoài là đóng.
// Chữ thường (x1.0, x1.35, x2.0): như cũ, form không tự cuộn thêm.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/suggest_field.dart';

import 'support/harness.dart';

const _creatorLabel = 'Người tạo buổi chơi *';
const _titleLabel = 'Tiêu đề (VD: Thứ 7 sân A)';
const _saveLabel = 'Lưu & tính lại tiền';
const _createLabel = 'Tạo & mở vote';

/// Cỡ chữ trợ năng của iOS (cỡ chữ thân bài / 17pt).
const _ax3 = 40 / 17;
const _ax4 = 47 / 17;
const _ax5 = 53 / 17;

String _size(double scale) => switch (scale) {
      _ax3 => 'AX3',
      _ax4 => 'AX4',
      _ax5 => 'AX5',
      _ => 'x${scale.toStringAsFixed(2)}',
    };

Finder _field(String label) => find.widgetWithText(TextFormField, label);

/// Nút (FilledButton …, kể cả bản .icon) chứa [label].
Finder _button(String label) => find.ancestor(
    of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));

/// Khung danh sách gợi ý đang mở.
Finder get _list =>
    find.ancestor(of: find.byType(ListView), matching: find.byType(Material)).first;

bool _listOpen() => find.byType(ListView).evaluate().isNotEmpty;

/// Danh sách đang mở và đè lên hàng nút ghim.
bool _overBar(WidgetTester t) =>
    _listOpen() && t.getRect(_list).bottom > t.getRect(find.byType(PinnedBar)).top + 0.5;

Finder _tile(String name) =>
    find.descendant(of: find.byType(ListView), matching: find.widgetWithText(ListTile, name));

/// Chiều cao thật một dòng tên của danh sách đang mở.
double _rowHeight(WidgetTester t) => t
    .getSize(find.descendant(of: find.byType(ListView), matching: find.byType(ListTile)).first)
    .height;

/// Tên có cả dòng nằm trọn trong khung danh sách (đọc trọn được).
List<String> _wholeNames(WidgetTester t) {
  final list = t.getRect(_list);
  return [
    for (final e in find
        .descendant(of: find.byType(ListView), matching: find.byType(ListTile))
        .evaluate())
      if (list.top - 0.5 <= t.getRect(find.byElementPredicate((x) => identical(x, e))).top &&
          t.getRect(find.byElementPredicate((x) => identical(x, e))).bottom <= list.bottom + 0.5)
        ((e.widget as ListTile).title! as Text).data!,
  ];
}

/// Người dùng kéo form lên [dy] pt, chậm (không vuốt văng), rồi buông tay.
Future<void> _dragForm(WidgetTester t, double dy) async {
  final g = await t.startGesture(t.getRect(verticalList()).center);
  for (var i = 0; i < 10; i++) {
    await g.moveBy(Offset(0, -dy / 10));
    await t.pump(const Duration(milliseconds: 50));
  }
  await t.pump(const Duration(milliseconds: 300));
  await g.up();
  await t.pumpAndSettle();
}

/// Bàn phím trượt lên từng khung hình như iOS (15 khung × 16 ms); [frame] chạy
/// sau mỗi khung.
Future<void> _slideKeyboardUp(WidgetTester t, Device d, {void Function(int i)? frame}) async {
  final dpr = t.view.devicePixelRatio;
  for (var i = 1; i <= 15; i++) {
    final k = 1 - (1 - i / 15) * (1 - i / 15);
    t.view.viewInsets = FakeViewPadding(bottom: d.keyboard * k * dpr);
    t.view.padding = FakeViewPadding(top: t.view.padding.top, bottom: 0);
    await t.pump(const Duration(milliseconds: 16));
    frame?.call(i);
  }
}

/// Kiểm một khung hình đang có danh sách: không bao giờ thấp hơn một dòng;
/// chỉ đè lên thanh tiêu đề / hàng nút khi ở khung hình đó không phía nào còn
/// đủ một dòng (bàn phím đang trượt, form chưa kịp cuộn).
void _checkFrame(WidgetTester t, Finder field, String when, List<String> problems) {
  if (!_listOpen()) return;
  final list = t.getRect(_list);
  final f = t.getRect(field);
  final row = _rowHeight(t);
  final top = t.getRect(find.byType(AppBar)).bottom;
  final bar = t.getRect(find.byType(PinnedBar)).top;
  if (list.height < row - 0.5) {
    problems.add('$when: danh sách cao ${list.height.toStringAsFixed(1)} < một dòng '
        '${row.toStringAsFixed(1)}');
  }
  final over = list.top < top - 0.5 || list.bottom > bar + 0.5;
  if (over && (f.top - top >= row + 0.5 || bar - f.bottom >= row + 0.5)) {
    problems.add('$when: danh sách $list đè thanh trên / hàng nút ($top..$bar) dù ô $f '
        'còn đủ chỗ một dòng ${row.toStringAsFixed(1)}');
  }
}

void main() {
  setUpAll(loadAppFonts);

  group('Sửa buổi, chữ rất lớn, kéo form rồi chạm Người tạo', () {
    // (máy, cỡ chữ, kéo bao nhiêu, danh sách mở lên trên ô?). Kéo khác nhau cho
    // ô Người tạo nằm ở các chỗ khác nhau gần đầu màn hình: có chỗ vừa sẵn một
    // phía, có chỗ phải cuộn form xuống (mở lên) hay lên (mở xuống).
    for (final (d, scale, drag, up) in [
      (Device.se, _ax3, 60.0, true),
      (Device.se, _ax3, 80.0, true),
      (Device.se, _ax3, 100.0, false),
      (Device.se, _ax3, 140.0, false),
      (Device.se, _ax4, 60.0, true),
      (Device.se, _ax4, 100.0, true),
      (Device.se, _ax4, 160.0, true),
      (Device.se, _ax5, 40.0, true),
      (Device.se, _ax5, 100.0, true),
      (Device.se, _ax5, 150.0, true),
      (Device.iphone15, _ax3, 40.0, false),
      (Device.iphone15, _ax3, 100.0, false),
      (Device.iphone15, _ax4, 60.0, true),
      (Device.iphone15, _ax4, 80.0, false),
      (Device.iphone15, _ax4, 140.0, false),
      (Device.iphone15, _ax5, 60.0, true),
      (Device.iphone15, _ax5, 100.0, true),
      (Device.iphone15, _ax5, 160.0, true),
    ]) {
      // iPhone SE AX5: ô Người tạo cao hơn cả phần nhìn thấy giữa thanh tiêu đề
      // và hàng nút (nút hai dòng): không chỗ nào vừa.
      final noRoom = d == Device.se && scale == _ax5;
      testWidgets(
          '${d.name} ${_size(scale)}, kéo form ${drag.toInt()}pt: thấy trọn một tên, mở '
          '${up ? 'lên' : 'xuống'}, ${noRoom ? 'đè ít nhất, ' : 'không đè hàng nút, '}'
          'chạm nút là lưu', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        final s1 = await team.session(t, 's1');
        expect(s1.createdByName, 'Bình');
        await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
        await team.settle(t);
        await t.pumpAndSettle();
        await _dragForm(t, drag);
        final field = _field(_creatorLabel);
        await t.tap(field);
        await t.pump();
        final problems = <String>[];
        await _slideKeyboardUp(t, d,
            frame: (i) => _checkFrame(t, field, 'khung bàn phím $i', problems));
        await t.pumpAndSettle();
        expect(problems, isEmpty);
        expect(_listOpen(), isTrue, reason: 'danh sách gợi ý đang mở');

        final list = t.getRect(_list);
        final f = t.getRect(field);
        final top = t.getRect(find.byType(AppBar)).bottom;
        final bar = t.getRect(find.byType(PinnedBar)).top;
        final save = _button(_saveLabel);
        final shown = 'danh sách $list, ô $f, thanh tiêu đề tới $top, hàng nút từ $bar';
        expect(_wholeNames(t), contains('Bình'),
            reason: 'không đọc trọn được tên nào ($shown)');
        if (up) {
          expect(list.bottom, lessThanOrEqualTo(f.top + 0.5), reason: 'phải mở lên ($shown)');
        } else {
          expect(list.top, greaterThanOrEqualTo(f.bottom - 0.5),
              reason: 'phải mở xuống ($shown)');
        }
        expect(list.bottom, lessThanOrEqualTo(bar + 0.5),
            reason: 'danh sách đè lên hàng nút ghim ($shown)');
        if (noRoom) {
          // Đè phần ít nhất: mép dưới thanh tiêu đề (chỗ nút quay lại không
          // chạm tới), không đụng hàng nút; danh sách đúng một dòng thật.
          expect(list.top, greaterThan(top - 10), reason: shown);
          expect(list.height, closeTo(_rowHeight(t), 0.5), reason: shown);
        } else {
          expect(list.top, greaterThanOrEqualTo(top - 0.5),
              reason: 'còn chỗ mà danh sách đè lên thanh tiêu đề ($shown)');
        }
        expect(save.hitTestable(), findsOneWidget, reason: 'nút lưu bị danh sách che');

        // Chạm đúng giữa nút lưu đang hiện ngay trên bàn phím: lưu, không chọn tên.
        await t.tapAt(t.getCenter(save));
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.byType(SessionFormScreen), findsNothing, reason: 'lưu xong thì form đóng');
        expect((await team.session(t, 's1')).createdByName, 'Bình');
        expect(t.takeException(), isNull);
        await t.pump(const Duration(seconds: 5));
      }, variant: ios);
    }
  });

  group('Chữ rất lớn: chạm tên đang thấy là chọn và đóng; chạm ra ngoài là đóng', () {
    for (final (d, scale, drag) in [
      (Device.se, _ax3, 100.0),
      (Device.se, _ax4, 100.0),
      (Device.se, _ax5, 150.0),
      (Device.iphone15, _ax5, 100.0),
    ]) {
      Future<FakeTeam> open(WidgetTester t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        final s1 = await team.session(t, 's1');
        await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
        await team.settle(t);
        await t.pumpAndSettle();
        await _dragForm(t, drag);
        await t.tap(_field(_creatorLabel));
        await t.pump();
        await _slideKeyboardUp(t, d);
        await t.pumpAndSettle();
        expect(_wholeNames(t), contains('Bình'));
        return team;
      }

      TextEditingController creator(WidgetTester t) => t
          .widget<EditableText>(
              find.descendant(of: _field(_creatorLabel), matching: find.byType(EditableText)))
          .controller;

      testWidgets('${d.name} ${_size(scale)}: chạm "Bình" đang chọn: đóng, cất bàn phím',
          (t) async {
        await open(t);
        await t.tap(_tile('Bình'));
        await t.pump();
        expect(_listOpen(), isFalse, reason: 'chọn lại người đang chọn cũng phải đóng');
        expect(t.testTextInput.isVisible, isFalse);
        expect(creator(t).text, 'Bình');
        await t.pumpAndSettle();
      }, variant: ios);

      testWidgets('${d.name} ${_size(scale)}: gõ "cư", chạm "Cường": chọn, đóng, lưu đúng',
          (t) async {
        final team = await open(t);
        await t.enterText(_field(_creatorLabel), 'cư');
        await t.pumpAndSettle();
        expect(_wholeNames(t), ['Cường']);
        expect(_button(_saveLabel).hitTestable(), findsOneWidget);
        await t.tap(_tile('Cường'));
        await t.pump();
        expect(_listOpen(), isFalse);
        expect(t.testTextInput.isVisible, isFalse);
        expect(creator(t).text, 'Cường');
        await t.pumpAndSettle();
        await t.tap(_button(_saveLabel));
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect((await team.session(t, 's1')).createdByName, 'Cường');
        await t.pump(const Duration(seconds: 5));
      }, variant: ios);

      testWidgets('${d.name} ${_size(scale)}: chạm ra ngoài (thanh tiêu đề): đóng, giữ tên',
          (t) async {
        await open(t);
        await t.tap(find.text('Sửa buổi chơi'));
        await t.pump();
        expect(_listOpen(), isFalse, reason: 'chạm ra ngoài phải đóng danh sách');
        expect(t.testTextInput.isVisible, isFalse);
        expect(creator(t).text, 'Bình');
        await t.pumpAndSettle();
      }, variant: ios);
    }
  });

  testWidgets(
      'phía còn nhiều chỗ tới bàn phím mà trên hàng nút ghim không đủ một dòng: mở về phía '
      'kia (còn đủ), không đè hàng nút', (t) async {
    useDevice(t, Device.se);
    final c = TextEditingController(text: 'Bình');
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Thử')),
        body: SingleChildScrollView(
          child: Column(
            children: [
              const SizedBox(height: 64),
              SuggestField(
                controller: c,
                options: kPlayerNames,
                decoration: const InputDecoration(labelText: 'Người tạo'),
              ),
              const SizedBox(height: 1200),
            ],
          ),
        ),
        // Hàng nút cao: ô nằm nửa trên vùng trống tới bàn phím (RawAutocomplete
        // tự chọn thì mở xuống) nhưng giữa ô và hàng nút không đủ một dòng.
        bottomNavigationBar: PinnedBar(
          child: SizedBox(
            height: 190,
            child: FilledButton(onPressed: () {}, child: const Text('Lưu')),
          ),
        ),
      ),
    ));
    final field = find.byType(TextFormField);
    await t.tap(field);
    await t.pump();
    await _slideKeyboardUp(t, Device.se);
    await t.pumpAndSettle();
    final f = t.getRect(field);
    final list = t.getRect(_list);
    final bar = t.getRect(find.byType(PinnedBar)).top;
    final top = t.getRect(find.byType(AppBar)).bottom;
    final keyboardTop = Device.se.size.height - Device.se.keyboard;
    final row = _rowHeight(t);
    expect(f.top - Device.se.top, lessThan(keyboardTop - f.bottom),
        reason: 'dưới ô nhiều chỗ hơn tới bàn phím: RawAutocomplete sẽ mở xuống');
    expect(bar - f.bottom, lessThan(row), reason: 'giữa ô và hàng nút không đủ một dòng');
    expect(list.bottom, lessThanOrEqualTo(f.top + 0.5), reason: 'phải mở lên ($list, ô $f)');
    expect(list.top, greaterThanOrEqualTo(top - 0.5), reason: 'đè thanh tiêu đề');
    expect(list.bottom, lessThanOrEqualTo(bar + 0.5), reason: 'đè hàng nút');
    expect(_wholeNames(t), isNotEmpty);
    expect(t.state<ScrollableState>(verticalList()).position.pixels, 0,
        reason: 'phía kia vừa sẵn: không cuộn');
  }, variant: ios);

  testWidgets(
      'Tạo buổi iPhone SE AX5 (nút một dòng), kéo form 140pt: mở lên, không đè nút '
      '"$_createLabel", chạm nút là kiểm form (không chọn tên)', (t) async {
    useDevice(t, Device.se, textScale: _ax5);
    final team = await FakeTeam.create(t);
    final before = team.store.sessions.length;
    await t.pumpWidget(team.app(const SessionFormScreen()));
    await team.settle(t);
    await t.pumpAndSettle();
    await _dragForm(t, 140);
    final field = _field(_creatorLabel);
    await t.tap(field);
    await t.pump();
    final problems = <String>[];
    await _slideKeyboardUp(t, Device.se,
        frame: (i) => _checkFrame(t, field, 'khung bàn phím $i', problems));
    await t.pumpAndSettle();
    expect(problems, isEmpty);
    final list = t.getRect(_list);
    final f = t.getRect(field);
    expect(list.bottom, lessThanOrEqualTo(f.top + 0.5), reason: 'mở lên');
    expect(list.top, greaterThanOrEqualTo(t.getRect(find.byType(AppBar)).bottom - 0.5));
    expect(_wholeNames(t), isNotEmpty);
    final create = _button(_createLabel);
    expect(create.hitTestable(), findsOneWidget);
    await t.tapAt(t.getCenter(create));
    await t.pump();
    await team.settle(t);
    await t.pumpAndSettle();
    // Người tạo còn trống: nút báo thiếu, không lấy nhầm tên ở dòng gợi ý.
    expect(find.text('Nhập người tạo buổi chơi'), findsOneWidget);
    expect(team.store.sessions.length, before);
    expect(find.byType(SessionFormScreen), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  }, variant: ios);

  group('Sửa Tiêu đề rồi bấm phím Tiếp sang Người tạo (bàn phím mở sẵn), mọi cỡ chữ', () {
    for (final d in [Device.se, Device.iphone15]) {
      for (final scale in [1.0, 1.35, 1.65, 2.0, _ax3, _ax4, _ax5]) {
        testWidgets('${d.name} ${_size(scale)}: từng khung hình không đè nút lưu; thấy trọn '
            'một tên', (t) async {
          useDevice(t, d, textScale: scale);
          final team = await FakeTeam.create(t);
          final s1 = await team.session(t, 's1');
          await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
          await team.settle(t);
          await t.pumpAndSettle();
          await t.tap(_field(_titleLabel));
          await t.pump();
          await setKeyboard(t, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(_field(_titleLabel), 'Tối thứ 5');
          await t.pump();
          await t.testTextInput.receiveAction(TextInputAction.next);
          final save = _button(_saveLabel);
          final field = _field(_creatorLabel);
          final problems = <String>[];
          for (var ms = 16; ms <= 400; ms += 16) {
            await t.pump(const Duration(milliseconds: 16));
            _checkFrame(t, field, '+${ms}ms', problems);
            if (_overBar(t)) problems.add('+${ms}ms: danh sách đè lên hàng nút ghim');
            if (save.hitTestable().evaluate().isEmpty) problems.add('+${ms}ms: nút lưu bị che');
          }
          await t.pumpAndSettle();
          expect(problems, isEmpty);
          expect(_wholeNames(t), contains('Bình'), reason: 'không đọc trọn được tên nào');
          expect(t.takeException(), isNull);
          await t.pump(const Duration(seconds: 2));
        }, variant: ios);
      }
    }
  });

  group('Chữ thường / x2.0, kéo form rồi chạm Người tạo: như cũ, form không tự cuộn', () {
    for (final (d, scale, drag) in [
      (Device.se, 1.0, 80.0),
      (Device.se, 1.35, 100.0),
      (Device.se, 2.0, 60.0),
      (Device.se, 2.0, 80.0),
      (Device.se, 2.0, 120.0),
      (Device.iphone15, 1.0, 120.0),
      (Device.iphone15, 2.0, 100.0),
    ]) {
      testWidgets('${d.name} x$scale, kéo ${drag.toInt()}pt: không cuộn, không đè hàng nút, '
          'thấy trọn một tên', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        final s1 = await team.session(t, 's1');
        await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
        await team.settle(t);
        await t.pumpAndSettle();
        await _dragForm(t, drag);
        final position = t.state<ScrollableState>(verticalList()).position;
        final placed = position.pixels;
        final field = _field(_creatorLabel);
        await t.tap(field);
        await t.pump();
        final problems = <String>[];
        await _slideKeyboardUp(t, d, frame: (i) {
          _checkFrame(t, field, 'khung bàn phím $i', problems);
          if (_overBar(t)) problems.add('khung bàn phím $i: danh sách đè lên hàng nút ghim');
        });
        await t.pumpAndSettle();
        expect(problems, isEmpty);
        expect(position.pixels, placed, reason: 'chữ thường: form không được tự cuộn');
        final list = t.getRect(_list);
        expect(list.bottom, lessThanOrEqualTo(t.getRect(find.byType(PinnedBar)).top + 0.5));
        expect(list.top, greaterThanOrEqualTo(t.getRect(find.byType(AppBar)).bottom - 0.5));
        expect(_wholeNames(t), isNotEmpty, reason: 'không đọc trọn được tên nào');
        expect(_button(_saveLabel).hitTestable(), findsOneWidget);
        await t.pump(const Duration(seconds: 2));
      }, variant: ios);
    }
  });

  group('Chữ rất lớn: ô Người tạo ở mọi chỗ gần đầu màn hình (cuộn form tới từng chỗ)', () {
    for (final d in [Device.se, Device.iphone15]) {
      for (final scale in [_ax3, _ax4, _ax5]) {
        final noRoom = d == Device.se && scale == _ax5;
        testWidgets('${d.name} ${_size(scale)}', (t) async {
          useDevice(t, d, textScale: scale);
          final team = await FakeTeam.create(t);
          final s1 = await team.session(t, 's1');
          await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
          await team.settle(t);
          await t.pumpAndSettle();
          final field = _field(_creatorLabel);
          final position = t.state<ScrollableState>(verticalList()).position;
          final view = t.getRect(verticalList());
          final problems = <String>[];
          var tried = 0;
          for (var y = view.top + 12; y <= view.top + 140; y += 16) {
            // Bàn phím cất, không ô nào có con trỏ: đặt đỉnh ô ở y.
            final target = position.pixels + t.getRect(field).top - y;
            if (target < 0 || target > position.maxScrollExtent) continue;
            position.jumpTo(target);
            await t.pumpAndSettle();
            tried++;
            await t.tap(field);
            await t.pump();
            await _slideKeyboardUp(t, d,
                frame: (i) => _checkFrame(t, field, 'y=$y khung $i', problems));
            await t.pumpAndSettle();
            final list = t.getRect(_list);
            final f = t.getRect(field);
            final top = t.getRect(find.byType(AppBar)).bottom;
            final bar = t.getRect(find.byType(PinnedBar)).top;
            final at = 'y=$y: danh sách $list, ô $f';
            if (_wholeNames(t).isEmpty) problems.add('$at: không đọc trọn tên nào');
            if (list.overlaps(f.deflate(0.5))) problems.add('$at: đè lên ô');
            if (list.bottom > bar + 0.5) problems.add('$at: đè lên hàng nút ($bar)');
            if (list.top < top - (noRoom ? 10 : 0.5)) problems.add('$at: đè thanh tiêu đề ($top)');
            if (_button(_saveLabel).hitTestable().evaluate().isEmpty) {
              problems.add('$at: nút lưu bị che');
            }
            await t.testTextInput.receiveAction(TextInputAction.done);
            await t.pump();
            await setKeyboard(t, 0);
            await t.pumpAndSettle();
          }
          expect(tried, greaterThan(3), reason: 'phải thử được nhiều chỗ');
          expect(problems, isEmpty);
          expect(t.takeException(), isNull);
        }, variant: ios);
      }
    }
  });
}
