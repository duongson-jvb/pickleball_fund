// Màn Tạo / Sửa buổi chơi và danh sách buổi trên iPhone: form luôn kiểm đủ ô
// và cuộn tới ô sai, nút chính luôn hiện (trên bàn phím, trên thanh Home),
// phím Tiếp, lưu có vòng quay / báo lỗi, lịch hạn vote của buổi cũ, ảnh đặt
// sân, khớp tên người tạo, phụ đề gọn của danh sách buổi. Đang lưu thì form
// khoá và lưu xong chỉ đóng đúng màn form; mạng yếu chỉ báo "đã lưu trên máy"
// khi lần sửa đã vào máy; dòng hướng dẫn dưới ô không khuất sau nút ghim; tiền
// và người tạo ở danh sách buổi không bị cắt.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/sessions/session_detail_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/screens/sessions/sessions_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/utils/format.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

const _creatorLabel = 'Người tạo buổi chơi *';
const _creatorError = 'Nhập người tạo buổi chơi';
const _createLabel = 'Tạo & mở vote';
const _saveLabel = 'Lưu & tính lại tiền';
const _maxHelper = 'Để trống = không giới hạn. Đủ người thì không nhận thêm vote "đi".';
const _feeHelper = 'Ưu tiên trừ quỹ chung, thiếu thì chia đều cho người chơi';

/// Ảnh PNG 1x1 hợp lệ (để ảnh đặt sân giải mã được).
const _tinyPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

Finder _field(String label) => find.widgetWithText(TextFormField, label);

EditableText _editable(WidgetTester t, Finder field) =>
    t.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));

bool _hasFocus(WidgetTester t, Finder field) => _editable(t, field).focusNode.hasFocus;

/// Nút (FilledButton / OutlinedButton / TextButton, kể cả bản .icon) chứa [label].
Finder _button(String label) => find.ancestor(
    of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));

ButtonStyleButton _buttonWidget(WidgetTester t, String label) =>
    t.widget<ButtonStyleButton>(_button(label));

/// Các mục trong danh sách gợi ý tên (form không có ListView nào khác).
Finder _suggestions() => find.descendant(of: find.byType(ListView), matching: find.byType(ListTile));

List<String> _suggestionNames(WidgetTester t) => [
      for (final e in find
          .descendant(of: find.byType(ListView), matching: find.byType(Text))
          .evaluate())
        (e.widget as Text).data ?? '',
    ];

/// Vùng nhìn thấy của form (phần cuộn, không gồm nút chính ghim ở đáy).
Rect _viewport(WidgetTester t) => t.getRect(verticalList());

void _expectInViewport(WidgetTester t, Finder f, {String? reason}) {
  final r = t.getRect(f);
  final v = _viewport(t);
  expect(r.top, greaterThanOrEqualTo(v.top - 0.5), reason: reason);
  expect(r.bottom, lessThanOrEqualTo(v.bottom + 0.5), reason: reason);
}

Future<void> _scrollFormToEnd(WidgetTester t) async {
  final pos = t.state<ScrollableState>(verticalList()).position;
  pos.jumpTo(pos.maxScrollExtent);
  await t.pump();
}

/// Đọc mọi buổi trong Firestore giả.
Future<Map<String, Session>> _allSessions(WidgetTester t, FakeTeam team) async {
  final out = <String, Session>{};
  await t.runAsync(() async {
    final q = await team.teamDoc.collection('sessions').get();
    for (final d in q.docs) {
      out[d.id] = Session.fromDoc(d);
    }
  });
  return out;
}

/// Màn trước form: để Lưu (pop) quay về được một màn, như trong app.
Widget _launcher(Widget screen) => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => screen)),
            child: const Text('Mở form'),
          ),
        ),
      ),
    );

Future<void> _openLauncher(WidgetTester t) async {
  await t.tap(find.text('Mở form'));
  await t.pumpAndSettle();
}

/// Kho dữ liệu giả lập mạng: lệnh tạo buổi ghi vào máy rồi chờ [createGate]
/// (máy chủ chưa nhận), hoặc báo lỗi; lệnh sửa buổi chờ [editGate] rồi lỗi.
class _NetRepo extends TeamRepository {
  _NetRepo(super.teamId, {super.firestore}) {
    sendBatch = FakeTeam.fakeSend;
  }

  Completer<void>? createGate;
  Object? createError;
  Completer<void>? editGate;
  Object? editError;

  /// Số lần form gửi lệnh sửa buổi.
  int editCalls = 0;

  @override
  Future<String> createSession(Session s, {String? id}) async {
    if (createError != null) throw createError!;
    final out = await super.createSession(s, id: id);
    if (createGate != null) await createGate!.future;
    return out;
  }

  @override
  Future<Session?> editSessionFresh(String id, Session? Function(Session fresh) edit,
      {bool keepRemoteVotes = true, void Function()? onSent, bool serverOnly = false}) async {
    editCalls++;
    if (editGate != null) await editGate!.future;
    if (editError != null) throw editError!;
    return super.editSessionFresh(id, edit,
        keepRemoteVotes: keepRemoteVotes, onSent: onSent, serverOnly: serverOnly);
  }
}

/// TeamStore thật trên [_NetRepo], dùng chung Firestore giả của [team].
Future<(TeamStore, _NetRepo)> _netStore(WidgetTester t, FakeTeam team) async {
  late TeamStore store;
  late _NetRepo repo;
  await t.runAsync(() async {
    repo = _NetRepo(FakeTeam.teamId, firestore: team.db);
    store = TeamStore(repo, auth: team.auth);
    for (var i = 0; i < 50 && (store.players.isEmpty || store.sessions.isEmpty); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return (store, repo);
}

/// Giống `FakeTeam.app` nhưng với [store] tự dựng.
Widget _appWith(TeamStore store, Widget home) => TeamScope(
      store: store,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        actions: appActions(),
        builder: SlowSaveBar.builder,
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

const _pickerChannel = MethodChannel('plugins.flutter.io/image_picker');

void _mockPicker(WidgetTester t, Future<Object?> Function(MethodCall call) handler) {
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_pickerChannel, handler);
  addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_pickerChannel, null));
}

String _plain(String s) => s.replaceAll('\u00A0', ' ');

/// Form báo lỗi trên iOS thì hẹn 1 giây sau mới đọc lỗi cho VoiceOver: cho
/// hẹn giờ đó chạy xong trước khi hết test.
Future<void> _drainAnnouncements(WidgetTester t) => t.pump(const Duration(seconds: 2));

/// Mất mạng cho [repo]: lệnh ghi vào được Firestore giả (bộ nhớ máy) nhưng
/// máy chủ chỉ xác nhận khi [ack] xong (hay báo lỗi khi [ack] lỗi).
void _holdAcks(TeamRepository repo, Completer<void> ack) {
  repo.sendBatch = (batch) {
    final applied = batch.commit();
    return (applied: applied, acked: applied.then((_) => ack.future));
  };
}

/// Chạy đủ khung hình cho chuyển màn xong (vòng quay chạy mãi thì
/// pumpAndSettle không bao giờ dừng).
Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 40; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Màn giữa (như màn chi tiết buổi) nằm dưới form: lưu xong không được đóng
/// nhầm nó.
Widget _middle(Widget form) => Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(title: const Text('Màn giữa')),
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => form)),
            child: const Text('Sửa'),
          ),
        ),
      ),
    );

/// Đang lưu: chạm "Ngày chơi", nút giờ chơi và "Hạn vote" như người dùng sốt
/// ruột muốn xem lại. Form đang khoá thì không được mở lịch / hộp giờ nào.
Future<void> _tapPickers(WidgetTester t) async {
  for (final (name, target) in [
    ('Ngày chơi', find.text('Ngày chơi')),
    ('giờ chơi', find.byIcon(Icons.schedule)),
    ('Hạn vote', find.text('Hạn vote')),
  ]) {
    await t.ensureVisible(target);
    await t.pump();
    await t.tap(target, warnIfMissed: false);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(DatePickerDialog), findsNothing, reason: '$name mở lịch khi đang lưu');
    expect(find.byType(TimePickerDialog), findsNothing, reason: '$name mở hộp giờ khi đang lưu');
  }
}

/// Vòng quay trên nút [label] (đang lưu).
Finder _spinner(String label) =>
    find.descendant(of: _button(label), matching: find.byType(ButtonSpinner));

/// Nút quay lại trên thanh tiêu đề của form.
Finder _formBack() =>
    find.descendant(of: find.byType(SessionFormScreen), matching: find.byType(BackButton));

/// Phần ô nhập (chỗ chạm để gõ) của ô có nhãn [label].
Rect _inputBox(WidgetTester t, String label) =>
    t.getRect(find.descendant(of: _field(label), matching: find.byType(EditableText)));

/// Bàn phím trượt lên dần trong 15 khung hình như iPhone (lúc bàn phím mở thì
/// vùng an toàn dưới đáy bằng 0).
Future<void> _raiseKeyboard(WidgetTester t, double height) async {
  final dpr = t.view.devicePixelRatio;
  for (var i = 1; i <= 15; i++) {
    final h = height * (1 - (1 - i / 15) * (1 - i / 15));
    t.view.viewInsets = FakeViewPadding(bottom: h * dpr);
    t.view.padding = FakeViewPadding(top: t.view.padding.top, bottom: 0);
    await t.pump(const Duration(milliseconds: 16));
  }
  await t.pumpAndSettle();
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

/// Phần thân của thanh báo đang hiện (không gồm lề trong suốt quanh nó).
Rect _snackRect(WidgetTester t) =>
    t.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);

/// Dòng tiền (tiền sân · tiền nước) của thẻ buổi [title] ở danh sách buổi.
String _moneyLine(WidgetTester t, String title) {
  final tile = find.ancestor(of: find.text(title), matching: find.byType(ListTile));
  final wrap = find.descendant(of: tile, matching: find.byType(Wrap));
  return [
    for (final e in find.descendant(of: wrap, matching: find.byType(Text)).evaluate())
      _plain((e.widget as Text).data ?? ''),
  ].join().trim();
}

void main() {
  setUpAll(loadAppFonts);

  late Directory tmp;
  late File bigImage;
  late File smallImage;
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('pf_session_form');
    bigImage = File('${tmp.path}/lon.jpg')..writeAsBytesSync(List<int>.filled(800 * 1024, 7));
    smallImage = File('${tmp.path}/nho.png')..writeAsBytesSync(base64Decode(_tinyPng));
  });
  tearDownAll(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('#6 bấm lưu: kiểm đủ mọi ô, cuộn tới ô sai', () {
    testWidgets('SE: thiếu người tạo, bấm Tạo ở cuối form → cuộn lên thấy lỗi, không tạo buổi', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final before = await _allSessions(t, team);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await _scrollFormToEnd(t);
      expect(t.getRect(_field(_creatorLabel)).bottom, lessThan(_viewport(t).top),
          reason: 'ô Người tạo đã cuộn khuất phía trên');
      await t.tap(find.text(_createLabel));
      await t.pumpAndSettle();
      expect(find.text(_creatorError), findsOneWidget);
      _expectInViewport(t, find.text(_creatorError), reason: 'chữ báo lỗi phải hiện trên màn hình');
      await team.settle(t);
      expect((await _allSessions(t, team)).length, before.length);
      expect(find.byType(SessionFormScreen), findsOneWidget);
      // Sửa ô sai là lỗi tự mất ngay, không phải bấm Lưu lại mới biết.
      await t.enterText(_field(_creatorLabel), 'An');
      await t.pump();
      // Chữ báo lỗi mờ dần khoảng 0,2 giây rồi mới rời khỏi cây widget.
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text(_creatorError), findsNothing);
      await _drainAnnouncements(t);
    }, variant: ios);

    testWidgets('SE chữ x2: ô Người tạo cuộn khuất vẫn được kiểm, không lưu buổi thiếu người tạo', (t) async {
      useDevice(t, Device.se, textScale: 2);
      final team = await FakeTeam.create(t);
      final before = await _allSessions(t, team);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await _scrollFormToEnd(t);
      await t.tap(find.text(_createLabel));
      await t.pumpAndSettle();
      await team.settle(t);
      expect((await _allSessions(t, team)).length, before.length, reason: 'trước đây lưu được buổi người tạo rỗng');
      _expectInViewport(t, find.text(_creatorError));
      expect(t.takeException(), isNull);
      await _drainAnnouncements(t);
    }, variant: ios);

    testWidgets('Sửa buổi cũ chưa có người tạo, có ảnh (SE): không lưu, hiện lỗi', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final d = DateTime.now().add(const Duration(days: 3));
        await teamDoc.collection('sessions').doc('sl').set({
          'title': 'Buổi cũ',
          'status': 'voting',
          'code': 3,
          'courtFee': 0,
          'courtImage': _tinyPng,
          'date': Timestamp.fromDate(DateTime(d.year, d.month, d.day, 18)),
          'createdAt': Timestamp.now(),
        });
      });
      final s = team.store.sessions.firstWhere((x) => x.id == 'sl');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s))));
      await _openLauncher(t);
      await _scrollFormToEnd(t);
      await t.tap(find.text(_saveLabel));
      await t.pumpAndSettle();
      await team.settle(t);
      expect(find.byType(SessionFormScreen), findsOneWidget, reason: 'không lưu, không đóng form');
      _expectInViewport(t, find.text(_creatorError));
      expect((await team.session(t, 'sl')).createdByName, isEmpty);
      await _drainAnnouncements(t);
    }, variant: ios);

    testWidgets('Giới hạn số người = 0: báo lỗi ngay tại ô, cuộn tới', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.enterText(_field(_creatorLabel), 'An');
      await t.enterText(_field('Giới hạn số người chơi'), '0');
      await t.tapAt(t.getCenter(find.text('Tạo buổi chơi')));
      await t.pumpAndSettle();
      await _scrollFormToEnd(t);
      await t.tap(find.text(_createLabel));
      await t.pumpAndSettle();
      _expectInViewport(t, find.text('Nhập số nguyên dương hoặc để trống'));
      await _drainAnnouncements(t);
    }, variant: ios);
  });

  group('#7 kéo form và danh sách gợi ý Người tạo', () {
    testWidgets('vuốt danh sách gợi ý: danh sách vẫn mở, bàn phím vẫn còn (SE)', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.tap(_field(_creatorLabel));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pump();
      expect(_suggestions(), findsWidgets);
      await t.drag(find.byType(ListView), const Offset(0, -60));
      await t.pump();
      expect(_suggestions(), findsWidgets, reason: 'danh sách vẫn mở');
      expect(t.testTextInput.isVisible, isTrue, reason: 'bàn phím không bị cất');
      expect(_hasFocus(t, _field(_creatorLabel)), isTrue);
    }, variant: ios);

    testWidgets('kéo form bắt đầu ngay trên ô đang gõ: cất bàn phím, danh sách không trôi theo', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.tap(_field(_creatorLabel));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pump();
      expect(_suggestions(), findsWidgets);
      await t.dragFrom(t.getCenter(_field(_creatorLabel)), const Offset(0, -150));
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isFalse, reason: 'kéo form là cất bàn phím');
      expect(_suggestions(), findsNothing, reason: 'danh sách đóng chứ không trôi tách khỏi ô');
    }, variant: ios);
  });

  group('#28 lưu: vòng quay, báo lỗi, mất mạng', () {
    testWidgets('tạo buổi: lưu xong mở màn chi tiết buổi mới, đúng dữ liệu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final before = await _allSessions(t, team);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.enterText(_field('Tiêu đề (VD: Thứ 7 sân A)'), 'Tối thứ 3');
      await t.enterText(_field(_creatorLabel), 'An');
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '450k');
      await t.tap(find.text(_createLabel));
      await team.settle(t, rounds: 6);
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionDetailScreen), findsOneWidget);
      final added = (await _allSessions(t, team)).values.where((s) => !before.containsKey(s.id)).toList();
      expect(added, hasLength(1));
      expect(added.single.title, 'Tối thứ 3');
      expect(added.single.courtFee, 450000);
      expect(added.single.createdByName, 'An');
      expect(added.single.createdById, 'p0');
      expect(added.single.status, SessionStatus.voting);
    }, variant: ios);

    testWidgets('tạo buổi khi mạng treo: nút có vòng quay; quá 8 giây vẫn mở buổi, báo đã lưu trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.createGate = Completer<void>();
      addTearDown(() => repo.createGate!.complete());
      await t.pumpWidget(_appWith(store, const SessionFormScreen()));
      await team.settle(t);
      await t.enterText(_field(_creatorLabel), 'Bình');
      await t.tap(find.text(_createLabel));
      await team.settle(t);
      expect(find.descendant(of: _button(_createLabel), matching: find.byType(ButtonSpinner)), findsOneWidget);
      expect(_buttonWidget(t, _createLabel).onPressed, isNull, reason: 'khoá nút, không tạo trùng');
      expect(find.byType(SessionDetailScreen), findsNothing);
      await t.pump(const Duration(seconds: 9));
      await team.settle(t);
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionDetailScreen), findsOneWidget);
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
    }, variant: ios);

    testWidgets('tạo buổi lỗi máy chủ: báo lỗi dễ hiểu, ở lại form, bấm lại được', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.createError = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
      await t.pumpWidget(_appWith(store, const SessionFormScreen()));
      await team.settle(t);
      await t.enterText(_field(_creatorLabel), 'Bình');
      await t.tap(find.text(_createLabel));
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsOneWidget);
      expect(_buttonWidget(t, _createLabel).onPressed, isNotNull);
      expect(find.byType(ButtonSpinner), findsNothing);
    }, variant: ios);

    testWidgets('sửa buổi: đang lưu có vòng quay; lỗi thì báo, không im lặng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo
        ..editGate = Completer<void>()
        ..editError = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.tap(find.text(_saveLabel));
      await t.pump();
      expect(find.descendant(of: _button(_saveLabel), matching: find.byType(ButtonSpinner)), findsOneWidget);
      expect(_buttonWidget(t, _saveLabel).onPressed, isNull);
      repo.editGate!.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsOneWidget);
      expect(_buttonWidget(t, _saveLabel).onPressed, isNotNull);
    }, variant: ios);

    testWidgets('sửa buổi thành công: lưu tiền sân mới, đóng form', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500.000');
      await t.tap(find.text(_saveLabel));
      await team.settle(t, rounds: 8);
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionFormScreen), findsNothing);
      final saved = await team.session(t, 's1');
      expect(saved.courtFee, 500000);
      expect(saved.createdByName, 'Bình');
      expect(saved.createdById, 'p1');
    }, variant: ios);
  });

  group('#88 ảnh đặt sân', () {
    testWidgets('Chụp khi chưa cho phép Camera: báo cách bật trong Cài đặt', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      _mockPicker(t, (call) async => throw PlatformException(code: 'camera_access_denied'));
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.ensureVisible(find.text('Chụp'));
      await t.pumpAndSettle();
      await t.tap(find.text('Chụp'));
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Chưa cho phép dùng Camera'), findsOneWidget);
      expect(find.textContaining('Cài đặt'), findsOneWidget);
      expect(_buttonWidget(t, 'Chụp').onPressed, isNotNull, reason: 'nút trở lại bình thường');
    }, variant: ios);

    testWidgets('ảnh quá 700KB: hỏi trước khi chọn lại; đang mở trình chọn thì nút có vòng quay', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final calls = <MethodCall>[];
      final gate = Completer<void>();
      _mockPicker(t, (call) async {
        calls.add(call);
        if (calls.length == 1) {
          await gate.future;
          return bigImage.path;
        }
        return smallImage.path;
      });
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.ensureVisible(find.text('Chọn ảnh'));
      await t.pumpAndSettle();
      await t.tap(find.text('Chọn ảnh'));
      await t.pump();
      expect(find.descendant(of: _button('Chọn ảnh'), matching: find.byType(ButtonSpinner)), findsOneWidget);
      expect(_buttonWidget(t, 'Chụp').onPressed, isNull, reason: 'không mở hai trình chọn ảnh cùng lúc');
      gate.complete();
      for (var i = 0; i < 10 && find.text('Ảnh lớn quá').evaluate().isEmpty; i++) {
        await team.settle(t);
      }
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Ảnh lớn quá'), findsOneWidget, reason: 'nói lý do trước khi mở lại trình chọn');
      expect(calls, hasLength(1));
      await t.tap(find.text('Chọn lại'));
      for (var i = 0; i < 10 && find.byType(Base64Image).evaluate().isEmpty; i++) {
        await team.settle(t);
      }
      expect(calls, hasLength(2));
      expect(find.byType(Base64Image), findsOneWidget);
      expect(find.text('Đổi ảnh'), findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);
    }, variant: ios);
  });

  group('#89 lịch Hạn vote', () {
    for (final (name, id) in [
      ('sửa buổi đã chơi 5 ngày trước', 's0'),
      ('buổi sắp tới nhưng hạn vote cũ từ 3 ngày trước', 'sd'),
    ]) {
      testWidgets('$name: mở lịch không lỗi, chọn được ngày', (t) async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
          final now = DateTime.now();
          final d = now.add(const Duration(days: 2));
          await teamDoc.collection('sessions').doc('sd').set({
            'title': 'Hạn cũ',
            'status': 'voting',
            'code': 9,
            'courtFee': 0,
            'createdByName': 'An',
            'createdById': 'p0',
            'date': Timestamp.fromDate(DateTime(d.year, d.month, d.day, 18)),
            'voteDeadline': Timestamp.fromDate(now.subtract(const Duration(days: 3))),
            'createdAt': Timestamp.now(),
          });
        });
        final s = (await team.session(t, id));
        await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s))));
        await _openLauncher(t);
        await t.tap(find.text('Hạn vote'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byType(DatePickerDialog), findsOneWidget);
        await t.tap(find.text('OK'));
        await t.pumpAndSettle();
        expect(find.byType(TimePickerDialog), findsOneWidget, reason: 'chọn được ngày, sang chọn giờ');
        await t.tap(find.text('OK'));
        await t.pumpAndSettle();
        expect(find.byType(TimePickerDialog), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  group('#90 + Ghi chú: nút chính luôn bấm được', () {
    testWidgets('iPhone 15: nút chính nằm trên thanh Home, không đè nội dung form', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      final homeTop = Device.iphone15.size.height - Device.iphone15.bottom;
      final btn = t.getRect(_button(_createLabel));
      expect(btn.bottom, lessThanOrEqualTo(homeTop));
      expect(btn.top, greaterThanOrEqualTo(_viewport(t).bottom), reason: 'nút nằm ngoài phần cuộn');
      await _scrollFormToEnd(t);
      expect(t.getRect(_button(_createLabel)), btn, reason: 'cuộn form nút không chạy');
    }, variant: ios);

    testWidgets('đang gõ ô giữa form (SE): nút chính vẫn hiện ngay trên bàn phím, bấm được', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.tap(_field('Giới hạn số người chơi'));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      final keyboardTop = Device.se.size.height - Device.se.keyboard;
      final btn = t.getRect(_button(_createLabel));
      expect(btn.bottom, lessThanOrEqualTo(keyboardTop));
      expect(btn.top, greaterThanOrEqualTo(_viewport(t).bottom));
      await t.tap(find.text(_createLabel));
      await t.pumpAndSettle();
      expect(find.text(_creatorError), findsOneWidget, reason: 'bấm được nút mà không phải cất bàn phím trước');
      await _drainAnnouncements(t);
    }, variant: ios);

    testWidgets('đang gõ Ghi chú (SE): ô Ghi chú và nút chính đều nằm trên bàn phím, bấm được ngay', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.ensureVisible(_field('Ghi chú'));
      await t.pumpAndSettle();
      await t.tap(_field('Ghi chú'));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(_hasFocus(t, _field('Ghi chú')), isTrue);
      final keyboardTop = Device.se.size.height - Device.se.keyboard;
      final btn = t.getRect(_button(_createLabel));
      expect(btn.bottom, lessThanOrEqualTo(keyboardTop), reason: 'nút không bị bàn phím che');
      _expectInViewport(t, _field('Ghi chú'), reason: 'cả hai dòng ô Ghi chú đều thấy');
      // Bấm nút ngay lúc đang gõ: chưa có người tạo → cuộn lên báo lỗi.
      await t.tap(find.text(_createLabel));
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isFalse);
      expect(find.text(_creatorError), findsOneWidget);
      await _drainAnnouncements(t);
    }, variant: ios);
  });

  group('#91 phím Tiếp / Xong và bàn phím từng ô', () {
    testWidgets('Tiêu đề → Người tạo; Giới hạn → Địa điểm → Tiền sân → Ghi chú (Xong)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);

      final title = _field('Tiêu đề (VD: Thứ 7 sân A)');
      await t.showKeyboard(title);
      // Bàn phím thật đang mở: ô kế tiếp có thể còn khuất dưới bàn phím.
      await setKeyboard(t, Device.iphone15.keyboard);
      await t.pumpAndSettle();
      expect(_editable(t, title).textInputAction, TextInputAction.next);
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_hasFocus(t, _field(_creatorLabel)), isTrue, reason: 'Tiếp từ Tiêu đề sang Người tạo');
      expect(_editable(t, _field(_creatorLabel)).textInputAction, TextInputAction.done);

      final max = _field('Giới hạn số người chơi');
      await t.showKeyboard(max);
      expect(_editable(t, max).keyboardType, TextInputType.number);
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      final location = _field('Địa điểm / sân');
      expect(_hasFocus(t, location), isTrue);
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      final fee = _field('Tiền sân (có thể nhập sau)');
      expect(_hasFocus(t, fee), isTrue);
      expect(_editable(t, fee).keyboardType, AmountField.keyboardType,
          reason: 'bàn phím có phím Tiếp và chữ (450k, 1tr)');
      expect(_editable(t, fee).autocorrect, isFalse);
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      final note = _field('Ghi chú');
      expect(_hasFocus(t, note), isTrue, reason: 'Tiếp từ Tiền sân sang Ghi chú (bỏ qua nút ảnh)');
      expect(_editable(t, note).textInputAction, TextInputAction.done);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(t.testTextInput.isVisible, isFalse, reason: 'Xong ở ô cuối là cất bàn phím');
    }, variant: ios);

    testWidgets('Giới hạn số người chỉ nhận chữ số; Tiền sân gõ sai thì báo, không lưu thầm', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final before = await _allSessions(t, team);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.enterText(_field('Giới hạn số người chơi'), '1a2-');
      expect(find.text('12'), findsOneWidget);
      await t.enterText(_field(_creatorLabel), 'An');
      for (final bad in ['-50k', 'abc']) {
        await t.enterText(_field('Tiền sân (có thể nhập sau)'), bad);
        await t.tap(find.text(_createLabel));
        await t.pumpAndSettle();
        expect(find.text('Nhập số tiền hợp lệ (vd. 450k) hoặc để trống'), findsOneWidget, reason: bad);
      }
      await team.settle(t);
      expect((await _allSessions(t, team)).length, before.length);
      // Để 0 = chưa có tiền sân: lưu được.
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '0');
      await t.tap(find.text(_createLabel));
      await team.settle(t, rounds: 6);
      await t.pump(const Duration(seconds: 1));
      final added = (await _allSessions(t, team)).values.where((s) => !before.containsKey(s.id)).toList();
      expect(added, hasLength(1));
      expect(added.single.courtFee, 0);
      expect(added.single.maxPlayers, 12);
    }, variant: ios);
  });

  testWidgets('#92 dòng hướng dẫn dưới ô không bị cắt "…" (SE, chữ mặc định và chữ lớn)', (t) async {
    for (final scale in [1.0, 1.35]) {
      useDevice(t, Device.se, textScale: scale);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(SessionFormScreen(key: ValueKey(scale))));
      await team.settle(t);
      for (final helper in [_maxHelper, _feeHelper, 'Chọn từ danh sách hoặc gõ tên']) {
        final p = t.renderObject<RenderParagraph>(find.text(helper, skipOffstage: false));
        expect(p.didExceedMaxLines, isFalse, reason: '$helper @x$scale');
      }
      expect(t.takeException(), isNull);
    }
  }, variant: ios);

  for (final dev in [Device.se, Device.iphone15]) {
    testWidgets('chữ trợ năng lớn nhất x3.1 (${dev.name}): dòng hướng dẫn dưới ô không bị cắt "…"', (t) async {
      useDevice(t, dev, textScale: 3.1);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      for (final helper in [_maxHelper, _feeHelper, 'Chọn từ danh sách hoặc gõ tên']) {
        final p = t.renderObject<RenderParagraph>(find.text(helper, skipOffstage: false));
        expect(p.didExceedMaxLines, isFalse, reason: helper);
      }
      expect(t.takeException(), isNull);
    }, variant: ios);
  }

  group('critic-1 khớp tên Người tạo khi lưu', () {
    for (final (typed, name, id) in [
      ('binh', 'Bình', 'p1'), // gõ Telex chưa bỏ dấu, không chọn từ danh sách
      ('BÌNH', 'Bình', 'p1'),
      ('duc', 'duc', ''), // Đức và Dục cùng khớp không dấu: không đoán
      ('Hùng', 'Hùng', ''), // tên ngoài danh sách: giữ chữ đã gõ
    ]) {
      testWidgets('gõ "$typed" → lưu "$name" ${id.isEmpty ? 'không id' : 'id $id'}', (t) async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
          await teamDoc.collection('players').doc('pd').set({
            'name': 'Dục',
            'active': true,
            'createdAt': Timestamp.now(),
          });
        });
        final before = await _allSessions(t, team);
        await t.pumpWidget(team.app(const SessionFormScreen()));
        await team.settle(t);
        await t.enterText(_field(_creatorLabel), typed);
        await t.tap(find.text(_createLabel));
        await team.settle(t, rounds: 6);
        await t.pump(const Duration(seconds: 1));
        final added = (await _allSessions(t, team)).values.where((s) => !before.containsKey(s.id)).toList();
        expect(added, hasLength(1));
        expect(added.single.createdByName, name);
        expect(added.single.createdById, id);
      }, variant: ios);
    }
  });

  testWidgets('critic-2 danh sách Người tạo xếp theo vần (Đ cạnh D), không có người đã ngưng', (t) async {
    useDevice(t, Device.iphone15);
    final team = await FakeTeam.create(t);
    await t.pumpWidget(team.app(const SessionFormScreen()));
    await team.settle(t);
    await t.tap(_field(_creatorLabel));
    await t.pump();
    expect(_suggestionNames(t).take(5), ['An', 'Ánh', 'Bình', 'Cường', 'Đức']);
    await t.enterText(_field(_creatorLabel), 'tam');
    await t.pump();
    expect(_suggestions(), findsNothing, reason: 'Lê Văn Tám đã ngưng, không có trong gợi ý');
  }, variant: ios);

  group('#93 danh sách buổi', () {
    Future<FakeTeam> seed(WidgetTester t, {int extraClosed = 0}) => FakeTeam.create(t, extra: (db, teamDoc) async {
          final now = DateTime.now();
          // Buổi đã chốt không đặt tên, có người đính kèm và khách.
          await teamDoc.collection('sessions').doc('sc').set({
            'title': '',
            'status': 'closed',
            'code': 4,
            'courtFee': 0,
            'votes': {'p0': true, 'p1': true},
            'playerIds': ['p0', 'p1'],
            'companions': {'p1': 1},
            'guestCount': 2,
            'date': Timestamp.fromDate(now.subtract(const Duration(days: 3))),
            'createdAt': Timestamp.fromDate(now.subtract(const Duration(days: 4))),
          });
          for (var i = 0; i < extraClosed; i++) {
            await teamDoc.collection('sessions').doc('x$i').set({
              'title': 'Buổi cũ số $i',
              'status': 'closed',
              'code': 10 + i,
              'courtFee': 0,
              'date': Timestamp.fromDate(now.subtract(Duration(days: 10 + i))),
              'createdAt': Timestamp.fromDate(now.subtract(Duration(days: 11 + i))),
            });
          }
        });

    List<String> tileTexts(WidgetTester t, String title) => [
          for (final e in find
              .descendant(
                  of: find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
                  matching: find.byType(Text))
              .evaluate())
            _plain((e.widget as Text).data ?? ''),
        ];

    testWidgets(
        'phụ đề: dòng 1 trạng thái + hạn vote, dòng 2 ngày · sân · người tạo, dòng 3 tiền; '
        'không lặp ngày; đếm suất', (t) async {
      useDevice(t, Device.iphone15);
      final team = await seed(t);
      await t.pumpWidget(team.app(const SessionsScreen()));
      await team.settle(t);
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      final s2 = team.store.sessions.firstWhere((s) => s.id == 's2');
      final s0 = team.store.sessions.firstWhere((s) => s.id == 's0');
      final sc = team.store.sessions.firstWhere((s) => s.id == 'sc');

      final b1 = tileTexts(t, '[B1] Tối thứ 5 sân Cầu Giấy');
      expect(b1, containsAllInOrder([
        'Đang vote 5/8 · hạn 18:00',
        '${fmtWeekday(s1.date)} · Sân Cầu Giấy, số 1 Trần Đăng Ninh · Tạo bởi Bình',
        'Sân 450.000đ',
      ]));
      expect(tileTexts(t, '[B2] Chủ nhật'), containsAllInOrder([
        'Đang vote 1 suất · hạn 18:00',
        '${fmtWeekday(s2.date)} · Tạo bởi An',
        'Sân 300.000đ',
      ]));
      expect(tileTexts(t, 'Chiều t7 tuần trước'),
          containsAllInOrder(['Đã chốt 6 suất', fmtWeekday(s0.date)]));
      expect(_moneyLine(t, 'Chiều t7 tuần trước'), 'Sân 400.000đ · Nước 39.000đ');
      // Buổi không tên: tiêu đề là ngày, phụ đề không lặp ngày; 2 người + 1
      // đính kèm = 3 suất (khớp "Người đi (3)" ở màn chi tiết).
      final untitled = tileTexts(t, fmtWeekday(sc.date));
      expect(untitled, contains('Đã chốt 3 suất + 2 khách'));
      expect(untitled.where((x) => x.contains(fmtWeekday(sc.date))), hasLength(1));

      // Trạng thái (chữ ngắn tự sinh) có giới hạn dòng. Dòng ngày · sân · người
      // tạo và dòng tiền thì không: không bao giờ bị cắt "…".
      final titles = {
        '[B1] Tối thứ 5 sân Cầu Giấy',
        '[B2] Chủ nhật',
        'Chiều t7 tuần trước',
        fmtWeekday(sc.date),
      };
      for (final e in find.descendant(of: find.byType(ListTile), matching: find.byType(Text)).evaluate()) {
        final text = e.widget as Text;
        final data = _plain(text.data ?? '');
        if (titles.contains(text.data)) continue;
        final status = data.startsWith('Đang vote') || data.startsWith('Đã chốt');
        expect(text.maxLines, status ? isNotNull : isNull, reason: data);
      }
    }, variant: ios);

    testWidgets('SE chữ mặc định: dòng trạng thái vừa một dòng, không mất giờ hạn vote', (t) async {
      useDevice(t, Device.se);
      final team = await seed(t);
      await t.pumpWidget(team.app(const SessionsScreen()));
      await team.settle(t);
      final tile = find.ancestor(of: find.text('[B1] Tối thứ 5 sân Cầu Giấy'), matching: find.byType(ListTile));
      final sub = find.descendant(
          of: tile,
          matching: find.byWidgetPredicate((w) => w is Text && _plain(w.data ?? '').contains('Đang vote')));
      final p = t.renderObject<RenderParagraph>(sub);
      // Dàn lại đúng chữ, đúng bề rộng của phụ đề để biết dòng đầu chứa gì.
      final tp = TextPainter(text: p.text, textDirection: TextDirection.ltr, textScaler: p.textScaler)
        ..layout(maxWidth: p.size.width);
      addTearDown(tp.dispose);
      final text = p.text.toPlainText();
      final first = tp.getLineBoundary(const TextPosition(offset: 0));
      expect(_plain(text.substring(first.start, first.end)).trim(), 'Đang vote 5/8 · hạn 18:00');
    }, variant: ios);

    for (final scale in [1.35, 2.0]) {
      testWidgets('SE chữ x$scale: thẻ không tràn', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await seed(t);
        await t.pumpWidget(team.app(const SessionsScreen()));
        await team.settle(t);
        expect(t.takeException(), isNull);
        await t.scrollUntilVisible(find.text('Chiều t7 tuần trước'), 200, scrollable: verticalList());
        await t.pump();
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('cuộn hết danh sách (iPhone 15): thẻ cuối không bị nút "Tạo buổi / vote" che', (t) async {
      useDevice(t, Device.iphone15);
      final team = await seed(t, extraClosed: 8);
      await t.pumpWidget(team.app(const SessionsScreen()));
      await team.settle(t);
      final pos = t.state<ScrollableState>(verticalList()).position;
      expect(pos.maxScrollExtent, greaterThan(0));
      pos.jumpTo(pos.maxScrollExtent);
      await t.pump();
      final lastCard = t.getRect(find.byType(Card).last);
      final fab = t.getRect(find.byType(FloatingActionButton));
      expect(lastCard.bottom, lessThanOrEqualTo(fab.top));
    }, variant: ios);

    testWidgets('người thường bấm "Tạo buổi / vote": hỏi mã trước, chưa mở form', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const SessionsScreen()));
      await team.settle(t);
      await t.tap(find.text('Tạo buổi / vote'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsNothing);
    }, variant: ios);
  });

  group('khớp tên Người tạo: gõ đủ dấu là tên đã chọn', () {
    for (final (typed, name, id) in [
      ('Cương', 'Cương', ''), // tên khác "Cường" (p2): không đổi thành người khác
      ('cuong', 'Cường', 'p2'), // chưa bỏ dấu: vẫn ra đúng người
    ]) {
      testWidgets('tạo buổi, gõ "$typed" → lưu "$name" ${id.isEmpty ? 'không id' : 'id $id'}', (t) async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t);
        final before = await _allSessions(t, team);
        await t.pumpWidget(team.app(const SessionFormScreen()));
        await team.settle(t);
        await t.enterText(_field(_creatorLabel), typed);
        await t.tap(find.text(_createLabel));
        await team.settle(t, rounds: 6);
        await t.pump(const Duration(seconds: 1));
        final added = (await _allSessions(t, team)).values.where((s) => !before.containsKey(s.id)).toList();
        expect(added, hasLength(1));
        expect(added.single.createdByName, name);
        expect(added.single.createdById, id);
      }, variant: ios);
    }

    testWidgets('sửa tiền sân buổi do khách "Cương" tạo: người tạo giữ nguyên, không thành "Cường"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final d = DateTime.now().add(const Duration(days: 3));
        await teamDoc.collection('sessions').doc('sx').set({
          'title': 'Buổi của Cương',
          'status': 'voting',
          'code': 5,
          'courtFee': 0,
          'createdByName': 'Cương',
          'createdById': '',
          'date': Timestamp.fromDate(DateTime(d.year, d.month, d.day, 18)),
          'createdAt': Timestamp.now(),
        });
      });
      final s = team.store.sessions.firstWhere((x) => x.id == 'sx');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '300k');
      await t.tap(find.text(_saveLabel));
      await team.settle(t, rounds: 8);
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionFormScreen), findsNothing);
      final saved = await team.session(t, 'sx');
      expect(saved.courtFee, 300000);
      expect(saved.createdByName, 'Cương');
      expect(saved.createdById, '');
    }, variant: ios);

    testWidgets('sửa buổi không đụng ô Người tạo (người tạo đã đổi tên trong danh sách): giữ nguyên tên và mã',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        await teamDoc.collection('players').doc('p1').update({'name': 'Bình Nguyễn'});
      });
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      expect((s1.createdByName, s1.createdById), ('Bình', 'p1'));
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '480k');
      await t.tap(find.text(_saveLabel));
      await team.settle(t, rounds: 8);
      await t.pump(const Duration(seconds: 1));
      final saved = await team.session(t, 's1');
      expect(saved.courtFee, 480000);
      expect(saved.createdByName, 'Bình');
      expect(saved.createdById, 'p1', reason: 'trước đây mất mã người tạo chỉ vì sửa tiền sân');
    }, variant: ios);
  });

  group('danh sách buổi: buổi có tiêu đề luôn thấy ngày chơi', () {
    Future<FakeTeam> seedLong(WidgetTester t) => FakeTeam.create(t, extra: (db, teamDoc) async {
          final now = DateTime.now();
          final play = DateTime(now.year, now.month, now.day, 18).add(const Duration(days: 4));
          // Giới hạn 2 chữ số, 10 người đi, hạn vote tối hôm trước: dòng trạng
          // thái dài nhất ("Đang vote 10/12 · hạn 21:00 <ngày>").
          await teamDoc.collection('sessions').doc('s12').set({
            'title': 'Tối thứ 6 sân Mỹ Đình',
            'status': 'voting',
            'code': 3,
            'courtFee': 500000,
            'maxPlayers': 12,
            'location': 'Sân Mỹ Đình',
            'votes': {for (var i = 0; i < 10; i++) 'p$i': true},
            'voteTimes': {for (var i = 0; i < 10; i++) 'p$i': Timestamp.fromDate(now)},
            'date': Timestamp.fromDate(play),
            'voteDeadline': Timestamp.fromDate(play.subtract(const Duration(hours: 21))),
            'createdAt': Timestamp.fromDate(now),
          });
        });

    for (final (dev, scale) in [
      (Device.se, 1.0),
      (Device.se, 1.35),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.iphone15, 1.35),
    ]) {
      testWidgets('${dev.name} chữ x$scale', (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await seedLong(t);
        await t.pumpWidget(team.app(const SessionsScreen()));
        await team.settle(t);
        for (final (id, title) in [
          ('s12', '[B3] Tối thứ 6 sân Mỹ Đình'),
          ('s1', '[B1] Tối thứ 5 sân Cầu Giấy'),
          ('s0', 'Chiều t7 tuần trước'),
        ]) {
          await t.scrollUntilVisible(find.text(title), 120, scrollable: verticalList());
          await t.pump();
          final s = team.store.sessions.firstWhere((x) => x.id == id);
          final day = _plain(fmtWeekday(s.date));
          final tile = find.ancestor(of: find.text(title), matching: find.byType(ListTile));
          final withDay = find.descendant(
              of: tile, matching: find.byWidgetPredicate((w) => w is Text && _plain(w.data ?? '').contains(day)));
          expect(withDay, findsOneWidget, reason: id);
          expect(_shownText(t, withDay), contains(day), reason: '$id: ngày chơi bị cắt mất');
        }
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  group('sửa buổi: qua kho chung, mất mạng không quay mãi, không lưu hai lần', () {
    testWidgets('bấm Lưu: màn chi tiết (đọc qua kho) thấy ngay; mất mạng quá 8 giây thì đóng form, báo đã lưu trên máy',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      expect(team.store.sessionView('s1')!.courtFee, 500000, reason: 'hiện ngay, chưa cần máy chủ');
      expect(team.store.isSavingSession('s1'), isTrue);
      await team.settle(t, rounds: 6);
      expect(find.descendant(of: _button(_saveLabel), matching: find.byType(ButtonSpinner)), findsOneWidget);
      expect((await team.session(t, 's1')).courtFee, 500000, reason: 'đã ghi vào bộ nhớ máy');
      await t.pump(const Duration(seconds: 9));
      await team.settle(t);
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionFormScreen), findsNothing, reason: 'trước đây vòng quay chạy mãi, không báo gì');
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      // Có mạng lại: lần sửa được gửi, không báo lỗi gì thêm.
      team.goOnline();
      await team.settle(t, rounds: 4);
      expect(team.store.isSavingSession('s1'), isFalse);
      expect((await team.session(t, 's1')).courtFee, 500000);
      expect(find.textContaining('Không lưu được'), findsNothing);
    }, variant: ios);

    testWidgets(
        'đã vào máy, máy chủ chưa nhận quá 8 giây rồi từ chối: form đã đóng nhưng lỗi vẫn '
        'được báo', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      final ack = Completer<void>();
      _holdAcks(repo, ack);
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await team.settle(t, rounds: 6);
      expect(store.hasUnsentEdits('s1'), isFalse, reason: 'lần sửa đã vào bộ nhớ máy');
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionFormScreen), findsNothing);
      expect(find.text(savedOnDevice), findsOneWidget);
      ack.completeError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Không lưu được thông tin buổi chơi: Cần mã bảo mật quản trị để sửa'), findsOneWidget);
    }, variant: ios);

    testWidgets('mất mạng, bấm quay lại khi đang lưu: vẫn được báo đã lưu trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await team.settle(t, rounds: 4);
      await t.tap(find.byType(BackButton));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(SessionFormScreen), findsNothing);
      await t.pump(const Duration(seconds: 9));
      await t.pump();
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget,
          reason: 'người dùng không biết lần sửa có được giữ không');
      expect(team.store.sessionView('s1')!.courtFee, 500000);
      team.goOnline();
      await team.settle(t, rounds: 4);
    }, variant: ios);

    testWidgets('bấm "Lưu & tính lại tiền" hai lần liền: chỉ lưu một lần', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      final center = t.getCenter(find.text(_saveLabel));
      await t.tapAt(center);
      await t.tapAt(center);
      await team.settle(t, rounds: 8);
      await t.pump(const Duration(seconds: 1));
      expect(repo.editCalls, 1);
      expect(find.byType(SessionFormScreen), findsNothing);
      expect((await team.session(t, 's1')).courtFee, 500000);
    }, variant: ios);
  });

  group('kéo trong ô đang gõ không cất bàn phím (kéo form thì cất)', () {
    const longNote = 'Sân số 3 tầng 2, mang thêm bóng mới. Ai đến trước lấy chìa khoá ở phòng bảo vệ, '
        'nhớ trả lại trước 21h. Gửi xe ở cổng sau, vé tháng dùng được.';

    testWidgets('SE: Ghi chú dài, vuốt trong ô để xem lại dòng trên: vẫn gõ tiếp được', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      final note = _field('Ghi chú');
      await t.ensureVisible(note);
      await t.pumpAndSettle();
      await t.tap(note);
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(note, longNote);
      await t.pumpAndSettle();
      final inner = t.state<ScrollableState>(find.descendant(of: note, matching: find.byType(Scrollable))).position;
      expect(inner.maxScrollExtent, greaterThan(0), reason: 'ghi chú dài hơn 2 dòng: ô tự cuộn bên trong');
      final before = inner.pixels;
      await t.dragFrom(t.getCenter(note), const Offset(0, 30));
      await t.pumpAndSettle();
      expect(inner.pixels, lessThan(before), reason: 'chữ trong ô đã cuộn');
      expect(_hasFocus(t, note), isTrue, reason: 'vuốt chữ trong ô mà bàn phím bị cất');
      expect(t.testTextInput.isVisible, isTrue);
    }, variant: ios);

    testWidgets('SE: kéo form từ chỗ không phải ô nhập: cất bàn phím', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      final title = _field('Tiêu đề (VD: Thứ 7 sân A)');
      await t.tap(title);
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.dragFrom(t.getCenter(find.text('Hạn vote')), const Offset(0, -80));
      await t.pumpAndSettle();
      expect(_hasFocus(t, title), isFalse);
      expect(t.testTextInput.isVisible, isFalse);
    }, variant: ios);
  });

  group('ảnh đặt sân và nút chính', () {
    testWidgets('đang lấy ảnh vừa chọn: nút Tạo khoá tới khi có ảnh, buổi lưu kèm ảnh', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final gate = Completer<void>();
      _mockPicker(t, (call) async {
        // iOS: trình chọn đã đóng, còn đang tải / thu nhỏ ảnh (ảnh iCloud: vài giây).
        await gate.future;
        return smallImage.path;
      });
      final before = await _allSessions(t, team);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      await t.enterText(_field(_creatorLabel), 'An');
      await t.ensureVisible(find.text('Chọn ảnh'));
      await t.pumpAndSettle();
      await t.tap(find.text('Chọn ảnh'));
      await t.pump();
      expect(_buttonWidget(t, _createLabel).onPressed, isNull, reason: 'lưu lúc này là mất ảnh vừa chọn');
      await t.tap(find.text(_createLabel), warnIfMissed: false);
      await team.settle(t);
      expect((await _allSessions(t, team)).length, before.length);
      gate.complete();
      for (var i = 0; i < 10 && find.byType(Base64Image).evaluate().isEmpty; i++) {
        await team.settle(t);
      }
      expect(find.byType(Base64Image), findsOneWidget);
      expect(_buttonWidget(t, _createLabel).onPressed, isNotNull);
      await t.tap(find.text(_createLabel));
      await team.settle(t, rounds: 6);
      await t.pump(const Duration(seconds: 1));
      final added = (await _allSessions(t, team)).values.where((s) => !before.containsKey(s.id)).toList();
      expect(added, hasLength(1));
      expect(added.single.courtImageBase64, isNotNull, reason: 'ảnh vừa chọn được lưu cùng buổi');
    }, variant: ios);

    testWidgets('đang lưu: không đổi / chụp / xoá ảnh được nữa (ảnh mới sẽ không được lưu)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        await teamDoc.collection('sessions').doc('s1').update({'courtImage': _tinyPng});
      });
      final (store, repo) = await _netStore(t, team);
      repo.editGate = Completer<void>();
      addTearDown(() => repo.editGate!.complete());
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.tap(find.text(_saveLabel));
      await t.pump();
      for (final label in ['Đổi ảnh', 'Chụp', 'Xoá ảnh']) {
        expect(_buttonWidget(t, label).onPressed, isNull, reason: label);
      }
      await t.pump(const Duration(seconds: 9));
      await t.pump();
    }, variant: ios);
  });

  group('phím Tiếp khi bàn phím đang mở: sang đúng ô kế tiếp, không nhảy vào nút ghim', () {
    for (final (dev, scale) in [
      (Device.se, 1.0),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.iphone15, 1.35),
    ]) {
      testWidgets('${dev.name} chữ x$scale', (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const SessionFormScreen()));
        await team.settle(t);

        // Mỗi cặp: chạm ô [from] (bàn phím đang cất) như người dùng, bàn phím
        // trượt lên, bấm Tiếp. Ô kế tiếp lúc đó thường còn khuất dưới bàn phím.
        final wrong = <String>[];
        for (final (from, to) in [
          ('Tiêu đề (VD: Thứ 7 sân A)', _creatorLabel),
          ('Giới hạn số người chơi', 'Địa điểm / sân'),
          ('Địa điểm / sân', 'Tiền sân (có thể nhập sau)'),
          ('Tiền sân (có thể nhập sau)', 'Ghi chú'),
        ]) {
          FocusManager.instance.primaryFocus?.unfocus();
          await setKeyboard(t, 0);
          await t.pumpAndSettle();
          await t.ensureVisible(_field(from));
          await t.pumpAndSettle();
          await t.tap(_field(from));
          await t.pump();
          await setKeyboard(t, dev.keyboard);
          await t.pumpAndSettle();
          expect(_hasFocus(t, _field(from)), isTrue, reason: from);
          await t.testTextInput.receiveAction(TextInputAction.next);
          await t.pumpAndSettle();
          if (!_hasFocus(t, _field(to)) || !t.testTextInput.isVisible) wrong.add('"$from" → không sang "$to"');
        }
        expect(wrong, isEmpty, reason: 'Tiếp phải sang ô kế tiếp, giữ bàn phím');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  testWidgets('phím Xong ở Người tạo và Ghi chú chỉ cất bàn phím, không lưu (SE, bàn phím mở)', (t) async {
    useDevice(t, Device.se);
    final team = await FakeTeam.create(t);
    final before = await _allSessions(t, team);
    await t.pumpWidget(team.app(const SessionFormScreen()));
    await team.settle(t);
    for (final (label, text) in [(_creatorLabel, 'An'), ('Ghi chú', 'Mang bóng')]) {
      await t.ensureVisible(_field(label));
      await t.pumpAndSettle();
      await t.tap(_field(label));
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(_field(label), text);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(_hasFocus(t, _field(label)), isFalse, reason: label);
      expect(t.testTextInput.isVisible, isFalse, reason: label);
      expect(_editable(t, _field(label)).controller.text, text, reason: 'giữ nguyên chữ đã gõ');
      await setKeyboard(t, 0);
    }
    expect(_suggestions(), findsNothing);
    await team.settle(t);
    expect((await _allSessions(t, team)).length, before.length, reason: 'chỉ nút Tạo mới lưu');
    expect(find.byType(SessionFormScreen), findsOneWidget);
  }, variant: ios);

  testWidgets(
      'sửa buổi của người cuối vần (SE): mở danh sách Người tạo là thấy ngay người đang chọn; gõ thì về đầu danh sách',
      (t) async {
    useDevice(t, Device.se);
    final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
      await teamDoc.collection('sessions').doc('s1').update({
        'createdByName': 'Phạm Hoàng Long',
        'createdById': 'p8',
      });
      for (final n in ['Hà', 'Hải', 'Hoa', 'Khánh', 'Minh', 'Nam']) {
        await teamDoc.collection('players').add({'name': n, 'active': true, 'createdAt': Timestamp.now()});
      }
    });
    final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
    await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
    await team.settle(t);
    await t.tap(_field(_creatorLabel));
    await t.pump();
    await setKeyboard(t, Device.se.keyboard);
    await t.pumpAndSettle();
    final list = t.getRect(find.byType(ListView));
    final selected =
        find.descendant(of: find.byType(ListView), matching: find.widgetWithText(ListTile, 'Phạm Hoàng Long'));
    expect(selected, findsOneWidget, reason: 'người đang chọn phải được dựng (trong phần thấy được)');
    final r = t.getRect(selected);
    expect(r.top, greaterThanOrEqualTo(list.top - 0.5));
    expect(r.bottom, lessThanOrEqualTo(list.bottom + 0.5), reason: 'trước đây phải cuộn tìm người đang chọn');
    expect(t.widget<ListTile>(selected).selected, isTrue);
    // Gõ để lọc: danh sách mới bắt đầu từ trên cùng, thấy ngay kết quả khớp nhất.
    await t.enterText(_field(_creatorLabel), 'h');
    await t.pump();
    final listScroll =
        t.state<ScrollableState>(find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)));
    expect(listScroll.position.maxScrollExtent, greaterThan(0));
    expect(listScroll.position.pixels, 0);
  }, variant: ios);

  group('danh sách gợi ý Người tạo mở về phía còn chỗ, không đè lên ô', () {
    for (final (dev, scale, keyboardFirst) in [
      (Device.se, 1.0, false),
      (Device.se, 2.0, false),
      (Device.se, 3.1, false),
      (Device.iphone15, 1.0, false),
      (Device.iphone15, 2.0, false),
      (Device.iphone15, 3.1, false),
      // Bàn phím đã mở sẵn từ ô Tiêu đề rồi mới chạm sang ô Người tạo.
      (Device.se, 1.0, true),
      (Device.se, 3.1, true),
      (Device.iphone15, 1.35, true),
    ]) {
      testWidgets(
          '${dev.name} chữ x$scale, ${keyboardFirst ? 'bàn phím mở sẵn từ ô trước' : 'bàn phím lên sau'}: '
          'thấy trọn ít nhất một tên', (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const SessionFormScreen()));
        await team.settle(t);
        if (keyboardFirst) {
          await t.tap(_field('Tiêu đề (VD: Thứ 7 sân A)'));
          await t.pump();
          await setKeyboard(t, dev.keyboard);
          await t.pumpAndSettle();
        }
        await t.tap(_field(_creatorLabel));
        await t.pump();
        // Bàn phím đã mở sẵn thì chuyển ô không làm bàn phím báo đổi cỡ nữa.
        if (!keyboardFirst) await setKeyboard(t, dev.keyboard);
        await t.pumpAndSettle();
        // Cả ô: nhãn nổi, chữ đang gõ và dòng hướng dẫn bên dưới.
        final field = t.getRect(_field(_creatorLabel));
        final list = t.getRect(find.byType(ListView));
        final keyboardTop = dev.size.height - dev.keyboard;
        final appBarBottom = t.getRect(find.byType(AppBar)).bottom;
        expect(list.overlaps(field), isFalse, reason: 'danh sách $list đè lên ô $field');
        expect(list.bottom, lessThanOrEqualTo(keyboardTop + 0.5), reason: 'chui xuống dưới bàn phím');
        expect(list.top, greaterThanOrEqualTo(appBarBottom - 0.5), reason: 'đè lên thanh tiêu đề');
        if (scale == 1.0) {
          expect(list.top, greaterThanOrEqualTo(field.bottom - 0.5), reason: 'chữ thường: mở xuống như cũ');
        }
        var whole = 0;
        for (final e in _suggestions().evaluate()) {
          final r = t.getRect(find.byElementPredicate((x) => identical(x, e)));
          if (r.top >= list.top - 0.5 && r.bottom <= list.bottom + 0.5) whole++;
        }
        expect(whole, greaterThanOrEqualTo(1), reason: 'không thấy trọn tên nào');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  testWidgets('chữ x2.35 (SE): tiêu đề các dòng ở danh sách buổi và form không bị bẻ giữa chữ', (t) async {
    useDevice(t, Device.se, textScale: 2.35);
    final team = await FakeTeam.create(t);
    await t.pumpWidget(team.app(const SessionsScreen()));
    await team.settle(t);
    for (final title in ['[B1] Tối thứ 5 sân Cầu Giấy', '[B2] Chủ nhật', 'Chiều t7 tuần trước']) {
      t.state<ScrollableState>(verticalList()).position.jumpTo(0);
      await t.pump();
      await t.scrollUntilVisible(find.text(title), 150, scrollable: verticalList());
      await t.pump();
      _expectWholeWords(t, find.text(title));
    }
    expect(t.takeException(), isNull);

    final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
    await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
    await team.settle(t);
    for (final title in ['Ngày chơi', 'Hạn vote']) {
      _expectWholeWords(t, find.text(title));
    }
    await t.tap(_field(_creatorLabel));
    await t.pump();
    await setKeyboard(t, Device.se.keyboard);
    await t.pumpAndSettle();
    final names = _suggestionNames(t);
    expect(names, isNotEmpty);
    for (final name in names) {
      _expectWholeWords(t, find.descendant(of: find.byType(ListView), matching: find.text(name)));
    }
    expect(t.takeException(), isNull);
  }, variant: ios);

  group('đang lưu: form khoá, lưu xong chỉ đóng / thay đúng màn form', () {
    testWidgets(
        'sửa buổi, mạng chậm: đang lưu chạm Ngày chơi / giờ / Hạn vote không mở gì; '
        'lưu xong đóng form, về đúng màn trước', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      // Đã vào bộ nhớ máy, máy chủ chưa nhận: nút còn quay.
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await team.settle(t);
      expect(_spinner(_saveLabel), findsOneWidget);
      await _tapPickers(t);
      // Có mạng lại: máy chủ nhận.
      team.goOnline();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect(find.byType(SessionFormScreen), findsNothing,
          reason: 'trước đây lịch bị đóng thay cho form, form quay vòng mãi');
      expect(find.text('Mở form'), findsOneWidget, reason: 'về đúng màn trước form');
    }, variant: ios);

    testWidgets('SE, sửa buổi, mất mạng: chạm Ngày chơi / giờ / Hạn vote lúc đang lưu không mở gì; '
        'quá 8 giây đóng form, báo đã lưu trên máy', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await team.settle(t);
      await _tapPickers(t);
      await t.pump(const Duration(seconds: 9));
      await team.settle(t);
      await _frames(t);
      expect(find.text(savedOnDevice), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsNothing,
          reason: 'trước đây form còn đó, nút quay vòng mãi');
      expect(find.text('Mở form'), findsOneWidget);
      team.goOnline();
      await team.settle(t, rounds: 4);
    }, variant: ios);

    testWidgets(
        'SE, đang lưu: chạm ô Tiền sân không mở bàn phím, không sửa được; vẫn cuộn xem '
        'được; lưu đúng số lúc bấm Lưu', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      final fee = _field('Tiền sân (có thể nhập sau)');
      await t.enterText(fee, '500k');
      await t.pump();
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await team.settle(t);
      expect(t.testTextInput.isVisible, isFalse);
      final pos = t.state<ScrollableState>(verticalList()).position;
      final before = pos.pixels;
      await t.drag(verticalList(), const Offset(0, -150));
      await t.pump();
      expect(pos.pixels, greaterThan(before), reason: 'đang lưu vẫn cuộn xem được');
      // Sốt ruột sửa lại tiền sân trong lúc chờ: ô không nhận, không có số nào bị bỏ thầm.
      await t.ensureVisible(fee);
      await t.pump();
      await t.tap(fee, warnIfMissed: false);
      await t.pump();
      expect(_hasFocus(t, fee), isFalse,
          reason: 'trước đây ô vẫn nhận chữ, form đóng là mất số vừa gõ');
      expect(t.testTextInput.isVisible, isFalse);
      team.goOnline();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect(find.byType(SessionFormScreen), findsNothing);
      expect((await team.session(t, 's1')).courtFee, 500000);
    }, variant: ios);

    testWidgets(
        'VoiceOver: đang gõ Tiền sân rồi bấm Lưu bằng thao tác trợ năng (không chạm màn): cất bàn '
        'phím, ô thôi nhận chữ trong lúc lưu', (t) async {
      useDevice(t, Device.se);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      final fee = _field('Tiền sân (có thể nhập sau)');
      await t.ensureVisible(fee);
      await t.pumpAndSettle();
      await t.tap(fee);
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(fee, '500k');
      await t.pump();
      // Nhấn đúp khi VoiceOver đang chọn nút: không có lần chạm nào ra ngoài ô.
      t.semantics.tap(find.semantics.byLabel(_saveLabel));
      await t.pump();
      await team.settle(t);
      expect(_spinner(_saveLabel), findsOneWidget);
      expect(_hasFocus(t, fee), isFalse,
          reason: 'ô vẫn nhận chữ trong lúc lưu: gõ thêm là mất không báo');
      expect(t.testTextInput.isVisible, isFalse);
      team.goOnline();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect((await team.session(t, 's1')).courtFee, 500000);
      semantics.dispose();
    }, variant: ios);

    testWidgets(
        'tạo buổi, mạng chậm: chạm giờ chơi lúc đang lưu không mở hộp giờ; lưu xong mở buổi mới, '
        'quay lại là về màn trước (không còn form tạo buổi)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.createGate = Completer<void>();
      await t.pumpWidget(_appWith(store, _launcher(const SessionFormScreen())));
      await _openLauncher(t);
      await t.enterText(_field(_creatorLabel), 'Bình');
      await t.tap(find.text(_createLabel));
      await team.settle(t);
      expect(_spinner(_createLabel), findsOneWidget);
      await _tapPickers(t);
      repo.createGate!.complete();
      await team.settle(t);
      await _frames(t);
      expect(find.byType(SessionDetailScreen), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsNothing);
      await t.tap(find.byType(BackButton));
      await _frames(t);
      expect(find.text('Mở form'), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsNothing,
          reason: 'trước đây quay lại là gặp form tạo buổi quay vòng mãi');
    }, variant: ios);

    testWidgets('sửa buổi: bấm quay lại khi đang lưu, lưu xong lúc form còn đang trượt ra: '
        'không đóng nhầm màn bên dưới', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(_middle(SessionFormScreen(session: s1)))));
      await _openLauncher(t);
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await team.settle(t);
      await t.tap(_formBack());
      await t.pump(const Duration(milliseconds: 50));
      expect(find.byType(SessionFormScreen), findsOneWidget, reason: 'form còn đang trượt ra');
      // Máy chủ nhận đúng lúc này.
      team.goOnline();
      await team.settle(t, rounds: 2);
      await _frames(t);
      expect(find.text('Màn giữa'), findsOneWidget,
          reason: 'trước đây lần lưu đóng luôn màn bên dưới');
      expect(find.byType(SessionFormScreen), findsNothing);
      expect((await team.session(t, 's1')).courtFee, 500000);
    }, variant: ios);

    testWidgets('tạo buổi: bấm quay lại khi đang lưu, lưu xong lúc form còn đang trượt ra: '
        'không thay nhầm màn bên dưới bằng buổi mới', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.createGate = Completer<void>();
      final before = await _allSessions(t, team);
      await t.pumpWidget(_appWith(store, _launcher(_middle(const SessionFormScreen()))));
      await _openLauncher(t);
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await t.enterText(_field(_creatorLabel), 'Bình');
      await t.tap(find.text(_createLabel));
      await team.settle(t);
      await t.tap(_formBack());
      await t.pump(const Duration(milliseconds: 50));
      expect(find.byType(SessionFormScreen), findsOneWidget, reason: 'form còn đang trượt ra');
      repo.createGate!.complete();
      await team.settle(t, rounds: 2);
      await _frames(t);
      expect(find.text('Màn giữa'), findsOneWidget,
          reason: 'trước đây buổi mới thay chỗ màn bên dưới');
      expect(find.byType(SessionDetailScreen), findsNothing);
      // Người dùng chỉ rời form: buổi vẫn được tạo.
      final added = (await _allSessions(t, team)).values.where((s) => !before.containsKey(s.id));
      expect(added, hasLength(1));
    }, variant: ios);

    testWidgets(
        'sửa buổi: có màn khác mở đè lên form lúc lưu xong: đóng đúng form, màn kia còn '
        'nguyên', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await team.settle(t);
      // Một hộp thoại mở đè lên form trong lúc đang lưu (không qua các ô đang khoá).
      unawaited(showDialog<void>(
          context: t.element(find.byType(SessionFormScreen)),
          builder: (_) => const AlertDialog(content: Text('Hộp thoại khác'))));
      await _frames(t);
      team.goOnline();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect(find.text('Hộp thoại khác'), findsOneWidget,
          reason: 'trước đây lần lưu đóng nhầm hộp thoại');
      expect(find.byType(SessionFormScreen), findsNothing,
          reason: 'trước đây form còn đó, quay vòng mãi');
      Navigator.of(t.element(find.text('Hộp thoại khác'))).pop();
      await _frames(t);
      expect(find.text('Mở form'), findsOneWidget);
    }, variant: ios);

    testWidgets('tạo buổi: có màn khác mở đè lên form lúc lưu xong: buổi mới thay đúng chỗ form, '
        'quay lại là về màn trước', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.createGate = Completer<void>();
      await t.pumpWidget(_appWith(store, _launcher(const SessionFormScreen())));
      await _openLauncher(t);
      await t.enterText(_field(_creatorLabel), 'Bình');
      await t.tap(find.text(_createLabel));
      await team.settle(t);
      unawaited(showDialog<void>(
          context: t.element(find.byType(SessionFormScreen)),
          builder: (_) => const AlertDialog(content: Text('Hộp thoại khác'))));
      await _frames(t);
      repo.createGate!.complete();
      await team.settle(t);
      await _frames(t);
      expect(find.text('Hộp thoại khác'), findsOneWidget,
          reason: 'trước đây buổi mới thay chỗ hộp thoại');
      expect(find.byType(SessionFormScreen), findsNothing);
      Navigator.of(t.element(find.text('Hộp thoại khác'))).pop();
      await _frames(t);
      expect(find.byType(SessionDetailScreen), findsOneWidget);
      await t.tap(find.byType(BackButton));
      await _frames(t);
      expect(find.text('Mở form'), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsNothing);
    }, variant: ios);

    testWidgets(
        'mạng yếu (lần sửa còn xếp hàng): lần sửa là bản chụp lúc bấm Lưu, chữ trong ô đổi sau đó '
        'không lọt vào màn khác hay vào lần lưu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.editGate = Completer<void>();
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      expect(store.sessionView('s1')!.courtFee, 500000);
      // Kho áp lại lần sửa mỗi khi một màn đọc buổi: chữ trong ô đổi sau lúc
      // bấm (gán thẳng, form đang khoá) không được hiện ra ở đó.
      for (final label in ['Tiêu đề (VD: Thứ 7 sân A)', 'Địa điểm / sân', 'Ghi chú']) {
        _editable(t, _field(label)).controller.text = 'đổi sau khi bấm Lưu';
      }
      await t.pump();
      final view = store.sessionView('s1')!;
      expect(view.title, 'Tối thứ 5 sân Cầu Giấy');
      expect(view.location, 'Sân Cầu Giấy, số 1 Trần Đăng Ninh');
      expect(view.note, isEmpty);
      expect(view.courtFee, 500000);
      // Hàng đợi tới lượt (đọc bản mới nhất rồi mới áp lần sửa).
      repo.editGate!.complete();
      await team.settle(t, rounds: 8);
      await _frames(t);
      final saved = await team.session(t, 's1');
      expect(saved.title, 'Tối thứ 5 sân Cầu Giấy');
      expect(saved.location, 'Sân Cầu Giấy, số 1 Trần Đăng Ninh');
      expect(saved.note, isEmpty);
      expect(saved.courtFee, 500000);
    }, variant: ios);

    testWidgets(
        'máy đang khoá, VoiceOver: đang gõ Tiền sân rồi bấm Lưu bằng thao tác trợ năng, nhập mã '
        'quản trị (hộp mã đóng là Flutter trả con trỏ về ô cũ): lúc lưu ô không nhận chữ, bàn phím '
        'cất', (t) async {
      useDevice(t, Device.se);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t, admin: false);
      team.goOffline();
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(_launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      final fee = _field('Tiền sân (có thể nhập sau)');
      await t.ensureVisible(fee);
      await t.pumpAndSettle();
      await t.tap(fee);
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(fee, '500k');
      await t.pump();
      t.semantics.tap(find.semantics.byLabel(_saveLabel));
      await t.pump();
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget, reason: 'tiền đề: hỏi mã');
      await t.enterText(find.widgetWithText(TextField, 'Mã bảo mật'), kAdminPin);
      await t.pump();
      t.semantics.tap(find.semantics.byLabel('Mở khoá'));
      await t.pump();
      await team.settle(t);
      await _frames(t);
      expect(find.text('Mã bảo mật quản trị'), findsNothing);
      expect(_spinner(_saveLabel), findsOneWidget, reason: 'tiền đề: đang lưu');
      expect(_hasFocus(t, fee), isFalse,
          reason: 'hộp mã đóng, ô Tiền sân lại nhận chữ trong lúc lưu: gõ thêm là mất');
      expect(t.testTextInput.isVisible, isFalse);
      team.goOnline();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect((await team.session(t, 's1')).courtFee, 500000);
      semantics.dispose();
    }, variant: ios);
  });

  group('sửa buổi, mạng yếu: chỉ báo "Đã lưu trên máy" (và đóng form) khi lần sửa đã vào máy', () {
    testWidgets(
        'quá 8 giây lần sửa còn chưa vào máy: báo mạng yếu, form còn mở và khoá; vào máy rồi mới '
        'đóng form, báo đã lưu trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      // Sóng yếu: hàng đợi lưu còn đang đọc máy chủ, lần sửa chưa vào máy.
      repo.editGate = Completer<void>();
      // Vào máy rồi thì máy chủ vẫn chưa xác nhận (mất mạng hẳn).
      final ack = Completer<void>();
      _holdAcks(repo, ack);
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      final fee = _field('Tiền sân (có thể nhập sau)');
      await t.enterText(fee, '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 500));
      expect(store.hasUnsentEdits('s1'), isTrue);
      expect((await team.session(t, 's1')).courtFee, 450000, reason: 'chưa có gì trong bộ nhớ máy');
      expect(find.text(savedOnDevice), findsNothing,
          reason: 'trước đây báo đã lưu trên máy dù tắt app lúc này là mất lần sửa');
      expect(find.text(savingSlowly), findsOneWidget);
      expect(find.byType(SessionFormScreen), findsOneWidget);
      expect(_spinner(_saveLabel), findsOneWidget);
      await t.tap(fee, warnIfMissed: false);
      await t.pump();
      expect(_hasFocus(t, fee), isFalse, reason: 'form vẫn khoá');
      // Hàng đợi đọc xong, lần sửa vào bộ nhớ máy.
      repo.editGate!.complete();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect((await team.session(t, 's1')).courtFee, 500000);
      expect(find.byType(SessionFormScreen), findsNothing);
      expect(find.text(savedOnDevice), findsOneWidget);
      ack.complete();
      await team.settle(t, rounds: 4);
    }, variant: ios);

    testWidgets(
        'quá 8 giây chưa vào máy, rồi có mạng lại (máy chủ nhận ngay): đóng form, không '
        'báo "đã lưu trên máy", câu mạng yếu tắt luôn', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.editGate = Completer<void>();
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text(savingSlowly), findsOneWidget);
      repo.editGate!.complete();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect(find.byType(SessionFormScreen), findsNothing);
      expect(find.text(savedOnDevice), findsNothing);
      expect(find.text(savingSlowly), findsNothing,
          reason: 'đã lưu xong mà vẫn bảo "đừng tắt app"');
      expect((await team.session(t, 's1')).courtFee, 500000);
    }, variant: ios);

    testWidgets('quá 8 giây chưa vào máy rồi hỏng: không báo đã lưu, form còn mở, báo lỗi, mở khoá '
        'để thử lại', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo
        ..editGate = Completer<void>()
        ..editError = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text(savingSlowly), findsOneWidget);
      repo.editGate!.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Cần mã bảo mật quản trị để sửa'), findsOneWidget);
      expect(find.text(savedOnDevice), findsNothing);
      expect(find.byType(SessionFormScreen), findsOneWidget,
          reason: 'chưa lưu được gì: giữ form để thử lại');
      expect(_buttonWidget(t, _saveLabel).onPressed, isNotNull);
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(_editable(t, _field('Tiền sân (có thể nhập sau)')).controller.text, '500k');
      expect((await team.session(t, 's1')).courtFee, 450000);
    }, variant: ios);

    testWidgets('mạng yếu, bấm quay lại trong lúc chờ: vẫn được báo mạng yếu rồi đã lưu trên máy, '
        'không đóng nhầm màn bên dưới', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.editGate = Completer<void>();
      final ack = Completer<void>();
      _holdAcks(repo, ack);
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(_middle(SessionFormScreen(session: s1)))));
      await _openLauncher(t);
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await t.tap(_formBack());
      await _frames(t);
      expect(find.byType(SessionFormScreen), findsNothing);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text(savingSlowly), findsOneWidget,
          reason: 'đã rời form vẫn phải biết chưa lưu xong');
      expect(find.text(savedOnDevice), findsNothing);
      repo.editGate!.complete();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect(find.text(savedOnDevice), findsOneWidget);
      expect(find.text('Màn giữa'), findsOneWidget, reason: 'không đóng nhầm màn bên dưới');
      expect((await team.session(t, 's1')).courtFee, 500000);
      ack.complete();
      await team.settle(t, rounds: 4);
    }, variant: ios);
  });

  group(
      'đang gõ Giới hạn số người / Tiền sân: thấy trọn ô và dòng hướng dẫn, không khuất sau '
      'nút ghim', () {
    for (final (dev, scale) in [
      (Device.se, 1.0),
      (Device.se, 1.35),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.iphone15, 1.35),
      (Device.iphone15, 2.0),
    ]) {
      testWidgets('${dev.name} chữ x$scale: chạm ô vừa lộ ở đáy màn, bàn phím trượt lên',
          (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const SessionFormScreen()));
        await team.settle(t);
        final hidden = <String>[];
        for (final (label, helper) in [
          ('Giới hạn số người chơi', _maxHelper),
          ('Tiền sân (có thể nhập sau)', _feeHelper),
        ]) {
          FocusManager.instance.primaryFocus?.unfocus();
          await setKeyboard(t, 0);
          await t.pumpAndSettle();
          // Kéo form vừa đủ cho ô lộ ra ở đáy phần nhìn thấy (trên nút ghim) rồi
          // chạm vào ô, như người dùng.
          await Scrollable.ensureVisible(t.element(_field(label)),
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
          await t.pumpAndSettle();
          await t.tapAt(_inputBox(t, label).center);
          await t.pump();
          await _raiseKeyboard(t, dev.keyboard);
          expect(_hasFocus(t, _field(label)), isTrue, reason: label);
          final view = _viewport(t);
          final field = t.getRect(_field(label));
          final line = t.getRect(find.text(helper));
          if (line.bottom > view.bottom + 0.5) {
            hidden.add('$label: dòng hướng dẫn tới ${line.bottom.toStringAsFixed(1)}, '
                'chỉ thấy tới ${view.bottom.toStringAsFixed(1)}');
          }
          if (field.top < view.top - 0.5) {
            hidden.add('$label: đầu ô ${field.top.toStringAsFixed(1)} bị đẩy khuất lên trên');
          }
        }
        expect(hidden, isEmpty, reason: 'phần khuất nằm sau nút ghim ngay trên bàn phím');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'iPhone SE: Tiền sân gõ sai, bấm Tạo rồi chạm ô để sửa: dòng báo lỗi không khuất sau '
        'nút ghim', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const SessionFormScreen()));
      await team.settle(t);
      const feeLabel = 'Tiền sân (có thể nhập sau)';
      const feeError = 'Nhập số tiền hợp lệ (vd. 450k) hoặc để trống';
      await t.enterText(_field(_creatorLabel), 'Bình');
      await t.enterText(_field(feeLabel), 'abc');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.tap(find.text(_createLabel));
      await t.pumpAndSettle();
      expect(find.text(feeError), findsOneWidget);
      await t.tapAt(_inputBox(t, feeLabel).center);
      await t.pump();
      await _raiseKeyboard(t, Device.se.keyboard);
      final view = _viewport(t);
      final error = t.getRect(find.text(feeError));
      expect(error.bottom, lessThanOrEqualTo(view.bottom + 0.5),
          reason: 'dòng báo lỗi ${error.top}..${error.bottom} khuất sau nút ghim '
              '(thấy tới ${view.bottom})');
      expect(t.getRect(_field(feeLabel)).top, greaterThanOrEqualTo(view.top - 0.5));
      await _drainAnnouncements(t);
    }, variant: ios);

    // Sửa lại cho đúng thì dòng báo lỗi (một dòng) đổi thành dòng hướng dẫn (hai
    // dòng): ô cao thêm trong lúc đang gõ, dòng thứ hai khuất sau nút ghim.
    for (final (dev, scale) in [
      (Device.se, 1.0),
      (Device.se, 1.12),
      (Device.se, 1.24),
      (Device.iphone15, 1.12),
    ]) {
      testWidgets(
          '${dev.name} chữ x$scale: gõ sai, bấm Tạo, chạm ô ở đáy màn để sửa rồi gõ lại đúng: dòng '
          'hướng dẫn hai dòng hiện lại vẫn thấy trọn trên nút ghim; gõ thêm thì form không giật',
          (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const SessionFormScreen()));
        await team.settle(t);
        await t.enterText(_field(_creatorLabel), 'An');
        final hidden = <String>[];
        for (final (label, bad, good, error, helper) in [
          (
            'Tiền sân (có thể nhập sau)',
            'abc',
            '450k',
            'Nhập số tiền hợp lệ (vd. 450k) hoặc để trống',
            _feeHelper,
          ),
          ('Giới hạn số người chơi', '0', '12', 'Nhập số nguyên dương hoặc để trống', _maxHelper),
        ]) {
          FocusManager.instance.primaryFocus?.unfocus();
          await setKeyboard(t, 0);
          await t.pumpAndSettle();
          await t.enterText(_field(label), bad);
          FocusManager.instance.primaryFocus?.unfocus();
          await t.pumpAndSettle();
          await t.tap(find.text(_createLabel));
          await t.pumpAndSettle();
          expect(find.text(error), findsOneWidget, reason: 'tiền đề: $label báo lỗi');
          // Kéo form cho ô nằm sát đáy phần nhìn thấy rồi chạm ô, như người dùng.
          final pos = t.state<ScrollableState>(verticalList()).position;
          final gap = t.getRect(_field(label)).bottom - _viewport(t).bottom + 4;
          pos.jumpTo((pos.pixels + gap).clamp(0.0, pos.maxScrollExtent));
          await t.pump();
          await t.tapAt(_inputBox(t, label).center);
          await t.pump();
          await _raiseKeyboard(t, dev.keyboard);
          expect(t.getRect(find.text(error)).bottom, lessThanOrEqualTo(_viewport(t).bottom + 0.5),
              reason: 'tiền đề: thấy dòng báo lỗi của $label');
          await t.enterText(_field(label), good);
          await t.pumpAndSettle();
          expect(find.text(error), findsNothing);
          final line = t.getRect(find.text(helper));
          if (line.bottom > _viewport(t).bottom + 0.5) {
            hidden.add('$label: dòng hướng dẫn tới ${line.bottom.toStringAsFixed(1)}, chỉ thấy '
                'tới ${_viewport(t).bottom.toStringAsFixed(1)}');
          }
          // Gõ thêm, ô không đổi chiều cao: không cuộn gì.
          final pixels = pos.pixels;
          await t.enterText(_field(label), '${good}0');
          await t.pumpAndSettle();
          expect(pos.pixels, pixels, reason: '$label: gõ thêm mà form cuộn');
        }
        expect(hidden, isEmpty, reason: 'phần khuất nằm sau nút ghim ngay trên bàn phím');
        await _drainAnnouncements(t);
      }, variant: ios);
    }
  });

  testWidgets(
      'danh sách buổi, mạng yếu: lần sửa còn đang lưu hiện ngay (như màn chi tiết), không '
      'tưởng mất rồi nhập lại', (t) async {
    useDevice(t, Device.iphone15);
    final team = await FakeTeam.create(t);
    final (store, repo) = await _netStore(t, team);
    // Hàng đợi lưu còn đang đọc máy chủ: chưa có gì trong bộ nhớ máy.
    repo.editGate = Completer<void>();
    await t.pumpWidget(_appWith(store, const SessionsScreen()));
    await team.settle(t);
    const voting = '[B1] Tối thứ 5 sân Cầu Giấy';
    const closed = 'Chiều t7 tuần trước';
    expect(_moneyLine(t, voting), 'Sân 450.000đ');
    expect(_moneyLine(t, closed), 'Sân 400.000đ · Nước 39.000đ');
    unawaited(store.editSession('s1', (latest) => latest.copyWith(courtFee: 500000)));
    unawaited(store.editSession('s0', (latest) => latest.copyWith(courtFee: 600000)));
    await t.pump();
    expect(_moneyLine(t, voting), 'Sân 500.000đ',
        reason: 'trước đây danh sách còn số cũ tới khi lưu xong');
    expect(_moneyLine(t, closed), 'Sân 600.000đ · Nước 39.000đ');
    repo.editGate!.complete();
    await team.settle(t, rounds: 8);
    expect(_moneyLine(t, voting), 'Sân 500.000đ');
    expect(_moneyLine(t, closed), 'Sân 600.000đ · Nước 39.000đ');
    expect((await team.session(t, 's1')).courtFee, 500000);
    expect((await team.session(t, 's0')).courtFee, 600000);
  }, variant: ios);

  group('danh sách buổi: tiền sân / tiền nước một dòng riêng không bị cắt "…", có người tạo', () {
    // Buổi đã chốt có cả tiền sân lẫn tiền nước, địa điểm dài như hay gặp,
    // người tạo tên dài.
    Future<FakeTeam> seedLongLocation(WidgetTester t) => FakeTeam.create(t,
        extra: (db, teamDoc) => teamDoc.collection('sessions').doc('s0').update({
              'location': 'Sân Cầu Giấy, số 1 Trần Đăng Ninh',
              'createdByName': 'Nguyễn Thị Phương Thảo',
              'createdById': 'p3',
            }));

    for (final (dev, scale) in [
      (Device.se, 1.0),
      (Device.se, 1.12),
      (Device.se, 1.24),
      (Device.se, 1.35),
      (Device.se, 2.0),
      (Device.se, 3.1),
      (Device.iphone15, 1.0),
      (Device.iphone15, 1.35),
      (Device.iphone15, 2.0),
    ]) {
      testWidgets('${dev.name} chữ x$scale', (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await seedLongLocation(t);
        await t.pumpWidget(team.app(const SessionsScreen()));
        await team.settle(t);
        for (final (id, title, money, creator) in [
          ('s1', '[B1] Tối thứ 5 sân Cầu Giấy', 'Sân 450.000đ', 'Tạo bởi Bình'),
          ('s2', '[B2] Chủ nhật', 'Sân 300.000đ', 'Tạo bởi An'),
          (
            's0',
            'Chiều t7 tuần trước',
            'Sân 400.000đ · Nước 39.000đ',
            'Tạo bởi Nguyễn Thị Phương Thảo',
          ),
        ]) {
          t.state<ScrollableState>(verticalList()).position.jumpTo(0);
          await t.pump();
          await t.scrollUntilVisible(find.text(title), 120, scrollable: verticalList());
          await t.pump();
          final tile = find.ancestor(of: find.text(title), matching: find.byType(ListTile));
          expect(_moneyLine(t, title), money, reason: id);
          // Không dòng nào bị cắt "…": cả tên buổi, tiền lẫn người tạo đều hiện đủ.
          for (final e in find.descendant(of: tile, matching: find.byType(RichText)).evaluate()) {
            final p = e.renderObject! as RenderParagraph;
            final text = _plain(p.text.toPlainText());
            expect(p.didExceedMaxLines, isFalse, reason: '$id: "$text" bị cắt');
          }
          // Ngày chơi vẫn đứng đầu dòng chi tiết, người tạo nằm trong đó.
          final s = team.store.sessions.firstWhere((x) => x.id == id);
          final details = find.descendant(
              of: tile,
              matching: find.byWidgetPredicate(
                  (w) => w is Text && _plain(w.data ?? '').contains(creator)));
          expect(details, findsOneWidget, reason: '$id: không thấy "$creator"');
          expect(_plain(t.widget<Text>(details).data!), startsWith(_plain(fmtWeekday(s.date))),
              reason: id);
        }
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  // Đang gõ Ghi chú (ô cuối, form cuộn tới cuối) mà chạm mục phía trên: bàn phím
  // cất, khung nhìn cao thêm đúng bằng bàn phím. Trước đây cả form trượt xuống
  // 260-335pt dưới ngón tay, chạm tiếp ngay chỗ nút "Chọn ảnh" là mở nhầm lịch
  // Hạn vote (iPhone 15) hay không trúng gì.
  group('đang gõ Ghi chú mà chạm mục phía trên: bàn phím cất, form không trượt dưới ngón tay',
      () {
    for (final dev in [Device.se, Device.iphone15]) {
      testWidgets(
          '${dev.name}, sửa buổi: chạm dòng "Ảnh đặt sân" để cất bàn phím thì nút "Chọn ảnh" đứng '
          'yên; chạm ngay chỗ nút đó (~150 ms sau) là mở trình chọn ảnh, không mở nhầm lịch Hạn '
          'vote', (t) async {
        useDevice(t, dev);
        final team = await FakeTeam.create(t);
        var picks = 0;
        _mockPicker(t, (call) async {
          picks++;
          return null; // người dùng huỷ trình chọn ảnh
        });
        final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
        await t.pumpWidget(team.app(SessionFormScreen(session: s1)));
        await team.settle(t);
        await t.pumpAndSettle();
        final note = _field('Ghi chú');
        await t.ensureVisible(note);
        await t.pumpAndSettle();
        await t.tap(note);
        await t.pump();
        await _slideKeyboard(t, dev, 0, dev.keyboard);
        await t.pumpAndSettle();
        await t.enterText(note, 'Sân 3');
        await t.pump();
        final pos = t.state<ScrollableState>(verticalList()).position;
        expect(pos.pixels, closeTo(pos.maxScrollExtent, 0.5),
            reason: 'tiền đề: đang gõ ô cuối, form cuộn tới cuối');
        final pick = _button('Chọn ảnh');
        final spot = t.getCenter(pick);
        _expectInViewport(t, find.text('Ảnh đặt sân'), reason: 'tiền đề: thấy dòng "Ảnh đặt sân"');
        await t.tapAt(t.getRect(find.text('Ảnh đặt sân')).centerLeft + const Offset(4, 0));
        await t.pump();
        expect(t.testTextInput.isVisible, isFalse, reason: 'chạm ra ngoài ô: cất bàn phím');
        await _slideKeyboard(t, dev, dev.keyboard, 0, frame: (i) {
          expect(t.getCenter(pick).dy, closeTo(spot.dy, 1),
              reason: 'khung hình $i lúc bàn phím cất: nút "Chọn ảnh" trượt đi');
        });
        for (var i = 0; i < 9; i++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.tapAt(spot);
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.byType(DatePickerDialog), findsNothing, reason: 'mở nhầm lịch Hạn vote');
        expect(picks, 1, reason: 'chạm đúng chỗ nút "Chọn ảnh" mà không mở trình chọn ảnh');
        expect(t.getCenter(pick).dy, closeTo(spot.dy, 1));
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  // Lưu hỏng thì form còn mở để thử lại. Thanh báo lỗi trước đây nằm đè đúng lên
  // nút ghim suốt 4 giây: bấm lại ngay là trúng thanh báo, không lưu gì.
  group('lưu hỏng: thanh báo lỗi nằm trên nút ghim, bấm lại nút ngay để thử lại được', () {
    for (final dev in [Device.se, Device.iphone15]) {
      testWidgets(
          '${dev.name}, sửa buổi, lần lưu đầu hỏng (mất mạng): thanh báo lỗi nằm trên nút "Lưu & '
          'tính lại tiền"; bấm lại nút ngay thì lưu lại, đóng form', (t) async {
        useDevice(t, dev);
        final team = await FakeTeam.create(t);
        final (store, repo) = await _netStore(t, team);
        repo.editError = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        final s1 = store.sessions.firstWhere((s) => s.id == 's1');
        await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
        await _openLauncher(t);
        await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        final save = _button(_saveLabel);
        await t.tap(save);
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(repo.editCalls, 1);
        expect(find.text('Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'), findsOneWidget);
        expect(_snackRect(t).bottom, lessThanOrEqualTo(t.getRect(save).top),
            reason: 'thanh báo lỗi đè lên nút chính');
        expect(save.hitTestable(), findsOneWidget);

        // Có mạng lại, bấm lại ngay (thanh báo còn hiện).
        repo.editError = null;
        await t.tap(save);
        await t.pump();
        await team.settle(t, rounds: 8);
        await _frames(t);
        expect(repo.editCalls, 2, reason: 'bấm lại nút phải lưu lại');
        expect(find.byType(SessionFormScreen), findsNothing);
        expect((await team.session(t, 's1')).courtFee, 500000);
      }, variant: ios);
    }

    testWidgets(
        'iPhone SE, mạng yếu (quá 8 giây chưa vào máy): lời dặn mạng yếu ở dải dưới cùng, dưới '
        'nút, không che vòng quay', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _netStore(t, team);
      repo.editGate = Completer<void>();
      final s1 = store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(_appWith(store, _launcher(SessionFormScreen(session: s1))));
      await _openLauncher(t);
      await t.enterText(_field('Tiền sân (có thể nhập sau)'), '500k');
      await t.tap(find.text(_saveLabel));
      await t.pump();
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text(savingSlowly), findsOneWidget);
      expect(t.getRect(find.byType(SlowSaveStrip)).top,
          greaterThanOrEqualTo(t.getRect(_button(_saveLabel)).bottom));
      expect(_spinner(_saveLabel).hitTestable(), findsOneWidget, reason: 'vòng quay bị che');
      repo.editGate!.complete();
      await team.settle(t, rounds: 6);
      await _frames(t);
      expect(find.byType(SessionFormScreen), findsNothing);
    }, variant: ios);
  });

  // Tên buổi chỉ đọc trọn được ở danh sách (tiêu đề màn chi tiết chỉ một dòng):
  // trước đây cắt "…" ở dòng 2, chữ lớn là mất nửa tên.
  group('danh sách buổi: tên buổi đọc trọn, không cắt "…"', () {
    const longTitle = 'Tối thứ 5 sân Cầu Giấy, đánh đôi, nhớ mang thêm bóng';
    for (final (dev, scale, title) in [
      (Device.se, 2.35, null),
      (Device.se, 3.12, null),
      (Device.iphone15, 3.12, null),
      (Device.se, 1.0, longTitle),
      (Device.se, 1.35, longTitle),
      (Device.iphone15, 1.0, longTitle),
    ]) {
      testWidgets('${dev.name} chữ x$scale${title == null ? '' : ', tên dài'}', (t) async {
        useDevice(t, dev, textScale: scale);
        final team = await FakeTeam.create(t,
            extra: title == null
                ? null
                : (db, teamDoc) =>
                    teamDoc.collection('sessions').doc('s1').update({'title': title}));
        await t.pumpWidget(team.app(const SessionsScreen()));
        await team.settle(t);
        for (final name in [
          '[B1] ${title ?? 'Tối thứ 5 sân Cầu Giấy'}',
          '[B2] Chủ nhật',
          'Chiều t7 tuần trước',
        ]) {
          t.state<ScrollableState>(verticalList()).position.jumpTo(0);
          await t.pump();
          await t.scrollUntilVisible(find.text(name), 120, scrollable: verticalList());
          await t.pump();
          final p = t.renderObject<RenderParagraph>(find.text(name));
          expect(p.didExceedMaxLines, isFalse, reason: '"$name" bị cắt "…"');
          expect(_shownText(t, find.text(name)), name);
        }
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });
}

/// Phần chữ của [text] chắc chắn hiện trên màn: các dòng trong giới hạn
/// maxLines; dòng cuối mà bị cắt "…" thì không tính (đuôi dòng đã mất).
String _shownText(WidgetTester t, Finder text) {
  final p = t.renderObject<RenderParagraph>(text);
  final s = p.text.toPlainText();
  final tp = TextPainter(text: p.text, textDirection: TextDirection.ltr, textScaler: p.textScaler)
    ..layout(maxWidth: p.size.width);
  final lines = tp.computeLineMetrics().length;
  final shown = p.didExceedMaxLines ? (p.maxLines ?? lines) - 1 : lines;
  var end = 0;
  for (var i = 0; i < shown && end < s.length; i++) {
    final next = tp.getLineBoundary(TextPosition(offset: end)).end;
    if (next <= end) break;
    end = next;
    if (end < s.length && s[end] == '\n') end++;
  }
  tp.dispose();
  return _plain(s.substring(0, end));
}

/// Tiêu đề [title] không bị bẻ giữa một chữ (chỗ dành cho tiêu đề hẹp hơn
/// chữ dài nhất của nó thì mỗi dòng chỉ còn vài ký tự).
void _expectWholeWords(WidgetTester t, Finder title) {
  final p = t.renderObject<RenderParagraph>(title);
  final text = _plain(p.text.toPlainText());
  var longest = 0.0;
  for (final word in text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty)) {
    final tp = TextPainter(
        text: TextSpan(text: word, style: p.text.style), textDirection: TextDirection.ltr, textScaler: p.textScaler)
      ..layout();
    if (tp.width > longest) longest = tp.width;
    tp.dispose();
  }
  expect(p.size.width, greaterThanOrEqualTo(longest - 0.5), reason: '"$text" bị bẻ giữa chữ');
}
