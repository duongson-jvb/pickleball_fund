// Bàn phím và danh sách gợi ý trên iPhone: chạm ra ngoài là cất bàn phím,
// chọn một mục (kể cả mục đang chọn) là đóng danh sách. Chạy giả lập iOS vì
// Flutter chỉ cố ý KHÔNG cất bàn phím trên điện thoại (web thì có).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/suggest_field.dart';

import 'support/harness.dart' show Device, loadAppFonts, setKeyboard, useDevice;

Widget _app(Widget body, {bool withAppActions = true}) => MaterialApp(
      actions: withAppActions ? appActions() : null,
      home: Scaffold(body: SafeArea(child: body)),
    );

bool _hasFocus(WidgetTester t, Key key) =>
    t.widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText)))
        .focusNode
        .hasFocus;

void main() {
  // Giả lập iPhone (Flutter tự đặt rồi trả lại nền tảng cho mỗi test).
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  Widget form({required VoidCallback onSave}) => Column(
        children: [
          const TextField(key: Key('a')),
          const TextField(key: Key('b'), keyboardType: TextInputType.number),
          ElevatedButton(onPressed: onSave, child: const Text('Lưu')),
          const Expanded(child: SizedBox.expand(key: Key('trong'))),
        ],
      );

  group('chạm ra ngoài ô nhập', () {
    testWidgets('đối chứng: iOS mặc định KHÔNG cất bàn phím', (t) async {
      await t.pumpWidget(_app(form(onSave: () {}), withAppActions: false));
      await t.tap(find.byKey(const Key('a')));
      await t.pump();
      await t.tapAt(t.getCenter(find.byKey(const Key('trong'))));
      await t.pump();
      expect(_hasFocus(t, const Key('a')), isTrue, reason: 'đây là lỗi người dùng gặp');
    }, variant: ios);

    testWidgets('chạm khoảng trống: cất bàn phím', (t) async {
      await t.pumpWidget(_app(form(onSave: () {})));
      await t.tap(find.byKey(const Key('a')));
      await t.pump();
      expect(_hasFocus(t, const Key('a')), isTrue);
      await t.tapAt(t.getCenter(find.byKey(const Key('trong'))));
      await t.pump();
      expect(_hasFocus(t, const Key('a')), isFalse);
      expect(t.testTextInput.isVisible, isFalse);
    }, variant: ios);

    testWidgets('chạm nút: cất bàn phím VÀ nút vẫn chạy', (t) async {
      var saved = 0;
      await t.pumpWidget(_app(form(onSave: () => saved++)));
      await t.tap(find.byKey(const Key('b')));
      await t.pump();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(_hasFocus(t, const Key('b')), isFalse);
      expect(saved, 1);
    }, variant: ios);

    testWidgets('chạm sang ô khác: ô đó nhận con trỏ, bàn phím không bị cất', (t) async {
      await t.pumpWidget(_app(form(onSave: () {})));
      await t.tap(find.byKey(const Key('a')));
      await t.pump();
      await t.tap(find.byKey(const Key('b')));
      await t.pump();
      expect(_hasFocus(t, const Key('b')), isTrue);
      expect(t.testTextInput.isVisible, isTrue);
    }, variant: ios);

    testWidgets('ô nhập trong hộp thoại cũng cất được bàn phím', (t) async {
      await t.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(
              title: Text('Số khách', key: Key('tieu-de')),
              content: TextField(key: Key('khach'), autofocus: true),
            ),
          ),
          child: const Text('Mở'),
        ),
      )));
      await t.tap(find.text('Mở'));
      await t.pumpAndSettle();
      expect(_hasFocus(t, const Key('khach')), isTrue);
      await t.tap(find.byKey(const Key('tieu-de')));
      await t.pump();
      expect(_hasFocus(t, const Key('khach')), isFalse);
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'chỉ cất bàn phím, không đóng hộp thoại');
    }, variant: ios);
  });

  group('ô gợi ý tên (Người tạo buổi chơi)', () {
    const names = ['An', 'Bình', 'Nguyễn Văn An', 'Cường'];

    Future<TextEditingController> pumpField(WidgetTester t, String initial) async {
      final c = TextEditingController(text: initial);
      await t.pumpWidget(_app(Column(
        children: [
          SuggestField(
            key: const Key('nguoi-tao'),
            controller: c,
            options: names,
            decoration: const InputDecoration(labelText: 'Người tạo'),
          ),
          const Expanded(child: SizedBox.expand(key: Key('trong'))),
        ],
      )));
      return c;
    }

    Finder option(String name) => find.descendant(of: find.byType(ListTile), matching: find.text(name));

    testWidgets('chọn lại ĐÚNG người đang chọn: danh sách đóng, bàn phím cất', (t) async {
      final c = await pumpField(t, 'Bình');
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      // Ô đang có đúng một tên → hiện cả danh sách để đổi người.
      expect(find.byType(ListTile), findsNWidgets(names.length));
      await t.tap(option('Bình'));
      await t.pump();
      expect(find.byType(ListTile), findsNothing, reason: 'Autocomplete mặc định không đóng ở đây');
      expect(t.testTextInput.isVisible, isFalse);
      expect(c.text, 'Bình');
    }, variant: ios);

    testWidgets('chọn người khác: đổi tên, danh sách đóng', (t) async {
      final c = await pumpField(t, 'Bình');
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      await t.tap(option('Cường'));
      await t.pump();
      expect(c.text, 'Cường');
      expect(find.byType(ListTile), findsNothing);
    }, variant: ios);

    testWidgets('chạm ra ngoài: danh sách đóng', (t) async {
      await pumpField(t, '');
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      expect(find.byType(ListTile), findsNWidgets(names.length));
      await t.tapAt(t.getCenter(find.byKey(const Key('trong'))));
      await t.pump();
      expect(find.byType(ListTile), findsNothing);
    }, variant: ios);

    testWidgets('chạm lại vào ô lần sau: hiện ĐỦ danh sách, không phải danh sách lọc cũ', (t) async {
      final c = await pumpField(t, '');
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.enterText(find.byKey(const Key('nguoi-tao')), 'cư');
      await t.pump();
      expect(find.byType(ListTile), findsOneWidget);
      await t.tap(option('Cường'));
      await t.pump();
      expect(c.text, 'Cường');
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      expect(find.byType(ListTile), findsNWidgets(names.length));
    }, variant: ios);

    testWidgets('gõ một phần tên: lọc theo tên, vẫn gõ tự do được', (t) async {
      final c = await pumpField(t, '');
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.enterText(find.byKey(const Key('nguoi-tao')), 'an');
      await t.pump();
      expect(find.byType(ListTile), findsNWidgets(2), reason: 'An, Nguyễn Văn An');
      await t.enterText(find.byKey(const Key('nguoi-tao')), 'Hùng');
      await t.pump();
      expect(find.byType(ListTile), findsNothing);
      expect(c.text, 'Hùng', reason: 'tên ngoài danh sách vẫn giữ nguyên');
    }, variant: ios);
  });

  group('ô gợi ý tên: lọc không dấu, xếp vần, không chui dưới bàn phím', () {
    const team = ['Trần Đức Minh Khôi', 'Bình', 'Đức', 'An', 'Cường', 'Dũng', 'Ánh', 'Bích Ngọc'];

    Future<TextEditingController> pumpField(WidgetTester t,
        {Widget? below, bool dragDismiss = false, double above = 40}) async {
      final c = TextEditingController();
      await t.pumpWidget(_app(SingleChildScrollView(
        keyboardDismissBehavior: dragDismiss
            ? ScrollViewKeyboardDismissBehavior.onDrag
            : ScrollViewKeyboardDismissBehavior.manual,
        child: Column(
          children: [
            SizedBox(height: above),
            SuggestField(
              key: const Key('nguoi-tao'),
              controller: c,
              options: team,
              decoration: const InputDecoration(labelText: 'Người tạo'),
            ),
            below ?? const SizedBox(height: 900),
          ],
        ),
      )));
      return c;
    }

    List<String> shown(WidgetTester t) => [
          for (final e in find.descendant(of: find.byType(ListTile), matching: find.byType(Text)).evaluate())
            (e.widget as Text).data ?? '',
        ];

    testWidgets('đang gõ Telex chưa kịp bỏ dấu vẫn ra đúng tên', (t) async {
      await pumpField(t);
      await t.tap(find.byKey(const Key('nguoi-tao')));
      for (final (typed, expected) in [
        ('Binh', 'Bình'),
        ('cuong', 'Cường'),
        ('duc', 'Đức'),
        ('Bi', 'Bình'),
      ]) {
        await t.enterText(find.byKey(const Key('nguoi-tao')), typed);
        await t.pump();
        expect(shown(t), contains(expected), reason: 'gõ "$typed"');
      }
    }, variant: ios);

    testWidgets('chữ đầu khớp lên trước, cả danh sách xếp theo vần (Đ cạnh D)', (t) async {
      await pumpField(t);
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      // Danh sách dựng dần khi cuộn: 5 mục đầu đang hiện.
      expect(shown(t).take(5), ['An', 'Ánh', 'Bích Ngọc', 'Bình', 'Cường']);
      await t.enterText(find.byKey(const Key('nguoi-tao')), 'd');
      await t.pump();
      expect(shown(t), ['Đức', 'Dũng', 'Trần Đức Minh Khôi']);
      await t.enterText(find.byKey(const Key('nguoi-tao')), 'duc');
      await t.pump();
      expect(shown(t), ['Đức', 'Trần Đức Minh Khôi']);
    }, variant: ios);

    testWidgets('bàn phím lên SAU khi danh sách đã mở: danh sách co lại phía trên bàn phím', (t) async {
      useDevice(t, Device.se);
      // Ô nằm giữa màn hình: danh sách cao 240 sẽ chui xuống dưới bàn phím.
      await pumpField(t, above: 220);
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pump();
      final keyboardTop = Device.se.size.height - Device.se.keyboard;
      final listBottom = t.getBottomLeft(find.byType(ListView).last).dy;
      expect(listBottom, lessThanOrEqualTo(keyboardTop), reason: 'mục cuối phải chạm được');
    }, variant: ios);

    testWidgets('vuốt danh sách gợi ý không làm form cất bàn phím / đóng danh sách', (t) async {
      useDevice(t, Device.se);
      await pumpField(t, dragDismiss: true);
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.drag(find.byType(ListView).last, const Offset(0, -60));
      await t.pump();
      expect(find.byType(ListTile), findsWidgets, reason: 'danh sách vẫn mở');
      expect(t.testTextInput.isVisible, isTrue);
    }, variant: ios);
  });

  group('ô gợi ý tên: phím Tiếp và dấu chọn', () {
    testWidgets('phím Tiếp sang đúng MỘT ô kế tiếp, không nhảy qua ô', (t) async {
      final c = TextEditingController();
      addTearDown(c.dispose);
      await t.pumpWidget(_app(Column(
        children: [
          SuggestField(
            key: const Key('nguoi-tao'),
            controller: c,
            options: const ['An', 'Bình'],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Người tạo'),
          ),
          const TextField(key: Key('o-ke-tiep')),
          const TextField(key: Key('o-sau-nua')),
        ],
      )));
      await t.tap(find.byKey(const Key('nguoi-tao')));
      await t.pump();
      await t.enterText(find.byKey(const Key('nguoi-tao')), 'Bi');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_hasFocus(t, const Key('o-ke-tiep')), isTrue, reason: 'trước đây nhảy qua ô này');
      expect(_hasFocus(t, const Key('o-sau-nua')), isFalse);
      expect(c.text, 'Bi', reason: 'Tiếp giữ nguyên chữ đang gõ, không tự thay bằng gợi ý');
      expect(find.byType(ListTile), findsNothing);
    }, variant: ios);

    testWidgets('dấu chọn khớp như lúc lưu: gõ đủ dấu là tên khác, gõ không dấu chỉ khớp khi ra một người',
        (t) async {
      const names = ['Cường', 'Đức', 'Dục', 'Bình'];
      final c = TextEditingController();
      addTearDown(c.dispose);
      await t.pumpWidget(_app(Column(
        children: [
          SuggestField(
            key: const Key('nguoi-tao'),
            controller: c,
            options: names,
            decoration: const InputDecoration(labelText: 'Người tạo'),
          ),
          const Expanded(child: SizedBox.expand(key: Key('trong'))),
        ],
      )));
      List<String> checked() => [
            for (final e in find.byType(ListTile).evaluate())
              if ((e.widget as ListTile).selected)
                ((e.widget as ListTile).title as Text).data!,
          ];
      Future<void> open(String text) async {
        await t.tapAt(t.getCenter(find.byKey(const Key('trong'))));
        await t.pump();
        c.text = text;
        await t.tap(find.byKey(const Key('nguoi-tao')));
        await t.pump();
        // Chạm vào ô với chữ có sẵn: hiện đủ danh sách, đánh dấu người đang chọn.
        expect(find.byType(ListTile), findsNWidgets(names.length), reason: text);
      }

      await open('Cương');
      expect(checked(), isEmpty, reason: '"Cương" là tên khác "Cường"');
      await open('cuong');
      expect(checked(), ['Cường']);
      await open('Đức');
      expect(checked(), ['Đức'], reason: 'trước đây đánh dấu cả "Dục"');
      await open('duc');
      expect(checked(), isEmpty, reason: 'Đức hay Dục: không đoán');
    }, variant: ios);
  });

  group('hộp xác nhận ở chữ rất lớn', () {
    setUpAll(loadAppFonts);

    const message = 'Tiền sân, tiền nước của buổi này được hoàn lại cho mọi người cho tới khi '
        'chốt lại, rồi trừ theo danh sách mới. Ai nhắn "0" lúc này sẽ ra khỏi danh sách.';

    testWidgets('SE chữ x3.1: cuộn đọc hết lời cảnh báo, hai nút vẫn thấy và bấm được', (t) async {
      useDevice(t, Device.se, textScale: 3.1);
      bool? answer;
      await t.pumpWidget(_app(Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async => answer =
                await confirm(context, 'Mở lại vote?', message: message, okLabel: 'Mở lại', danger: false),
            child: const Text('Mở'),
          ),
        ),
      )));
      await t.tap(find.text('Mở'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: 'không tràn');
      final scrollable = find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable));
      expect(scrollable, findsOneWidget, reason: 'nội dung hộp phải cuộn được');
      final pos = t.state<ScrollableState>(scrollable).position;
      expect(pos.maxScrollExtent, greaterThan(0));
      pos.jumpTo(pos.maxScrollExtent);
      await t.pump();
      expect(t.getRect(find.text(message)).bottom, lessThanOrEqualTo(t.getRect(scrollable).bottom + 0.5),
          reason: 'dòng cuối lời cảnh báo phải đọc được');
      for (final label in ['Huỷ', 'Mở lại']) {
        expect(t.getRect(find.text(label)).bottom, lessThanOrEqualTo(Device.se.size.height), reason: label);
      }
      await t.tap(find.text('Mở lại'));
      await t.pumpAndSettle();
      expect(answer, isTrue);
    }, variant: ios);
  });
}
