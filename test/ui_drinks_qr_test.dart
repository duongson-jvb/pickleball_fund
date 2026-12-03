// Màn "Loại nước & giá" và "QR chuyển khoản" trên iPhone: hỏi mã quản trị
// trước khi mở hộp sửa, chạm ra ngoài hộp không làm mất chữ đã gõ, hộp cuộn
// được khi chữ lớn, Return chuyển ô / lưu (phím Tiếp không nhảy vào nút, Xong ở
// hộp Đổi giá chỉ cất bàn phím), sửa mốc giá đúng ngày, báo lỗi ngay trong hộp
// và vòng quay khi lưu, xoá loại nước không chớp trang trống, chữ trợ năng rất
// lớn không bẻ tên dòng, nút nổi không che dòng cuối, ảnh QR không nháy.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/settings/drink_types_screen.dart';
import 'package:pickleball_fund/screens/settings/qr_screen.dart';
import 'package:pickleball_fund/services/image_util.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/utils/format.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';

import 'support/harness.dart';

/// Ảnh PNG 1×1 hợp lệ, dùng làm ảnh QR.
const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg6Kz+DwADlQIEtimLyAAAAABJRU5ErkJggg==';

/// Một ảnh PNG 1×1 khác (ảnh QR mới chọn thay ảnh cũ).
const _png2 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==';

/// Thông tin tài khoản trong dữ liệu mẫu.
const _bank = 'TCB 1903 5555 0000\nNGUYEN VAN A';

/// Cỡ chữ trợ năng của iOS (Cỡ chữ lớn hơn): AX1 … AX5.
const _ax1 = 1.647, _ax2 = 1.941, _ax3 = 2.353, _ax4 = 2.765, _ax5 = 3.118;

const _pickerChannel = MethodChannel('plugins.flutter.io/image_picker');

final _pinDialog = find.text('Mã bảo mật quản trị');

/// Câu báo khi máy chủ từ chối lệnh lưu trong hộp thoại.
const _rejected = 'Không lưu được: Cần mã bảo mật quản trị để sửa';

Finder _dialog(String title) => find.widgetWithText(AlertDialog, title);

Finder _inDialog(String title, Finder f) => find.descendant(of: _dialog(title), matching: f);

/// Nút (Text / Filled / Outlined, có hay không có biểu tượng) mang nhãn [label].
Finder _button(String label) => find
    .ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton))
    .first;

bool _enabled(WidgetTester t, Finder button) => t.widget<ButtonStyleButton>(button).onPressed != null;

EditableText _editable(WidgetTester t, Finder field) =>
    t.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));

/// Vùng cuộn dọc của hộp thoại đang mở.
Finder _dialogScroll() => find
    .descendant(
      of: find.byType(AlertDialog),
      matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
    )
    .first;

Future<DrinkType?> _drink(WidgetTester t, FakeTeam team, String id) async {
  DrinkType? d;
  await t.runAsync(() async {
    final snap = await team.teamDoc.collection('drinkTypes').doc(id).get();
    d = snap.exists ? DrinkType.fromDoc(snap) : null;
  });
  return d;
}

Future<Map<String, dynamic>> _teamData(WidgetTester t, FakeTeam team) async {
  var data = <String, dynamic>{};
  await t.runAsync(() async => data = (await team.teamDoc.get()).data() ?? {});
  return data;
}

/// d1 (Revive) có hai mốc giá: 12.000đ từ 01/01/2025, 13.000đ từ 01/06/2025.
Future<void> _twoPrices(FakeFirebaseFirestore db, DocumentReference<Map<String, dynamic>> team) =>
    team.collection('drinkTypes').doc('d1').update({
      'prices': [
        {'date': Timestamp.fromDate(DateTime(2025)), 'price': 12000},
        {'date': Timestamp.fromDate(DateTime(2025, 6)), 'price': 13000},
      ],
    });

/// Kho ghi giả lập mạng chậm / máy chủ từ chối, để thấy vòng quay và câu báo.
///
/// Như Firestore thật: lệnh ghi vào bộ nhớ máy ngay (màn hình thấy liền), chỉ
/// có Future là chờ máy chủ xác nhận ([hold]). Máy chủ từ chối ([fail]) thì
/// Firestore trả lại như cũ, ở đây coi như chưa ghi.
class _SlowRepo extends TeamRepository {
  _SlowRepo(FakeFirebaseFirestore db) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }

  /// Máy chủ chưa xác nhận tới khi complete (mạng chậm / mất mạng);
  /// completeError là máy chủ từ chối sau một lúc.
  Completer<void>? hold;

  /// Máy chủ từ chối với lỗi này.
  Object? fail;

  Future<void> _write(Future<void> Function() local) async {
    final f = fail;
    if (f != null) throw f;
    await local();
    final h = hold;
    if (h != null) await h.future;
  }

  @override
  Future<void> updateSettings(Map<String, dynamic> data) =>
      _write(() => super.updateSettings(data));

  @override
  Future<void> addDrinkType(String name, int price, {int code = 0}) =>
      _write(() => super.addDrinkType(name, price, code: code));

  @override
  Future<void> updateDrinkType(DrinkType type, {String? name, bool? active, int? code}) =>
      _write(() => super.updateDrinkType(type, name: name, active: active, code: code));

  @override
  Future<void> setDrinkPrice(DrinkType type, DateTime date, int price, {DateTime? replacing}) =>
      _write(() => super.setDrinkPrice(type, date, price, replacing: replacing));

  @override
  Future<void> deleteDrinkType(String id) => _write(() => super.deleteDrinkType(id));
}

/// TeamStore thứ hai trên cùng Firestore giả nhưng ghi qua [_SlowRepo].
Future<(TeamStore, _SlowRepo)> _slowStore(WidgetTester t, FakeTeam team) async {
  final repo = _SlowRepo(team.db);
  late TeamStore store;
  await t.runAsync(() async {
    store = TeamStore(repo, auth: team.auth);
    for (var i = 0;
        i < 50 && (store.players.isEmpty || store.drinkTypes.isEmpty || store.settings.id.isEmpty);
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return (store, repo);
}

/// Như FakeTeam.app nhưng với [store] tuỳ chọn.
Widget _app(TeamStore store, Widget home) => TeamScope(
      store: store,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        actions: appActions(),
        theme: buildAppTheme(),
        locale: const Locale('vi', 'VN'),
        supportedLocales: const [Locale('vi', 'VN'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: home,
      ),
    );

/// Trình chọn ảnh giả: [onPick] nhận tham số lệnh pickImage, trả về đường dẫn
/// tệp ảnh (null = huỷ) hoặc ném PlatformException. Trả về danh sách lần gọi.
List<Map<Object?, Object?>> _fakePicker(
    WidgetTester t, Future<String?> Function(Map<Object?, Object?> args) onPick) {
  final calls = <Map<Object?, Object?>>[];
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_pickerChannel, (call) {
    final args = call.arguments as Map<Object?, Object?>;
    calls.add(args);
    return onPick(args);
  });
  addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_pickerChannel, null));
  return calls;
}

/// Ghi [bytes] ra một tệp tạm, trả về đường dẫn.
String _file(List<int> bytes) {
  final dir = Directory.systemTemp.createTempSync('qr_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  return (File('${dir.path}/qr.png')..writeAsBytesSync(bytes)).path;
}

/// Form báo lỗi trên iOS thì Flutter hẹn 1 giây sau mới đọc câu lỗi cho
/// VoiceOver; chạy hết hẹn giờ đó trước khi test kết thúc.
Future<void> _afterIosAnnouncement(WidgetTester t) => t.pump(const Duration(seconds: 1));

/// Bàn phím trượt lên dần như trên iPhone (mỗi khung hình một nấc), không bật
/// lên một lần: hộp thoại co theo trễ hơn bàn phím một chút.
Future<void> _raiseKeyboard(WidgetTester t, double height) async {
  for (var i = 1; i <= 15; i++) {
    await setKeyboard(t, height * i / 15);
    await t.pump(const Duration(milliseconds: 16));
  }
  await t.pumpAndSettle();
}

/// Chữ [text] được cấp bề ngang ít nhất bằng từ dài nhất của nó (không bị bẻ
/// giữa chữ).
void _expectWordsFit(WidgetTester t, Finder text, String where) {
  final data = t.widget<Text>(text).data!;
  final p = t.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText)));
  for (final word in data.split(' ')) {
    final painter = TextPainter(
      text: TextSpan(text: word, style: p.text.style),
      textDirection: TextDirection.ltr,
      textScaler: p.textScaler,
    )..layout();
    expect(p.constraints.maxWidth, greaterThanOrEqualTo(painter.width),
        reason: '$where: "$data" chỉ rộng ${p.constraints.maxWidth.toStringAsFixed(1)}pt, '
            'chữ "$word" cần ${painter.width.toStringAsFixed(1)}pt');
    painter.dispose();
  }
}

/// Mọi tiêu đề dòng danh sách đang dựng đều không bị bẻ giữa chữ vì phần cuối
/// dòng (số tiền...) chiếm chỗ.
void _expectTitlesFit(WidgetTester t, String where) {
  var checked = 0;
  for (final tile in find.byType(ListTile).evaluate()) {
    final title = (tile.widget as ListTile).title;
    if (title is! Text || title.data == null) continue;
    _expectWordsFit(
        t, find.descendant(of: find.byElementPredicate((e) => e == tile), matching: find.byWidget(title)), where);
    checked++;
  }
  expect(checked, greaterThan(0), reason: '$where: không thấy dòng nào');
}

/// Hộp đang lưu (nút quay, chờ máy chủ tới 8 giây): người dùng thấy gõ nhầm,
/// chạm lại từng ô trong [fields] để sửa. Ô không được nhận con trỏ, bàn phím
/// không bật lại, ô mờ đi; chữ giữ đúng như lúc bấm lưu (lần lưu đã lấy chữ đó,
/// sửa lúc này là mất mà hộp vẫn báo đã lưu).
Future<void> _expectLockedWhileSaving(WidgetTester t, String title, List<Finder> fields) async {
  expect(find.byType(ButtonSpinner), findsOneWidget, reason: '$title: tiền đề: đang lưu');
  expect(t.testTextInput.isVisible, isFalse, reason: '$title: tiền đề: bàn phím đã cất');
  for (final field in fields) {
    final text = _editable(t, field).controller.text;
    await t.tap(field, warnIfMissed: false);
    await t.pump();
    expect(_editable(t, field).focusNode.hasFocus, isFalse,
        reason: '$title: ô "$text" nhận con trỏ trong lúc lưu');
    expect(t.testTextInput.isVisible, isFalse, reason: '$title: bàn phím bật lại trong lúc lưu');
    final inner = find.descendant(of: field, matching: find.byType(TextField), matchRoot: true);
    expect(t.widget<TextField>(inner).enabled, isFalse,
        reason: '$title: ô mờ đi như ô của các hộp người chơi khi đang lưu');
    expect(_editable(t, field).controller.text, text);
  }
}

/// Ghi lại những gì được chép vào bộ nhớ tạm.
List<String> _captureClipboard(WidgetTester t) {
  final copied = <String>[];
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return copied;
}

void main() {
  setUpAll(loadAppFonts);

  group('Loại nước: việc của quản trị', () {
    testWidgets('người thường: Đổi tên / Ngưng bán / Xoá hỏi mã TRƯỚC, huỷ thì không đổi gì',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);

      await t.tap(find.byTooltip('Đổi tên'));
      await t.pumpAndSettle();
      expect(_pinDialog, findsOneWidget);
      expect(_dialog('Đổi tên'), findsNothing, reason: 'chưa có mã thì chưa mở hộp đổi tên');
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Ngưng bán'));
      await t.pumpAndSettle();
      expect(_pinDialog, findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect((await _drink(t, team, 'd1'))!.active, isTrue);

      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      expect(_pinDialog, findsOneWidget);
      expect(find.text('Xoá loại nước Revive?'), findsNothing, reason: 'hỏi mã trước hộp xác nhận');
      await t.tap(find.text('Huỷ'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(await _drink(t, team, 'd1'), isNotNull);
      expect(find.text('N1 · Revive'), findsOneWidget);
    }, variant: ios);

    testWidgets('quản trị bấm Ngưng bán / Bán lại: đổi ngay và báo một dòng (màn chi tiết không hiện trạng thái)',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Ngưng bán'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Đã ngưng bán Revive'), findsOneWidget);
      expect((await _drink(t, team, 'd1'))!.active, isFalse);

      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Bán lại'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Đã bán lại Revive'), findsOneWidget);
      expect((await _drink(t, team, 'd1'))!.active, isTrue);
    }, variant: ios);

    testWidgets('nhập đúng mã thì hộp Đổi tên mở tiếp; để trống thì báo; phím Xong là lưu',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byTooltip('Đổi tên'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(_dialog('Đổi tên'), findsOneWidget);

      final field = _inDialog('Đổi tên', find.byType(TextFormField));
      expect(_editable(t, field).textCapitalization, TextCapitalization.sentences);
      expect(_editable(t, field).textInputAction, TextInputAction.done);
      await t.enterText(field, '  ');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Nhập tên'), findsOneWidget, reason: 'trước đây hộp đóng mà không đổi gì');
      expect(_dialog('Đổi tên'), findsOneWidget);

      await t.enterText(field, 'Revive chanh muối');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _drink(t, team, 'd1'))!.name, 'Revive chanh muối');
      await _afterIosAnnouncement(t);
    }, variant: ios);
  });

  group('Loại nước: hộp thoại nhập', () {
    testWidgets('chạm vùng tối quanh hộp: chỉ cất bàn phím, hộp và chữ đã gõ còn nguyên',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypesScreen()));
      await team.settle(t);

      Future<void> barrierKeeps(String title, Finder field, String typed) async {
        await t.enterText(field, typed);
        expect(t.testTextInput.isVisible, isTrue);
        await t.tapAt(const Offset(8, 8));
        await t.pumpAndSettle();
        expect(_dialog(title), findsOneWidget, reason: '$title: hộp không được đóng');
        expect(t.testTextInput.isVisible, isFalse, reason: '$title: bàn phím phải cất');
        expect(_editable(t, field).controller.text, typed, reason: '$title: chữ đã gõ còn nguyên');
        await t.tap(_inDialog(title, find.text('Huỷ')));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
      }

      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await barrierKeeps('Thêm loại nước',
          _inDialog('Thêm loại nước', find.byType(TextFormField)).first, 'Trà đá');

      await t.tap(find.text('Revive'));
      await t.pumpAndSettle();
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await barrierKeeps('Đổi giá Revive', _inDialog('Đổi giá Revive', find.byType(TextFormField)), '14k');

      await t.tap(find.text('Áp dụng từ 01/01/2025'));
      await t.pumpAndSettle();
      await barrierKeeps('Sửa giá Revive', _inDialog('Sửa giá Revive', find.byType(TextFormField)), '12500');

      await t.tap(find.byTooltip('Đổi tên'));
      await t.pumpAndSettle();
      await barrierKeeps('Đổi tên', _inDialog('Đổi tên', find.byType(TextFormField)), 'Revive mới');
    }, variant: ios);

    testWidgets('chữ AX1 trên iPhone SE, bàn phím mở: hộp Thêm loại nước không tràn, lỗi ô giá cuộn ra cho thấy',
        (t) async {
      useDevice(t, Device.se, textScale: _ax1);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: 'trước đây tràn 63pt');

      await t.enterText(_inDialog('Thêm loại nước', find.byType(TextFormField)).first, 'Trà đá');
      await t.tap(find.text('Thêm'));
      await t.pumpAndSettle();
      final view = t.getRect(_dialogScroll());
      final error = t.getRect(find.text('Nhập số tiền hợp lệ'));
      expect(error.top, greaterThanOrEqualTo(view.top));
      expect(error.bottom, lessThanOrEqualTo(view.bottom),
          reason: 'câu báo lỗi của ô giá phải nằm trong phần nhìn thấy của hộp');
      expect(t.takeException(), isNull);
      await _afterIosAnnouncement(t);
    }, variant: ios);

    testWidgets('chữ AX2 trên iPhone SE, bàn phím mở: hộp Đổi giá không tràn, cuộn tới được "Áp dụng từ ngày"',
        (t) async {
      useDevice(t, Device.se, textScale: _ax2);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.text('Áp dụng từ ngày'));
      await t.pumpAndSettle();
      expect(find.text('Áp dụng từ ngày').hitTestable(), findsOneWidget);
    }, variant: ios);

    testWidgets('Thêm loại nước: tên viết hoa đầu câu, Return sang ô giá, Xong ở ô giá là thêm luôn',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      final name = _inDialog('Thêm loại nước', find.byType(TextFormField)).first;
      final price = _inDialog('Thêm loại nước', find.byType(TextFormField)).last;
      expect(_editable(t, name).focusNode.hasFocus, isTrue);
      expect(_editable(t, name).textInputAction, TextInputAction.next);
      expect(_editable(t, name).textCapitalization, TextCapitalization.sentences);

      // Thiếu tên mà bấm Xong ở ô giá: báo lỗi, không đóng hộp.
      await t.enterText(price, '5k');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Nhập tên'), findsOneWidget);

      await t.enterText(name, 'Trà đá');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_editable(t, price).focusNode.hasFocus, isTrue, reason: 'Return ở ô tên chuyển sang ô giá');
      expect(t.testTextInput.isVisible, isTrue, reason: 'bàn phím không cụp xuống giữa hai ô');
      expect(_editable(t, price).textInputAction, TextInputAction.done);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing, reason: 'Xong ở ô cuối = bấm Thêm');
      final added = team.store.drinkTypes.singleWhere((d) => d.name == 'Trà đá');
      expect(added.latestPrice, 5000);
      expect(added.code, 4);
      expect(find.text('Trà đá'), findsOneWidget);
      await _afterIosAnnouncement(t);
    }, variant: ios);

    // Chữ AX5: bàn phím vừa trượt lên, ô tên còn lấp sau hàng nút và ô giá nằm
    // dưới hẳn hàng nút; xếp theo toạ độ thì nút Huỷ đứng trước ô giá.
    for (final (device, scale) in [
      (Device.se, 1.0),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.se, _ax5),
      (Device.iphone15, _ax5),
    ]) {
      testWidgets('Thêm loại nước (${device.name}, chữ x$scale): phím Tiếp ở ô tên sang ô giá, không nhảy vào nút',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const DrinkTypesScreen()));
        await team.settle(t);
        await t.tap(find.byType(FloatingActionButton));
        await t.pumpAndSettle();
        await _raiseKeyboard(t, device.keyboard);
        final name = _inDialog('Thêm loại nước', find.byType(TextFormField)).first;
        final price = _inDialog('Thêm loại nước', find.byType(TextFormField)).last;
        expect(_editable(t, name).focusNode.hasFocus, isTrue);

        // Chưa gõ tên, muốn nhập giá trước.
        await t.testTextInput.receiveAction(TextInputAction.next);
        await t.pumpAndSettle();
        expect(_editable(t, price).focusNode.hasFocus, isTrue,
            reason: 'Tiếp phải sang ô giá, không sang nút Huỷ / Thêm');
        expect(t.testTextInput.isVisible, isTrue, reason: 'bàn phím không cụp');

        // Gõ tên rồi Tiếp.
        await t.enterText(name, 'Trà đá');
        await t.testTextInput.receiveAction(TextInputAction.next);
        await t.pumpAndSettle();
        expect(_editable(t, price).focusNode.hasFocus, isTrue);
        expect(t.testTextInput.isVisible, isTrue);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('Sửa giá (iPhone SE, chữ x2.0): đi bằng phím thì qua ô "Áp dụng từ ngày" rồi mới tới hàng nút',
        (t) async {
      useDevice(t, Device.se, textScale: 2.0);
      final team = await FakeTeam.create(t, extra: _twoPrices);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.text('Áp dụng từ 01/06/2025'));
      await t.pumpAndSettle();
      await _raiseKeyboard(t, Device.se.keyboard);
      final price = _inDialog('Sửa giá Revive', find.byType(TextFormField));
      expect(_editable(t, price).focusNode.hasFocus, isTrue);
      // Phím Tab của bàn phím rời.
      FocusManager.instance.primaryFocus!.nextFocus();
      await t.pumpAndSettle();
      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(focused.findAncestorWidgetOfExactType<DateTile>(), isNotNull,
          reason: 'hàng nút (Xoá mốc giá / Huỷ / Lưu) phải đứng sau mọi ô của hộp');
    }, variant: ios);

    testWidgets('Đổi giá trên iPhone SE: phím Xong chỉ cất bàn phím để còn chọn "Áp dụng từ ngày", bấm Lưu mới lưu',
        (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await _raiseKeyboard(t, Device.se.keyboard);
      final price = _inDialog('Đổi giá Revive', find.byType(TextFormField));
      expect(_editable(t, price).focusNode.hasFocus, isTrue);
      expect(_editable(t, price).textInputAction, TextInputAction.done);
      await t.enterText(price, '15000');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(_dialog('Đổi giá Revive'), findsOneWidget,
          reason: 'Xong không được lưu giá mới áp từ hôm nay khi chưa chọn ngày');
      expect(t.testTextInput.isVisible, isFalse, reason: 'Xong là cất bàn phím');
      expect((await _drink(t, team, 'd1'))!.prices.map((p) => p.price), [12000]);
      await setKeyboard(t, 0);
      await t.pumpAndSettle();

      final now = DateTime.now();
      final day = now.day == 15 ? 16 : 15;
      await t.tap(find.text('Áp dụng từ ngày'));
      await t.pumpAndSettle();
      await t.tap(find.text('$day'));
      await t.pump();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      await t.tap(find.text('Lưu'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _drink(t, team, 'd1'))!.prices.map((p) => (fmtDate(p.date), p.price)),
          [('01/01/2025', 12000), (fmtDate(DateTime(now.year, now.month, day)), 15000)]);

      // Sửa một mốc cũ: Xong cũng chỉ cất bàn phím.
      await t.tap(find.text('Áp dụng từ 01/01/2025'));
      await t.pumpAndSettle();
      await t.enterText(_inDialog('Sửa giá Revive', find.byType(TextFormField)), '12500');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(_dialog('Sửa giá Revive'), findsOneWidget);
      expect((await _drink(t, team, 'd1'))!.prices.first.price, 12000);
    }, variant: ios);

    for (final scale in [_ax3, _ax5]) {
      testWidgets('chữ x$scale trên iPhone SE: Thêm loại nước bị từ chối thì báo ngay trong hộp, đọc được trọn câu',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        final (store, repo) = await _slowStore(t, team);
        repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
        await t.pumpWidget(_app(store, const DrinkTypesScreen()));
        await team.settle(t);
        await t.tap(find.byType(FloatingActionButton));
        await t.pumpAndSettle();
        await _raiseKeyboard(t, Device.se.keyboard);
        await t.enterText(_inDialog('Thêm loại nước', find.byType(TextFormField)).first, 'Trà đá');
        await t.enterText(_inDialog('Thêm loại nước', find.byType(TextFormField)).last, '5k');
        // Xong ở ô giá = Thêm; bàn phím cụp xuống.
        await t.testTextInput.receiveAction(TextInputAction.done);
        await setKeyboard(t, 0);
        await team.settle(t);
        await t.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing, reason: 'SnackBar bị hộp che mất nửa câu');
        final line = _inDialog('Thêm loại nước', find.text(_rejected));
        expect(line, findsOneWidget);
        final view = t.getRect(_dialogScroll());
        final r = t.getRect(line);
        expect(r.top, greaterThanOrEqualTo(view.top));
        expect(r.bottom, lessThanOrEqualTo(view.bottom), reason: 'câu lỗi không được khuất sau hàng nút');
        expect(find.text('Trà đá'), findsOneWidget, reason: 'giữ chữ đã gõ');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('Đổi tên / Đổi giá bị từ chối: báo ngay trong hộp, hộp còn mở để thử lại', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await t.pumpWidget(_app(store, const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);

      await t.tap(find.byTooltip('Đổi tên'));
      await t.pumpAndSettle();
      await t.enterText(_inDialog('Đổi tên', find.byType(TextFormField)), 'Revive chanh');
      await t.tap(find.text('Lưu'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(_inDialog('Đổi tên', find.text(_rejected)), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();

      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await t.enterText(_inDialog('Đổi giá Revive', find.byType(TextFormField)), '14000');
      await t.tap(find.text('Lưu'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(_inDialog('Đổi giá Revive', find.text(_rejected)), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(_enabled(t, _button('Lưu')), isTrue);
      expect(store.drinkTypeById('d1')!.prices.map((p) => p.price), [12000]);
    }, variant: ios);

    testWidgets('Thêm loại nước: bị từ chối thì báo, giữ chữ; đang lưu thì nút quay vòng; mất mạng thì báo đã lưu trên máy',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      await t.pumpWidget(_app(store, const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await t.enterText(_inDialog('Thêm loại nước', find.byType(TextFormField)).first, 'Trà chanh');
      await t.enterText(_inDialog('Thêm loại nước', find.byType(TextFormField)).last, '10k');

      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await t.tap(find.text('Thêm'));
      await t.pumpAndSettle();
      expect(_inDialog('Thêm loại nước', find.text(_rejected)), findsOneWidget,
          reason: 'báo ngay trong hộp');
      expect(find.byType(SnackBar), findsNothing, reason: 'SnackBar nằm dưới lớp tối của hộp');
      expect(_dialog('Thêm loại nước'), findsOneWidget, reason: 'không mất chữ đã gõ');
      expect(find.text('Trà chanh'), findsOneWidget);
      expect(_enabled(t, _button('Thêm')), isTrue);

      repo.fail = null;
      repo.hold = Completer<void>();
      await t.tap(find.text('Thêm'));
      await t.pump();
      expect(find.text(_rejected), findsNothing, reason: 'lưu lại thì câu lỗi cũ mất đi');
      expect(find.descendant(of: _button('Huỷ'), matching: find.byType(ButtonSpinner)), findsNothing);
      expect(find.byType(ButtonSpinner), findsOneWidget);
      expect(_enabled(t, _button('Huỷ')), isFalse);

      // Quá 8 giây chưa có phản hồi: Firestore đã lưu trên máy, đóng hộp và báo.
      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      repo.hold!.complete();
      await team.settle(t);
      expect(store.drinkTypes.map((d) => d.name), contains('Trà chanh'));
    }, variant: ios);
  });

  group('Lịch sử giá', () {
    testWidgets('sửa một mốc giá và đổi "Áp dụng từ ngày": mốc dời sang ngày mới, không thành hai mốc',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: _twoPrices);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.text('Áp dụng từ 01/06/2025'));
      await t.pumpAndSettle();
      expect(_dialog('Sửa giá Revive'), findsOneWidget);
      await t.tap(find.text('Áp dụng từ ngày'));
      await t.pumpAndSettle();
      await t.tap(find.text('15'));
      await t.pump();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      await t.tap(find.text('Lưu'));
      await team.settle(t);
      await t.pumpAndSettle();

      final d1 = await _drink(t, team, 'd1');
      expect(d1!.prices.map((p) => (fmtDate(p.date), p.price)),
          [('01/01/2025', 12000), ('15/06/2025', 13000)]);
      expect(find.text('Áp dụng từ 01/06/2025'), findsNothing);
      expect(find.text('Áp dụng từ 15/06/2025'), findsOneWidget);
    }, variant: ios);

    testWidgets('Đổi giá vào ngày đã có mốc khác: hỏi trước khi thay', (t) async {
      useDevice(t, Device.iphone15);
      final today = DateTime.now();
      final team = await FakeTeam.create(t,
          extra: (db, team) => team.collection('drinkTypes').doc('d1').update({
                'prices': [
                  {'date': Timestamp.fromDate(DateTime(2025)), 'price': 12000},
                  {'date': Timestamp.fromDate(DateTime(today.year, today.month, today.day)), 'price': 13000},
                ],
              }));
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await t.enterText(_inDialog('Đổi giá Revive', find.byType(TextFormField)), '15000');
      await t.tap(find.text('Lưu'));
      await t.pumpAndSettle();
      final ask = 'Ngày ${fmtDate(today)} đã có giá 13.000đ';
      expect(find.text(ask), findsOneWidget);
      await t.tap(_inDialog(ask, find.text('Huỷ')));
      await t.pumpAndSettle();
      expect(_dialog('Đổi giá Revive'), findsOneWidget, reason: 'không thay thì quay lại hộp');
      expect((await _drink(t, team, 'd1'))!.latestPrice, 13000);

      await t.tap(find.text('Lưu'));
      await t.pumpAndSettle();
      await t.tap(find.text('Thay'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      final d1 = await _drink(t, team, 'd1');
      expect(d1!.prices.map((p) => p.price), [12000, 15000]);
    }, variant: ios);

    testWidgets('Xoá mốc giá nhập nhầm; mốc duy nhất còn lại thì không có nút xoá', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: _twoPrices);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.text('Áp dụng từ 01/06/2025'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá mốc giá'));
      await t.pumpAndSettle();
      const ask = 'Xoá mốc giá 13.000đ?';
      expect(find.text(ask), findsOneWidget);
      await t.tap(_inDialog(ask, find.text('Xoá')));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await team.settle(t);
      expect((await _drink(t, team, 'd1'))!.prices.map((p) => fmtDate(p.date)), ['01/01/2025']);
      expect(find.text('Áp dụng từ 01/06/2025'), findsNothing);

      await t.tap(find.text('Áp dụng từ 01/01/2025'));
      await t.pumpAndSettle();
      expect(_dialog('Sửa giá Revive'), findsOneWidget);
      expect(find.text('Xoá mốc giá'), findsNothing);
    }, variant: ios);

    testWidgets('người thường bấm một mốc giá: hỏi mã trước khi mở hộp sửa', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, extra: _twoPrices);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.text('Áp dụng từ 01/06/2025'));
      await t.pumpAndSettle();
      expect(_pinDialog, findsOneWidget);
      expect(_dialog('Sửa giá Revive'), findsNothing);
    }, variant: ios);

    testWidgets('mốc giá khác vừa bị xoá ở máy khác: xoá mốc cuối thì báo "phải còn ít nhất một mốc giá"',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: _twoPrices);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.text('Áp dụng từ 01/06/2025'));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá mốc giá'));
      await t.pumpAndSettle();
      // Trong lúc hộp xác nhận đang mở, máy khác xoá mốc 01/01/2025.
      await t.runAsync(() => team.teamDoc.collection('drinkTypes').doc('d1').update({
            'prices': [
              {'date': Timestamp.fromDate(DateTime(2025, 6)), 'price': 13000},
            ],
          }));
      await team.settle(t);
      await t.tap(_inDialog('Xoá mốc giá 13.000đ?', find.text('Xoá')));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Loại nước phải còn ít nhất một mốc giá'), findsOneWidget);
      expect((await _drink(t, team, 'd1'))!.prices, hasLength(1));
    }, variant: ios);
  });

  group('Xoá loại nước', () {
    testWidgets('rời màn ngay khi xác nhận, không đứng ở trang "Đã xoá" chờ máy chủ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      repo.hold = Completer<void>();
      await t.pumpWidget(_app(store, const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.text('Revive'));
      await t.pumpAndSettle();
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      await t.tap(_inDialog('Xoá loại nước Revive?', find.text('Xoá')));
      await t.pumpAndSettle();
      expect(find.byType(DrinkTypeDetailScreen), findsNothing, reason: 'máy chủ chưa trả lời mà đã về danh sách');
      expect(find.text('Đã xoá'), findsNothing);
      expect(find.text('Loại nước & giá'), findsOneWidget);

      repo.hold!.complete();
      await team.settle(t);
      expect(await _drink(t, team, 'd1'), isNull);
      expect(find.text('Revive'), findsNothing);
    }, variant: ios);

    testWidgets('trong lúc trượt về danh sách, trang chi tiết vẫn giữ nội dung, không chớp sang trang trống "Đã xoá"',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      // Mạng chậm: Firestore đã xoá trên máy, máy chủ chưa xác nhận.
      repo.hold = Completer<void>();
      await t.pumpWidget(_app(store, const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.text('Revive'));
      await t.pumpAndSettle();
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      await t.tap(_inDialog('Xoá loại nước Revive?', find.text('Xoá')));
      await t.pump();
      // Danh sách loại nước trên máy đã đổi trong lúc màn còn đang trượt ra.
      await team.settle(t);
      expect(store.drinkTypeById('d1'), isNull);

      var frames = 0;
      while (find.byType(DrinkTypeDetailScreen).evaluate().isNotEmpty) {
        expect(find.text('Đã xoá'), findsNothing, reason: 'khung hình $frames của lúc trượt ra');
        expect(find.text('N1 · Revive'), findsOneWidget, reason: 'khung hình $frames của lúc trượt ra');
        await t.pump(const Duration(milliseconds: 16));
        if (++frames > 120) fail('màn chi tiết không rời đi');
      }
      expect(frames, greaterThan(5), reason: 'phải thấy được màn đang trượt');
      expect(find.text('Loại nước & giá'), findsOneWidget);
      expect(find.text('Revive'), findsNothing);

      repo.hold!.complete();
      await team.settle(t);
      expect(await _drink(t, team, 'd1'), isNull);
    }, variant: ios);

    testWidgets('bị xoá ở máy khác trong lúc đang xem: vẫn báo "Đã xoá"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      expect(find.text('N1 · Revive'), findsOneWidget);
      await t.runAsync(() => team.teamDoc.collection('drinkTypes').doc('d1').delete());
      await team.settle(t);
      expect(find.text('Đã xoá'), findsOneWidget);
      expect(find.text('N1 · Revive'), findsNothing);
    }, variant: ios);

    testWidgets('xoá bị từ chối: báo lỗi ở danh sách, không im lặng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await t.pumpWidget(_app(store, const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.text('Revive'));
      await t.pumpAndSettle();
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      await t.tap(_inDialog('Xoá loại nước Revive?', find.text('Xoá')));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Cần mã bảo mật quản trị để sửa'), findsOneWidget);
      expect(find.text('Revive'), findsOneWidget);
    }, variant: ios);
  });

  group('Chữ trợ năng rất lớn', () {
    for (final scale in [_ax3, _ax4, _ax5]) {
      testWidgets('iPhone SE chữ x$scale: tên dòng không bị bẻ giữa chữ (giá cuối dòng không chiếm hết chỗ)',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t, extra: _twoPrices);
        await t.pumpWidget(team.app(const DrinkTypesScreen()));
        await team.settle(t);
        _expectTitlesFit(t, 'Loại nước & giá');
        await t.drag(find.byType(ListView), const Offset(0, -2000));
        await t.pumpAndSettle();
        _expectTitlesFit(t, 'Loại nước & giá (cuối danh sách)');

        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
        await team.settle(t);
        _expectTitlesFit(t, 'Chi tiết loại nước');
        await t.tap(find.byType(FloatingActionButton));
        await t.pumpAndSettle();
        _expectTitlesFit(t, 'Đổi giá');
        expect(t.takeException(), isNull);

        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(team.app(const QrScreen()));
        await team.settle(t);
        await t.scrollUntilVisible(find.text('Thông tin tài khoản'), 200, scrollable: verticalList());
        await t.pumpAndSettle();
        _expectWordsFit(t, find.text('Thông tin tài khoản'), 'QR chuyển khoản');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  testWidgets('chạm một mốc giá rồi Huỷ, bấm Đổi giá rồi Huỷ: không gì trên danh sách xê dịch', (t) async {
    useDevice(t, Device.se, textScale: _ax3);
    final team = await FakeTeam.create(t, extra: _twoPrices);
    await t.pumpWidget(team.app(const DrinkTypeDetailScreen(typeId: 'd1')));
    await team.settle(t);
    final rows = [find.text('Giá hiện tại'), find.text('Lịch sử giá'), find.text('Áp dụng từ 01/06/2025')];
    final before = [for (final f in rows) t.getRect(f)];
    Future<void> openAndCancel(Finder tap) async {
      await t.tap(tap);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect([for (final f in rows) t.getRect(f)], before);
    }

    await openAndCancel(find.text('Áp dụng từ 01/06/2025'));
    await openAndCancel(find.byType(FloatingActionButton));
  }, variant: ios);

  testWidgets('iPhone có thanh Home: cuộn hết danh sách thì nút nổi không che dòng cuối', (t) async {
    useDevice(t, Device.iphone15);
    final team = await FakeTeam.create(t, extra: (db, team) async {
      for (var i = 1; i <= 12; i++) {
        final n = i.toString().padLeft(2, '0');
        await team.collection('drinkTypes').doc('z$n').set({
          'name': 'Zz $n',
          'code': 10 + i,
          'active': true,
          'prices': [
            {'date': Timestamp.fromDate(DateTime(2025)), 'price': 10000},
          ],
        });
      }
      await team.collection('drinkTypes').doc('d1').update({
        'prices': [
          for (var m = 1; m <= 15; m++) {'date': Timestamp.fromDate(DateTime(2024, m)), 'price': 10000 + m * 100},
        ],
      });
    });
    await t.pumpWidget(team.app(const DrinkTypesScreen()));
    await team.settle(t);

    Future<void> lastRowClear(String lastText) async {
      await t.drag(find.byType(ListView), const Offset(0, -5000));
      await t.pumpAndSettle();
      final row = t.getRect(find.ancestor(of: find.text(lastText), matching: find.byType(ListTile)));
      final fab = t.getRect(find.byType(FloatingActionButton));
      expect(row.bottom, lessThanOrEqualTo(fab.top), reason: '"$lastText" bị nút nổi che');
    }

    await lastRowClear('Zz 12');
    await t.drag(find.byType(ListView), const Offset(0, 5000));
    await t.pumpAndSettle();
    await t.tap(find.text('Revive'));
    await t.pumpAndSettle();
    // Lịch sử giá: mốc cũ nhất nằm cuối.
    await lastRowClear('Áp dụng từ 01/01/2024');
  }, variant: ios);

  group('QR chuyển khoản', () {
    testWidgets('hộp Thông tin chuyển khoản: chạm vùng tối chỉ cất bàn phím, chữ còn nguyên, Lưu thì lưu',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      final field = _inDialog('Thông tin chuyển khoản', find.byType(TextField));
      expect(t.testTextInput.isVisible, isTrue);
      const typed = 'VCB 0123456789\nNGUYEN VAN B';
      await t.enterText(field, typed);
      await t.tapAt(const Offset(8, 8));
      await t.pumpAndSettle();
      expect(_dialog('Thông tin chuyển khoản'), findsOneWidget, reason: 'không được đóng, mất chữ');
      expect(t.testTextInput.isVisible, isFalse);
      expect(t.widget<TextField>(field).controller!.text, typed);

      await t.tap(find.text('Lưu'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _teamData(t, team))['bankInfo'], typed);
    }, variant: ios);

    for (final scale in [_ax3, _ax5]) {
      testWidgets('chữ x$scale trên iPhone SE: lưu thông tin chuyển khoản bị từ chối thì báo ngay trong hộp, '
          'thấy trọn câu; lưu lại mà mất mạng thì đóng hộp, báo đã lưu trên máy', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        final (store, repo) = await _slowStore(t, team);
        await t.pumpWidget(_app(store, const QrScreen()));
        await team.settle(t);
        await t.scrollUntilVisible(find.text('Sửa'), 200, scrollable: verticalList());
        await t.pumpAndSettle();
        await t.tap(find.text('Sửa'));
        await t.pumpAndSettle();
        await _raiseKeyboard(t, Device.se.keyboard);
        // Đủ 6 dòng (ô cao nhất): câu lỗi nằm dưới cùng, phải cuộn mới thấy.
        const typed = 'Vietcombank\n0123456789\nNGUYEN VAN B\nChi nhánh Hà Nội\nNội dung: Tên + Quỹ PB\nCảm ơn';
        await t.enterText(_inDialog('Thông tin chuyển khoản', find.byType(TextField)), typed);
        // Chạm Lưu là chạm ra ngoài ô: bàn phím cụp xuống; máy chủ từ chối sau đó.
        repo.hold = Completer<void>();
        await t.tap(find.text('Lưu'));
        await t.pump();
        await setKeyboard(t, 0);
        await t.pump(const Duration(milliseconds: 300));
        expect(find.byType(ButtonSpinner), findsOneWidget);
        repo.hold!.completeError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
        await t.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing, reason: 'SnackBar bị hộp che mất nửa câu');
        final line = _inDialog('Thông tin chuyển khoản', find.text(_rejected));
        expect(line, findsOneWidget);
        final view = t.getRect(_dialogScroll());
        final r = t.getRect(line);
        expect(r.top, greaterThanOrEqualTo(view.top));
        expect(r.bottom, lessThanOrEqualTo(view.bottom), reason: 'câu lỗi không được khuất sau hàng nút');
        expect(t.widget<TextField>(_inDialog('Thông tin chuyển khoản', find.byType(TextField))).controller!.text,
            typed);
        expect(_enabled(t, _button('Lưu')), isTrue);

        repo.hold = Completer<void>();
        await t.tap(find.text('Lưu'));
        await t.pump();
        expect(find.text(_rejected), findsNothing, reason: 'lưu lại thì câu lỗi cũ mất đi');
        expect(find.byType(ButtonSpinner), findsOneWidget);
        // Quá 8 giây chưa có phản hồi: Firestore đã lưu trên máy, đóng hộp và báo.
        await t.pump(const Duration(seconds: 9));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
        repo.hold!.complete();
        await team.settle(t);
        expect((await _teamData(t, team))['bankInfo'], typed);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('chưa cho phép Camera: báo cách bật trong Cài đặt, nút dùng lại được', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      _fakePicker(t, (args) async => throw PlatformException(code: 'camera_access_denied'));
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      await t.tap(find.text('Chụp ảnh'));
      await t.pumpAndSettle();
      expect(find.text('Chưa cho phép dùng Camera. Vào Cài đặt › Quỹ Pickleball để bật.'), findsOneWidget);
      expect(_enabled(t, _button('Chụp ảnh')), isTrue);
    }, variant: ios);

    testWidgets('đang lấy ảnh: nút quay vòng, các nút ảnh mờ, không mở trình chọn lần nữa; xong thì lưu và báo',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, settings: {'qrImage': _png});
      final pending = Completer<String?>();
      final calls = _fakePicker(t, (args) => pending.future);
      final path = _file(base64Decode(_png2));
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      await t.tap(find.text('Đổi ảnh QR'));
      await t.pump();
      expect(calls, hasLength(1));
      expect(find.descendant(of: _button('Đổi ảnh QR'), matching: find.byType(ButtonSpinner)),
          findsOneWidget);
      expect(_enabled(t, _button('Đổi ảnh QR')), isFalse);
      expect(_enabled(t, _button('Chụp ảnh')), isFalse);
      expect(_enabled(t, _button('Xoá')), isFalse, reason: 'không xoá ảnh giữa lúc đang thay');
      await t.tap(find.text('Chụp ảnh'), warnIfMissed: false);
      await t.pump();
      expect(calls, hasLength(1), reason: 'không mở trình chọn ảnh lần nữa');

      pending.complete(path);
      await team.settle(t, rounds: 6);
      await t.pumpAndSettle();
      expect((await _teamData(t, team))['qrImage'], _png2);
      expect(find.text('Đã cập nhật ảnh QR'), findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(_enabled(t, _button('Xoá')), isTrue);
    }, variant: ios);

    testWidgets('ảnh quá 700KB: hỏi trước rồi mới mở lại trình chọn ảnh khổ nhỏ hơn', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final big = _file(List<int>.filled(ImageUtil.maxBytes + 1, 0));
      final small = _file(base64Decode(_png));
      final calls = _fakePicker(t, (args) async => (args['maxWidth'] as num) > 600 ? big : small);
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      await t.tap(find.text('Chọn ảnh QR'));
      await team.settle(t, rounds: 4);
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Ảnh lớn quá'), findsOneWidget);
      expect(calls, hasLength(1), reason: 'chưa tự mở lại trình chọn ảnh');
      await t.tap(find.text('Chọn lại'));
      await team.settle(t, rounds: 6);
      await t.pumpAndSettle();
      expect(calls, hasLength(2));
      expect(calls.last['maxWidth'], 600);
      expect((await _teamData(t, team))['qrImage'], _png);
    }, variant: ios);

    testWidgets('lưu ảnh bị từ chối: báo lỗi dễ hiểu, nút dùng lại được', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      final path = _file(base64Decode(_png));
      _fakePicker(t, (args) async => path);
      await t.pumpWidget(_app(store, const QrScreen()));
      await team.settle(t);
      await t.tap(find.text('Chọn ảnh QR'));
      await team.settle(t, rounds: 6);
      await t.pumpAndSettle();
      expect(find.text('Cần mã bảo mật quản trị để sửa'), findsOneWidget);
      expect(_enabled(t, _button('Chọn ảnh QR')), isTrue);
      expect((await _teamData(t, team))['qrImage'], isNull);
    }, variant: ios);

    testWidgets('chưa có ảnh QR, chữ AX3 trên iPhone SE: khung không tràn, chữ căn giữa, cách viền',
        (t) async {
      useDevice(t, Device.se, textScale: _ax3);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      expect(t.takeException(), isNull, reason: 'trước đây tràn 10pt');
      final text = find.textContaining('Chưa có ảnh QR');
      expect(t.widget<Text>(text).textAlign, TextAlign.center);
      final box = t.getRect(find.ancestor(of: text, matching: find.byType(Container)).first);
      final r = t.getRect(text);
      expect(r.left - box.left, greaterThanOrEqualTo(16));
      expect(box.right - r.right, greaterThanOrEqualTo(16));
      expect(r.bottom, lessThanOrEqualTo(box.bottom));
    }, variant: ios);

    testWidgets('ảnh QR không giải mã lại (nháy trắng) khi dữ liệu nhóm đổi', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, settings: {'qrImage': _png});
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      final before = t.widget<Image>(find.byType(Image));
      expect(before.gaplessPlayback, isTrue);
      // Khoá quản trị và có người nộp quỹ: màn hình vẽ lại.
      team.auth.setAdmin(false);
      await t.runAsync(() => team.teamDoc.collection('ledger').add({
            'playerId': 'p0',
            'amount': 100000,
            'type': 'deposit',
            'note': 'Nộp quỹ',
            'date': Timestamp.now(),
            'createdAt': Timestamp.now(),
          }));
      await team.settle(t);
      final after = t.widget<Image>(find.byType(Image));
      expect(identical(after.image, before.image), isTrue);
    }, variant: ios);

    testWidgets('người thường bấm Xoá ảnh QR: hỏi mã trước; có mã thì xác nhận rồi mới xoá', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, settings: {'qrImage': _png});
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      expect(_pinDialog, findsOneWidget);
      expect(find.text('Xoá ảnh QR?'), findsNothing);
      await t.tap(find.text('Huỷ'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect((await _teamData(t, team))['qrImage'], _png);

      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Xoá ảnh QR?'), findsOneWidget);
      await t.tap(_inDialog('Xoá ảnh QR?', find.text('Xoá')));
      await team.settle(t);
      await t.pumpAndSettle();
      expect((await _teamData(t, team))['qrImage'], isNull);
      expect(find.text('Chọn ảnh QR'), findsOneWidget);
    }, variant: ios);

    testWidgets('người thường bấm vào thông tin tài khoản: chép được, không bị hỏi mã; chữ rộng hết thẻ',
        (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false);
      final copied = _captureClipboard(t);
      await t.pumpWidget(team.app(const QrScreen()));
      await team.settle(t);
      final text = find.byType(SelectableText);
      expect(text, findsOneWidget, reason: 'chọn / chép được một phần, vd. chỉ số tài khoản');
      final card = t.getRect(find.ancestor(of: text, matching: find.byType(Card)));
      final r = t.getRect(text);
      expect(card.right - r.left, greaterThan(300), reason: 'trước đây chữ chỉ còn 175pt trên iPhone SE');
      expect(t.getRect(find.text('Sửa')).top, greaterThanOrEqualTo(r.bottom),
          reason: 'nút Sửa nằm dưới chữ, không chiếm bề ngang');

      await t.tap(text);
      await t.pumpAndSettle();
      expect(_pinDialog, findsNothing);
      expect(copied, [_bank]);
      expect(find.text('Đã sao chép thông tin tài khoản'), findsOneWidget);

      await t.tap(find.text('Thông tin tài khoản'));
      await t.pumpAndSettle();
      expect(copied, [_bank, _bank], reason: 'chạm chỗ khác trên thẻ cũng chép');

      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      expect(_pinDialog, findsOneWidget, reason: 'sửa vẫn cần mã quản trị');
    }, variant: ios);
  });

  // Các hộp này lưu ngay trong hộp (không đóng trước rồi mới lưu như trước):
  // mạng yếu ở sân là vòng quay tới 8 giây, các ô phải khoá suốt lúc đó.
  group('Đang lưu trong hộp lúc mạng chậm: khoá ô, bàn phím không bật lại', () {
    testWidgets(
        'Thêm loại nước (iPhone SE): chạm lại ô tên / ô giá không mở bàn phím, không sửa được; '
        'thêm đúng tên và giá đang hiện', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      await t.pumpWidget(_app(store, const DrinkTypesScreen()));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await _raiseKeyboard(t, Device.se.keyboard);
      final name = _inDialog('Thêm loại nước', find.byType(TextFormField)).first;
      final price = _inDialog('Thêm loại nước', find.byType(TextFormField)).last;
      await t.enterText(name, 'Trà chanh');
      await t.pump();
      await t.enterText(price, '10k');
      await t.pump();

      repo.hold = Completer<void>();
      // Chạm Thêm là chạm ra ngoài ô: bàn phím cụp.
      await t.tap(find.text('Thêm'));
      await t.pump();
      await setKeyboard(t, 0);
      await t.pump(const Duration(milliseconds: 300));
      await _expectLockedWhileSaving(t, 'Thêm loại nước', [name, price]);

      repo.hold!.complete();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      final added = store.drinkTypes.where((d) => d.name == 'Trà chanh').toList();
      expect(added.map((d) => d.latestPrice), [10000]);
      await _afterIosAnnouncement(t);
    }, variant: ios);

    testWidgets(
        'Đổi giá (iPhone 15, lệnh ghi vào máy ngay, máy chủ nhận chậm): chạm ô "Giá mới" không '
        'mở bàn phím, không sửa được; lưu đúng giá đang hiện', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      await t.pumpWidget(_app(store, const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await _raiseKeyboard(t, Device.iphone15.keyboard);
      final price = _inDialog('Đổi giá Revive', find.byType(TextFormField));
      await t.enterText(price, '14k');
      await t.pump();

      repo.hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      await setKeyboard(t, 0);
      await t.pump(const Duration(milliseconds: 300));
      await _expectLockedWhileSaving(t, 'Đổi giá Revive', [price]);

      repo.hold!.complete();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(store.drinkTypeById('d1')!.prices.map((p) => p.price), [12000, 14000]);
    }, variant: ios);

    testWidgets(
        'Đổi tên (iPhone SE): Xong là lưu; đang lưu thì chạm lại ô tên không mở bàn phím, không '
        'sửa được; tên đã lưu đúng là tên đang hiện', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      await t.pumpWidget(_app(store, const DrinkTypeDetailScreen(typeId: 'd1')));
      await team.settle(t);
      await t.tap(find.byTooltip('Đổi tên'));
      await t.pumpAndSettle();
      await _raiseKeyboard(t, Device.se.keyboard);
      final name = _inDialog('Đổi tên', find.byType(TextFormField));
      await t.enterText(name, 'Revive chanh');
      await t.pump();

      repo.hold = Completer<void>();
      // Hộp một ô: Xong là lưu, bàn phím cụp.
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await setKeyboard(t, 0);
      await t.pump(const Duration(milliseconds: 300));
      await _expectLockedWhileSaving(t, 'Đổi tên', [name]);

      repo.hold!.complete();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(store.drinkTypeById('d1')!.name, 'Revive chanh');
    }, variant: ios);

    testWidgets(
        'Thông tin chuyển khoản (iPhone SE): chạm lại ô không mở bàn phím, số tài khoản không sửa '
        'được giữa chừng; lưu đúng chữ đang hiện', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      await t.pumpWidget(_app(store, const QrScreen()));
      await team.settle(t);
      await t.ensureVisible(find.text('Sửa'));
      await t.pumpAndSettle();
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _raiseKeyboard(t, Device.se.keyboard);
      final field = _inDialog('Thông tin chuyển khoản', find.byType(TextField));
      const typed = 'VCB 0123456789\nNGUYEN VAN B';
      await t.enterText(field, typed);
      await t.pump();

      repo.hold = Completer<void>();
      // Ô nhiều dòng: Return là xuống dòng, chỉ nút Lưu mới lưu.
      await t.tap(find.text('Lưu'));
      await t.pump();
      await setKeyboard(t, 0);
      await t.pump(const Duration(milliseconds: 300));
      await _expectLockedWhileSaving(t, 'Thông tin chuyển khoản', [field]);

      repo.hold!.complete();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _teamData(t, team))['bankInfo'], typed);
    }, variant: ios);
  });
}
