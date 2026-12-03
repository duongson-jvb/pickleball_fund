// Màn vào nhóm, thanh tab dưới và Tổng quan trên iPhone: bàn phím của ô mã
// nhóm, hỏi lại trước khi tạo nhóm mới, hỏi mã quản trị TRƯỚC khi mở Nộp quỹ,
// chữ lớn không cắt mất số tiền và không làm lệch thanh tab.
import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/main.dart' show PickleballFundApp;
import 'package:pickleball_fund/screens/dashboard_screen.dart';
import 'package:pickleball_fund/screens/expenses/expense_form_screen.dart';
import 'package:pickleball_fund/screens/fund/common_fund_screen.dart';
import 'package:pickleball_fund/screens/fund/deposit_screen.dart';
import 'package:pickleball_fund/screens/home_screen.dart';
import 'package:pickleball_fund/screens/players/player_detail_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/screens/team_gate_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/utils/format.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/harness.dart';

/// App giống main.dart lúc chưa vào nhóm (chưa có TeamScope).
Widget _gateApp(TeamGateScreen gate) => MaterialApp(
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
      home: gate,
    );

/// Ghi lại các lần gọi onJoin; [hold] giữ lệnh vào nhóm chưa xong (mạng chậm).
class _Joins {
  final calls = <(String, String)>[];
  Completer<void>? hold;

  Future<void> call(String teamId, String teamName) async {
    calls.add((teamId, teamName));
    if (hold != null) await hold!.future;
  }
}

final _codeField = find.widgetWithText(TextFormField, 'Mã nhóm');
final _nameField = find.widgetWithText(TextFormField, 'Tên nhóm (nếu tạo mới)');

bool _focused(WidgetTester t, Finder field) => t
    .widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)))
    .focusNode
    .hasFocus;

FilledButton _joinButton(WidgetTester t) =>
    t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Vào nhóm'));

/// Số tiền lớn: quỹ chung và tổng quỹ cá nhân cỡ chục triệu, một người âm
/// gần một triệu (tên dài) để chip "sắp hết quỹ" dài hơn chỗ trống.
Future<void> _bigMoney(FakeFirebaseFirestore db, DocumentReference<Map<String, dynamic>> team) async {
  final now = Timestamp.now();
  Future<void> add(String? playerId, int amount, String type) => team.collection('ledger').add({
        'playerId': playerId,
        'amount': amount,
        'type': type,
        'note': 'Thử số lớn',
        'date': now,
        'createdAt': now,
      });
  await add('p4', -1283333, 'adjust'); // Trần Đức Minh Khôi
  await add('p0', 12000000, 'deposit');
  await add(null, 14950000, 'commonIn');
}

/// iPhone bật Phóng to màn hình (Cài đặt › Màn hình & Độ sáng): chỉ rộng 320pt.
const _zoomed = Device('iPhone phóng to màn hình', Size(320, 568), 20, 0, 216);

/// Kiểm tra mọi dòng danh sách đang dựng: tiêu đề không hẹp hơn từ dài nhất của
/// nó (hẹp hơn là bẻ giữa từ, mỗi dòng vài chữ cái) và mọi số tiền nằm trọn một
/// dòng (không gãy giữa số). Trả về số dòng đã kiểm.
int _expectRowsReadable(WidgetTester t, String where) {
  var rows = 0;
  for (final tile in find.byType(ListTile).evaluate()) {
    final row = find.byElementPredicate((e) => e == tile);
    final title = find.descendant(
        of: find.descendant(of: row, matching: find.byWidget((tile.widget as ListTile).title!)),
        matching: find.byType(RichText));
    final para = t.renderObject<RenderParagraph>(title.first);
    expect(para.size.width + 0.5, greaterThanOrEqualTo(para.getMinIntrinsicWidth(double.infinity)),
        reason: '$where: tiêu đề "${para.text.toPlainText()}" chỉ rộng '
            '${para.size.width.toStringAsFixed(1)}pt, bị bẻ giữa từ');
    for (final money in find.descendant(of: row, matching: find.byType(MoneyText)).evaluate()) {
      final m = money.renderObject! as RenderParagraph;
      expect(m.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(m.size.width + 0.5),
          reason: '$where: số tiền "${m.text.toPlainText()}" gãy dòng');
    }
    rows++;
  }
  return rows;
}

/// Cuộn danh sách từ đầu tới cuối, kiểm tra các dòng ở từng chặng.
Future<void> _scrollCheckingRows(WidgetTester t, String where) async {
  final list = verticalList();
  final position = t.state<ScrollableState>(list).position;
  var rows = 0;
  for (var i = 0; i < 80; i++) {
    rows += _expectRowsReadable(t, where);
    if (position.pixels >= position.maxScrollExtent) break;
    await t.drag(list, const Offset(0, -300));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull, reason: where);
  }
  expect(position.pixels, position.maxScrollExtent, reason: '$where: chưa cuộn hết');
  expect(rows, greaterThan(0), reason: where);
}

/// HttpClient như iPhone mất mạng ở sân: không tìm được máy chủ. [hang]: sóng
/// yếu, gửi đi rồi không bao giờ có trả lời.
class _NoNetworkClient implements HttpClient {
  _NoNetworkClient(this.hang);
  final bool hang;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => hang
      ? Completer<HttpClientRequest>().future
      : Future.error(SocketException("Failed host lookup: '${url.host}'",
          osError: const OSError('nodename nor servname provided, or not known', 8)));

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoNetwork extends HttpOverrides {
  _NoNetwork({this.hang = false});
  final bool hang;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _NoNetworkClient(hang);
}

/// Mọi lệnh HTTP trong test này đi qua [overrides].
void _useHttp(HttpOverrides overrides) {
  final saved = HttpOverrides.current;
  HttpOverrides.global = overrides;
  addTearDown(() => HttpOverrides.global = saved);
}

/// Mạng lúc tạo nhóm mới.
enum _Net {
  ok,

  /// Đã ghi nhóm vào bộ nhớ máy, máy chủ không bao giờ xác nhận (Firestore
  /// thật lúc mất mạng).
  noAck,

  /// Kẹt ở bước đọc nhóm (sóng chập chờn), chưa ghi được gì.
  stuckReading,

  /// Mất mạng hẳn: đọc nhóm báo lỗi ngay.
  down,
}

/// Dữ liệu nhóm trên Firestore giả, giả mạng lúc tạo nhóm mới theo [net].
class _GateRepo extends TeamRepository {
  _GateRepo(super.teamId, {required super.firestore, required this.net}) {
    sendBatch = FakeTeam.fakeSend;
  }
  final _Net net;

  @override
  Future<void> ensureTeam(String name) async {
    switch (net) {
      case _Net.ok:
        return super.ensureTeam(name);
      case _Net.noAck:
        await teamDoc.set({'name': name, 'lowBalanceThreshold': 50000, 'bankInfo': ''});
        return Completer<void>().future;
      case _Net.stuckReading:
        return Completer<void>().future;
      case _Net.down:
        throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable', message: 'offline');
    }
  }
}

/// Chưa đăng nhập được lúc mở app (mất mạng), tới lúc vào nhóm mới đăng nhập
/// mà sóng yếu: không bao giờ có trả lời.
class _SignInHangs extends FakeAuth {
  _SignInHangs() : super(admin: false);

  @override
  Future<void> ensureSignedIn() => Completer<void>().future;
}

/// App thật (lib/main.dart, chưa vào nhóm nào) trên Firestore giả đã có nhóm
/// mã "nhomcaugiay".
Future<FakeFirebaseFirestore> _pumpApp(WidgetTester t, {_Net net = _Net.ok, FakeAuth? auth}) async {
  SharedPreferences.setMockInitialValues({});
  late FakeFirebaseFirestore db;
  await t.runAsync(() async {
    db = FakeFirebaseFirestore();
    await db.collection('teams').doc('nhomcaugiay').set(
        {'name': 'Pickleball Cầu Giấy', 'lowBalanceThreshold': 50000, 'bankInfo': ''});
  });
  await t.pumpWidget(PickleballFundApp(
    auth: auth ?? FakeAuth(admin: false),
    repositoryFor: (id) => _GateRepo(id, firestore: db, net: net),
  ));
  await t.pumpAndSettle();
  return db;
}

/// Chờ dữ liệu nhóm vừa vào đọc xong rồi vẽ lại (Firestore giả chạy ngoài đồng
/// hồ giả của test).
Future<void> _settleApp(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
}

Future<List<String>> _teamIds(WidgetTester t, FakeFirebaseFirestore db) async {
  late List<String> ids;
  await t.runAsync(() async {
    ids = [for (final d in (await db.collection('teams').get()).docs) d.id];
  });
  return ids;
}

void main() {
  setUpAll(loadAppFonts);

  group('Vào nhóm: ô Mã nhóm', () {
    testWidgets('bàn phím chữ Latin, tắt tự sửa / gợi ý / gạch ngang và ngoặc thông minh, phím Xong',
        (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call)));
      await t.pumpAndSettle();
      // Tự mở bàn phím cho ô mã nhóm.
      expect(_focused(t, _codeField), isTrue);
      expect(t.testTextInput.isVisible, isTrue);
      final args = t.testTextInput.setClientArgs!;
      expect((args['inputType'] as Map)['name'], 'TextInputType.visiblePassword');
      expect(args['autocorrect'], isFalse);
      expect(args['enableSuggestions'], isFalse);
      expect(args['smartDashesType'], '${SmartDashesType.disabled.index}');
      expect(args['smartQuotesType'], '${SmartQuotesType.disabled.index}');
      expect(args['inputAction'], '${TextInputAction.done}');
    }, variant: ios);

    testWidgets('bấm Xong ở ô mã là vào nhóm luôn (mã viết thường, tên mặc định)', (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call)));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'NhomJVB-01');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(joins.calls, [('nhomjvb-01', 'Team Pickleball')]);
    }, variant: ios);

    testWidgets('ô tên nhóm: viết hoa đầu câu, phím Xong cũng vào nhóm; để trống thì dùng tên mặc định',
        (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call)));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'abc123');
      await t.enterText(_nameField, '   ');
      final args = t.testTextInput.setClientArgs!;
      expect(args['textCapitalization'], '${TextCapitalization.sentences}');
      expect(args['inputAction'], '${TextInputAction.done}');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(joins.calls, [('abc123', 'Team Pickleball')]);
    }, variant: ios);

    testWidgets('mã chưa có nhóm: hỏi trước khi tạo; Huỷ thì không tạo, con trỏ quay lại ô mã',
        (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      final checked = <String>[];
      await t.pumpWidget(_gateApp(TeamGateScreen(
        onJoin: joins.call,
        teamExists: (id) async {
          checked.add(id);
          return false;
        },
      )));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'NhomJVB1');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(checked, ['nhomjvb1']);
      expect(find.text('Chưa có nhóm với mã "nhomjvb1"'), findsOneWidget);
      expect(joins.calls, isEmpty, reason: 'chưa được tạo nhóm khi người dùng chưa đồng ý');
      expect(find.byType(ButtonSpinner), findsNothing, reason: 'đang chờ người dùng, không chờ mạng');

      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(joins.calls, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      expect(_focused(t, _codeField), isTrue, reason: 'sửa mã ngay, khỏi chạm lại');
      expect(t.testTextInput.isVisible, isTrue);
      expect(_joinButton(t).onPressed, isNotNull);
    }, variant: ios);

    testWidgets('mã chưa có nhóm: bấm "Tạo nhóm mới" thì tạo với tên đã nhập', (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call, teamExists: (_) async => false)));
      await t.pumpAndSettle();
      await t.enterText(_nameField, 'Pickleball Cầu Giấy');
      await t.enterText(_codeField, 'caugiay2026');
      await t.tap(find.text('Vào nhóm'));
      await t.pumpAndSettle();
      expect(find.textContaining('Tạo nhóm mới "Pickleball Cầu Giấy"'), findsOneWidget);
      await t.tap(find.text('Tạo nhóm mới'));
      await t.pumpAndSettle();
      expect(joins.calls, [('caugiay2026', 'Pickleball Cầu Giấy')]);
    }, variant: ios);

    testWidgets('mã đã có nhóm: vào thẳng, không hỏi', (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call, teamExists: (_) async => true)));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'demo-team');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(joins.calls, [('demo-team', 'Team Pickleball')]);
    }, variant: ios);

    testWidgets('đang vào nhóm: nút xám có vòng quay, bấm Xong thêm lần nữa không gửi lại', (t) async {
      useDevice(t, Device.se);
      final joins = _Joins()..hold = Completer<void>();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call)));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'abc123');
      await t.tap(find.text('Vào nhóm'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      expect(_joinButton(t).onPressed, isNull);
      // Trong lúc chờ: chạm ô tên rồi bấm Xong.
      await t.tap(_nameField);
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(joins.calls, hasLength(1));
      joins.hold!.complete();
      await t.pumpAndSettle();
      expect(find.byType(ButtonSpinner), findsNothing);
    }, variant: ios);

    testWidgets('lỗi mạng khi kiểm tra mã: báo lỗi dễ hiểu, không vào nhóm, bấm lại được', (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      await t.pumpWidget(_gateApp(TeamGateScreen(
        onJoin: joins.call,
        teamExists: (_) async =>
            throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable', message: 'offline'),
      )));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'abc123');
      await t.tap(find.text('Vào nhóm'));
      await t.pumpAndSettle();
      expect(find.text('Không vào được nhóm: Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'),
          findsOneWidget);
      expect(joins.calls, isEmpty);
      expect(_joinButton(t).onPressed, isNotNull);
    }, variant: ios);

    testWidgets('kiểm tra mã treo quá 15 giây: báo mạng chậm thay vì quay mãi', (t) async {
      useDevice(t, Device.se);
      final joins = _Joins();
      final never = Completer<bool>();
      await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: joins.call, teamExists: (_) => never.future)));
      await t.pumpAndSettle();
      await t.enterText(_codeField, 'abc123');
      await t.tap(find.text('Vào nhóm'));
      await t.pump(const Duration(seconds: 5));
      expect(find.byType(ButtonSpinner), findsOneWidget);
      await t.pump(const Duration(seconds: 11));
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(find.text('Không vào được nhóm: Mạng chậm, chưa nhận được phản hồi'), findsOneWidget);
      expect(joins.calls, isEmpty);
    }, variant: ios);

    for (final d in [Device.se, Device.iphone15]) {
      testWidgets('${d.name}, chữ 1.35, có bàn phím: không tràn, ô mã nằm trên bàn phím, logo không '
          'chui dưới thanh trạng thái', (t) async {
        useDevice(t, d, textScale: 1.35);
        await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: _Joins().call)));
        await t.pumpAndSettle();
        await setKeyboard(t, d.keyboard);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(t.getRect(_codeField).bottom, lessThanOrEqualTo(d.size.height - d.keyboard));
        expect(t.getRect(find.byIcon(Icons.sports_tennis)).top, greaterThanOrEqualTo(d.top));
      }, variant: ios);
    }

    for (final (d, scale) in [(Device.se, 1.0), (Device.se, 2.0), (Device.iphone15, 1.0)]) {
      testWidgets('${d.name}, chữ $scale, có bàn phím: chuyển ô đi từ ô mã sang ô tên (hiện trên bàn '
          'phím) rồi mới tới nút "Vào nhóm"', (t) async {
        useDevice(t, d, textScale: scale);
        await t.pumpWidget(_gateApp(TeamGateScreen(onJoin: _Joins().call)));
        await t.pumpAndSettle();
        await setKeyboard(t, d.keyboard);
        await t.pumpAndSettle();
        expect(_focused(t, _codeField), isTrue);

        FocusManager.instance.primaryFocus!.nextFocus();
        await t.pumpAndSettle();
        expect(_focused(t, _nameField), isTrue, reason: 'ô kế tiếp là ô tên nhóm, không phải nút');
        final input = t.getRect(find.descendant(of: _nameField, matching: find.byType(EditableText)));
        expect(input.bottom, lessThanOrEqualTo(d.size.height - d.keyboard), reason: 'ô tên bị bàn phím che');

        FocusManager.instance.primaryFocus!.nextFocus();
        await t.pumpAndSettle();
        final focused = FocusManager.instance.primaryFocus!.context!;
        expect(
            find.ancestor(
                of: find.byElementPredicate((e) => e == focused),
                matching: find.byWidgetPredicate((w) => w is FilledButton)),
            findsOneWidget,
            reason: 'hết ô nhập mới tới nút "Vào nhóm"');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  group('Tổng quan: nút Nộp quỹ', () {
    testWidgets('người thường: hỏi mã quản trị TRƯỚC khi mở form; Huỷ thì ở lại Tổng quan', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      expect(find.text('Nộp quỹ'), findsOneWidget);
      await t.tap(find.text('Nộp quỹ'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.byType(DepositScreen), findsNothing, reason: 'chưa mở form khi chưa có quyền');

      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsNothing);
      expect(find.byType(DashboardScreen), findsOneWidget);
    }, variant: ios);

    testWidgets('người thường: nhập đúng mã thì mở luôn form Nộp quỹ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      await t.tap(find.text('Nộp quỹ'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(team.store.isAdmin, isTrue);
      expect(find.byType(DepositScreen), findsOneWidget);
    }, variant: ios);

    testWidgets('quản trị: vào form ngay, không hỏi mã', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      await t.tap(find.text('Nộp quỹ'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsNothing);
      expect(find.byType(DepositScreen), findsOneWidget);
    }, variant: ios);

    for (final (d, scale) in [(Device.se, 1.0), (Device.iphone15, 1.0), (Device.se, 1.35)]) {
      testWidgets(
          'thu quỹ ở sân (${d.name}, chữ x$scale): nộp lần lượt cho hai người sắp hết quỹ, thẻ '
          '"Sắp hết quỹ" ngắn đi rồi mất hẳn mà nút "Nộp quỹ" đứng yên; chạm đúng chỗ cũ là mở '
          'form Nộp quỹ', (t) async {
        useDevice(t, d, textScale: scale);
        // Hai người sắp hết quỹ (dưới 50.000đ): Thảo 40.000đ và Long 20.000đ.
        final team = await FakeTeam.create(t, extra: (db, team) async {
          await team.collection('ledger').add({
            'playerId': 'p8',
            'amount': -480000,
            'type': 'adjust',
            'note': 'Trả hộ',
            'date': Timestamp.now(),
            'createdAt': Timestamp.now(),
          });
        });
        await t.pumpWidget(team.app(const DashboardScreen()));
        await team.settle(t);
        expect(team.store.lowBalancePlayers, hasLength(2));
        final deposit = find.widgetWithText(FilledButton, 'Nộp quỹ');
        final spot = t.getRect(deposit);
        for (final name in ['Nguyễn Thị Phương Thảo', 'Phạm Hoàng Long']) {
          // Bấm theo thói quen, đúng chỗ nút vừa nằm.
          await t.tapAt(spot.center);
          await t.pumpAndSettle();
          expect(find.byType(DepositScreen), findsOneWidget, reason: 'trước khi nộp cho $name');
          expect(find.byType(SnackBar), findsNothing,
              reason: 'câu báo lần nộp trước không được che nút "Cập nhật quỹ"');
          await t.tap(find.text('Người nộp'));
          await t.pumpAndSettle();
          await t.tap(find.textContaining(name).last);
          await t.pumpAndSettle();
          await t.enterText(find.byType(TextFormField).at(0), '100000');
          await t.tap(find.text('Cập nhật quỹ'));
          await _settleApp(t);
          await t.pumpAndSettle();
          expect(find.byType(DepositScreen), findsNothing);
          expect(find.text('Đã cập nhật quỹ'), findsOneWidget);
          expect(t.getRect(deposit), spot, reason: 'sau khi nộp cho $name, nút "Nộp quỹ" đổi chỗ');
          // Nộp liền cho người sau, không đợi câu báo tự tắt.
        }
        expect(team.store.lowBalancePlayers, isEmpty);
        expect(find.textContaining('Sắp hết quỹ'), findsNothing, reason: 'thẻ đã mất hẳn');
        await t.tapAt(spot.center);
        await t.pumpAndSettle();
        expect(find.byType(DepositScreen), findsOneWidget);
      }, variant: ios);
    }
  });

  group('Tổng quan: chữ lớn', () {
    testWidgets('chip "Sắp hết quỹ": tên dài thì rút gọn tên, số dư luôn hiện đủ (iPhone SE, chữ 1.35)',
        (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t, admin: false, extra: _bigMoney);
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      expect(t.takeException(), isNull);
      final low = team.store.lowBalancePlayers;
      expect(low.map((p) => p.name), containsAll(['Trần Đức Minh Khôi', 'Nguyễn Thị Phương Thảo']));
      for (final p in low) {
        final amount = find.text(': ${vnd(team.store.balanceOf(p.id))}');
        final chip = find.ancestor(of: amount, matching: find.byType(Chip));
        expect(chip, findsOneWidget, reason: p.name);
        final para = t.renderObject<RenderParagraph>(amount);
        // Hiện trọn: bề rộng vẽ bằng bề rộng cả chuỗi (bị mờ / cắt thì hẹp hơn).
        expect(para.size.width, closeTo(para.getMaxIntrinsicWidth(double.infinity), 0.5),
            reason: 'số dư của ${p.name} bị cắt');
        expect(para.didExceedMaxLines, isFalse, reason: 'số dư của ${p.name} bị cắt');
        expect(t.getRect(amount).right, lessThanOrEqualTo(t.getRect(chip).right));
        final name = t.renderObject<RenderParagraph>(
            find.descendant(of: chip, matching: find.text(p.name)));
        // Chỉ tên bị rút gọn ("…"), không mất chữ nào của số tiền.
        expect(name.size.width + para.size.width,
            lessThanOrEqualTo(t.getSize(chip).width));
      }
      // Tên dài nhất thật sự phải rút gọn ở cỡ chữ này (đúng cảnh lỗi cũ).
      final longest = find.descendant(
          of: find.ancestor(of: find.text(': ${vnd(team.store.balanceOf('p3'))}'), matching: find.byType(Chip)),
          matching: find.text('Nguyễn Thị Phương Thảo'));
      expect(t.renderObject<RenderParagraph>(longest).didExceedMaxLines, isTrue);
    }, variant: ios);

    for (final scale in [1.35, 1.65]) {
      testWidgets('thẻ Quỹ chung / Tổng quỹ cá nhân: số tiền lớn nằm gọn một dòng (iPhone SE, chữ $scale)',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t, admin: false, extra: _bigMoney);
        await t.pumpWidget(team.app(const DashboardScreen()));
        await team.settle(t);
        expect(t.takeException(), isNull);
        final values = [vnd(team.store.commonFund), vnd(team.store.totalPlayerBalance)];
        expect(values.every((v) => v.length >= 11), isTrue, reason: 'cần số đủ lớn: $values');
        for (final v in values) {
          final text = find.text(v).first;
          final card = find.ancestor(of: text, matching: find.byType(Card)).first;
          // Một dòng: cao chưa tới 2 lần cỡ chữ (xuống dòng thì gấp đôi).
          expect(t.renderObject<RenderParagraph>(text).size.height, lessThan(18 * scale * 2), reason: v);
          final r = t.getRect(text);
          final c = t.getRect(card);
          expect(r.left, greaterThanOrEqualTo(c.left));
          expect(r.right, lessThanOrEqualTo(c.right), reason: v);
        }
        // Hai thẻ cao bằng nhau.
        final cards = find.ancestor(of: find.text('Quỹ chung').first, matching: find.byType(Card));
        final other = find.ancestor(of: find.text('Tổng quỹ cá nhân'), matching: find.byType(Card));
        expect(t.getSize(cards.first).height, t.getSize(other.first).height);
      }, variant: ios);
    }

    testWidgets('quản trị, có bot Zalo, iPhone SE chữ 1.35: cuộn hết Tổng quan không tràn chỗ nào',
        (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t, extra: _bigMoney, settings: {'zaloBotToken': 'bot-thu'});
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      expect(find.text('Giục nạp quỹ qua Zalo (kèm QR)'), findsOneWidget);
      expect(t.takeException(), isNull);
      final position = t.state<ScrollableState>(verticalList()).position;
      for (var i = 0; i < 20 && position.pixels < position.maxScrollExtent; i++) {
        await t.drag(verticalList(), const Offset(0, -300));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      expect(position.pixels, position.maxScrollExtent, reason: 'đã cuộn tới cuối');
    }, variant: ios);
  });

  group('Tổng quan: Giục nạp quỹ qua Zalo', () {
    testWidgets('lỗi cấu hình bot: báo câu tiếng Việt gọn, không kèm chữ "Exception"', (t) async {
      useDevice(t, Device.iphone15);
      // Có bot nhưng chưa chọn nhóm Zalo: gửi là lỗi ngay, không gọi mạng.
      final team = await FakeTeam.create(t, settings: {'zaloBotToken': 'bot-thu'});
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      await t.tap(find.text('Giục nạp quỹ qua Zalo (kèm QR)'));
      await t.pumpAndSettle();
      expect(find.text('Không gửi được: Chưa chọn nhóm Zalo (Cài đặt → Zalo Bot).'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
    }, variant: ios);

    testWidgets('người thường bấm rồi Huỷ hộp nhập mã: không gửi, nút vẫn bấm được', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, settings: {'zaloBotToken': 'bot-thu'});
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      await t.tap(find.text('Giục nạp quỹ qua Zalo (kèm QR)'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Giục nạp quỹ qua Zalo (kèm QR)'))
          .onPressed, isNotNull);
    }, variant: ios);
  });

  group('Thanh tab dưới', () {
    const labels = ['Tổng quan', 'Buổi chơi', 'Người chơi', 'Chi phí', 'Cài đặt'];
    const icons = [
      Icons.dashboard, // tab đang chọn
      Icons.sports_tennis_outlined,
      Icons.people_outline,
      Icons.receipt_long_outlined,
      Icons.settings_outlined,
    ];

    for (final (d, scale, bold) in [
      (Device.se, 1.24, false),
      (Device.se, 1.35, false),
      (Device.iphone15, 1.35, false),
      (Device.se, 2.0, false),
      (Device.se, 1.35, true),
      (_zoomed, 1.0, false),
      (_zoomed, 1.35, false),
      (_zoomed, 1.35, true),
    ]) {
      testWidgets('${d.name}, chữ $scale${bold ? ', chữ đậm' : ''}: nhãn tab một dòng, biểu tượng '
          'thẳng hàng', (t) async {
        useDevice(t, d, textScale: scale);
        if (bold) {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(boldText: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        }
        final team = await FakeTeam.create(t, admin: false);
        await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
        await team.settle(t);
        expect(t.takeException(), isNull);
        final bar = find.byType(NavigationBar);
        final heights = {
          for (final l in labels) t.getSize(find.descendant(of: bar, matching: find.text(l))).height,
        };
        expect(heights, hasLength(1), reason: 'có nhãn xuống 2 dòng: $heights');
        final tops = {
          for (final i in icons) t.getRect(find.descendant(of: bar, matching: find.byIcon(i))).top,
        };
        expect(tops, hasLength(1), reason: 'hàng biểu tượng lệch nhau: $tops');
        // Nhãn vẫn nằm trọn trong màn hình.
        for (final l in labels) {
          expect(t.getRect(find.descendant(of: bar, matching: find.text(l))).bottom,
              lessThanOrEqualTo(d.size.height - d.bottom));
        }
      }, variant: ios);
    }

    testWidgets('chuyển tab vẫn chạy', (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Cài đặt')));
      await t.pumpAndSettle();
      expect(t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 4);
    }, variant: ios);

    testWidgets('${_zoomed.name}, chữ 1.35: bật Chữ đậm thì nhãn được đo bằng chữ đậm, thu nhỏ thêm '
        'cho vừa', (t) async {
      useDevice(t, _zoomed, textScale: 1.35);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      final label = find.descendant(of: find.byType(NavigationBar), matching: find.text('Người chơi'));
      final normal = MediaQuery.textScalerOf(t.element(label)).scale(1);
      expect(normal, lessThan(1.35), reason: 'màn 320pt: nhãn đã phải thu nhỏ');

      t.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(boldText: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await t.pumpAndSettle();
      expect(t.renderObject<RenderParagraph>(label).text.style?.fontWeight, FontWeight.bold,
          reason: 'nhãn vẽ bằng chữ đậm');
      // Chữ đậm rộng hơn chữ thường: đo bằng chữ thường thì nhãn to bằng lúc
      // chưa bật, trên máy thật "Người chơi" lại xuống 2 dòng.
      expect(MediaQuery.textScalerOf(t.element(label)).scale(1), lessThan(normal));
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  group('Nút nổi của tab: thanh báo không che nút', () {
    Future<FakeTeam> openTab(WidgetTester t, Device d, String tab) async {
      useDevice(t, d);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(tab)));
      await t.pumpAndSettle();
      return team;
    }

    /// Câu báo dài (hai dòng) của một việc khác, để hiện lâu: nội dung không quan
    /// trọng, chỉ cần thanh báo cao ít nhất bằng câu báo dài của app.
    const longSnack = 'Câu báo dài của một việc khác, còn hiện ở đáy màn hình tới khi người '
        'dùng cất đi hay có câu báo mới thay.';

    for (final d in [Device.se, Device.iphone15]) {
      for (final (tab, label, opened) in [
        ('Buổi chơi', 'Tạo buổi / vote', find.byType(SessionFormScreen)),
        ('Người chơi', 'Thêm', find.text('Thêm người chơi')),
        ('Chi phí', 'Thêm chi phí', find.byType(ExpenseFormScreen)),
      ]) {
        testWidgets('${d.name}, tab $tab: thanh báo dài của việc khác còn hiện lâu thì nút '
            '"$label" nằm trên thanh báo, bấm là mở ngay', (t) async {
          await openTab(t, d, tab);
          ScaffoldMessenger.of(t.element(find.byType(HomeScreen))).showSnackBar(
              const SnackBar(content: Text(longSnack), duration: Duration(days: 1)));
          await t.pumpAndSettle();
          final fab = find.widgetWithText(FloatingActionButton, label);
          expect(fab, findsOneWidget);
          expect(t.getRect(fab).bottom, lessThanOrEqualTo(t.getRect(find.byType(SnackBar)).top),
              reason: 'thanh báo đè lên nút: bấm nút là trúng thanh báo');
          await t.tap(fab);
          await t.pumpAndSettle();
          expect(opened, findsOneWidget);
          expect(t.takeException(), isNull);
        }, variant: ios);
      }
    }

    testWidgets('iPhone SE, tab Người chơi: thêm liền hai người, bấm "Thêm" lại ngay lúc câu '
        '"Đã thêm…" còn hiện', (t) async {
      final team = await openTab(t, Device.se, 'Người chơi');
      for (final name in ['Minh Anh', 'Quốc Bảo']) {
        await t.tap(find.widgetWithText(FloatingActionButton, 'Thêm'));
        await t.pumpAndSettle();
        expect(find.text('Thêm người chơi'), findsOneWidget, reason: 'bấm "Thêm" phải mở hộp thêm');
        await t.enterText(find.widgetWithText(TextFormField, 'Tên *'), name);
        await t.tap(find.text('Lưu'));
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.text('Đã thêm $name'), findsOneWidget);
      }
      expect(team.store.players.map((p) => p.name), containsAll(['Minh Anh', 'Quốc Bảo']));
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets('chuyển tab: mỗi tab đúng nút của nó, Tổng quan và Cài đặt không có nút nổi',
        (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(HomeScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      for (final (tab, label) in [
        ('Buổi chơi', 'Tạo buổi / vote'),
        ('Người chơi', 'Thêm'),
        ('Chi phí', 'Thêm chi phí'),
        ('Cài đặt', null),
        ('Tổng quan', null),
      ]) {
        await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(tab)));
        await t.pumpAndSettle();
        expect(find.byType(FloatingActionButton), label == null ? findsNothing : findsOneWidget,
            reason: tab);
        if (label != null) expect(find.widgetWithText(FloatingActionButton, label), findsOneWidget);
      }
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  group('App thật: vào nhóm', () {
    testWidgets('gõ mã chưa có nhóm: hỏi lại trước khi tạo; Huỷ thì không ghi gì, vẫn ở màn vào nhóm',
        (t) async {
      useDevice(t, Device.se);
      final db = await _pumpApp(t);
      await t.enterText(_codeField, 'NhomCauGiay2');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Chưa có nhóm với mã "nhomcaugiay2"'), findsOneWidget);

      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(TeamGateScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(await _teamIds(t, db), ['nhomcaugiay'], reason: 'gõ nhầm mã không được tạo nhóm trống');
      expect((await SharedPreferences.getInstance()).getString('teamId'), isNull);
    }, variant: ios);

    testWidgets('gõ mã đã có nhóm: vào thẳng Tổng quan, không hỏi, không ghi đè tên nhóm, nhớ mã',
        (t) async {
      useDevice(t, Device.se);
      final db = await _pumpApp(t);
      await t.enterText(_codeField, 'NhomCauGiay');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await _settleApp(t);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.text('Pickleball Cầu Giấy'), findsOneWidget, reason: 'tên nhóm trên Tổng quan');
      expect(await _teamIds(t, db), ['nhomcaugiay']);
      late Map<String, dynamic>? team;
      await t.runAsync(() async {
        team = (await db.collection('teams').doc('nhomcaugiay').get()).data();
      });
      expect(team!['name'], 'Pickleball Cầu Giấy');
      expect((await SharedPreferences.getInstance()).getString('teamId'), 'nhomcaugiay');
    }, variant: ios);

    testWidgets('mã chưa có nhóm, bấm "Tạo nhóm mới": tạo nhóm với tên đã nhập rồi vào Tổng quan',
        (t) async {
      useDevice(t, Device.se);
      final db = await _pumpApp(t);
      await t.enterText(_nameField, 'Pickleball Hồ Tây');
      await t.enterText(_codeField, 'hotay2026');
      await t.tap(find.text('Vào nhóm'));
      await t.pumpAndSettle();
      await t.tap(find.text('Tạo nhóm mới'));
      await _settleApp(t);
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.text('Pickleball Hồ Tây'), findsOneWidget);
      expect(await _teamIds(t, db), unorderedEquals(['nhomcaugiay', 'hotay2026']));
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsNothing,
          reason: 'máy chủ đã nhận, không báo chờ mạng');
    }, variant: ios);

    testWidgets('mạng rớt ngay lúc bấm "Tạo nhóm mới": quá 8 giây thì vào nhóm vừa lưu trên máy, '
        'báo sẽ gửi khi có mạng', (t) async {
      useDevice(t, Device.se);
      await _pumpApp(t, net: _Net.noAck);
      await t.enterText(_nameField, 'Pickleball Hồ Tây');
      await t.enterText(_codeField, 'hotay2026');
      await t.tap(find.text('Vào nhóm'));
      await t.pumpAndSettle();
      await t.tap(find.text('Tạo nhóm mới'));
      await t.pump();
      await t.pump(const Duration(seconds: 5));
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'đang chờ máy chủ');
      await t.pump(const Duration(seconds: 4));
      await _settleApp(t);
      expect(find.byType(DashboardScreen), findsOneWidget, reason: 'không quay mãi ở màn vào nhóm');
      expect(find.text('Pickleball Hồ Tây'), findsOneWidget);
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      expect((await SharedPreferences.getInstance()).getString('teamId'), 'hotay2026');
    }, variant: ios);

    testWidgets('tạo nhóm mới kẹt ở bước đọc nhóm: quá 8 giây báo mạng chậm, ở lại màn vào nhóm, bấm '
        'lại được', (t) async {
      useDevice(t, Device.se);
      final db = await _pumpApp(t, net: _Net.stuckReading);
      await t.enterText(_codeField, 'hotay2026');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await t.tap(find.text('Tạo nhóm mới'));
      await t.pump();
      await t.pump(const Duration(seconds: 5));
      expect(find.byType(ButtonSpinner), findsOneWidget);
      await t.pump(const Duration(seconds: 4));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(find.text('Không vào được nhóm: Mạng chậm, chưa nhận được phản hồi'), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing, reason: 'nhóm chưa có trên máy: không vào nhóm trống');
      expect(_joinButton(t).onPressed, isNotNull);
      expect(await _teamIds(t, db), ['nhomcaugiay']);
    }, variant: ios);

    testWidgets('đăng nhập treo lúc vào nhóm (sóng yếu): 15 giây thì báo mạng chậm, thôi quay', (t) async {
      useDevice(t, Device.se);
      await _pumpApp(t, auth: _SignInHangs());
      await t.enterText(_codeField, 'NhomCauGiay');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await t.pump(const Duration(seconds: 10));
      expect(find.byType(ButtonSpinner), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(find.text('Không vào được nhóm: Mạng chậm, chưa nhận được phản hồi'), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(_joinButton(t).onPressed, isNotNull);
    }, variant: ios);

    testWidgets('mất mạng hẳn lúc tạo nhóm: báo lỗi ngay (không chờ 8 giây), ở lại, bấm lại được',
        (t) async {
      useDevice(t, Device.se);
      await _pumpApp(t, net: _Net.down);
      await t.enterText(_codeField, 'hotay2026');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await t.tap(find.text('Tạo nhóm mới'));
      await t.pump();
      await t.pump();
      expect(find.text('Không vào được nhóm: Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'),
          findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);
      expect(find.byType(HomeScreen), findsNothing);
      expect(_joinButton(t).onPressed, isNotNull);
    }, variant: ios);
  });

  group('Chữ trợ năng rất lớn: dòng có số tiền', () {
    final screens = <String, Widget>{
      'Tổng quan': const DashboardScreen(),
      'Quỹ chung': const CommonFundScreen(),
      // Có dòng "Điều chỉnh" số lớn kèm nút xoá.
      'Chi tiết người chơi': const PlayerDetailScreen(playerId: 'p4'),
    };
    for (final (d, scale) in [
      (Device.se, 2.35),
      (Device.se, 2.76),
      (Device.iphone15, 2.35),
      (Device.iphone15, 2.76),
      (Device.se, 3.12),
      (_zoomed, 1.65),
    ]) {
      for (final e in screens.entries) {
        testWidgets('${e.key}, ${d.name}, chữ $scale: tên không bị bẻ giữa từ, số tiền nằm trọn một dòng',
            (t) async {
          useDevice(t, d, textScale: scale);
          // Nhóm chưa đặt mã quản trị: Tổng quan có thêm dòng nhắc đặt mã.
          final team = await FakeTeam.create(t, hasAdminPin: false, extra: _bigMoney);
          await t.pumpWidget(team.app(e.value));
          await team.settle(t);
          expect(t.takeException(), isNull);
          await _scrollCheckingRows(t, '${e.key} ${d.name} x$scale');
        }, variant: ios);
      }
    }

    testWidgets('cỡ chữ thường: số tiền vẫn ở cuối dòng, ngang hàng tên', (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t, extra: _bigMoney);
      await t.pumpWidget(team.app(const CommonFundScreen()));
      await team.settle(t);
      final row = find.ancestor(of: find.text(vndSigned(14950000)), matching: find.byType(LedgerTile));
      final title = t.getRect(find.descendant(of: row, matching: find.text('Nộp quỹ chung')));
      final amount = t.getRect(find.text(vndSigned(14950000)));
      expect(amount.left, greaterThan(title.right));
      expect(amount.top, lessThan(title.bottom));
    }, variant: ios);

    for (final (d, scale) in [(_zoomed, 2.35), (_zoomed, 2.76), (_zoomed, 3.12), (Device.se, 3.12)]) {
      testWidgets('chip "Sắp hết quỹ", ${d.name}, chữ $scale: không tràn, số dư hiện đủ trong chip',
          (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t, admin: false, extra: _bigMoney);
        await t.pumpWidget(team.app(const DashboardScreen()));
        await team.settle(t);
        expect(t.takeException(), isNull);
        for (final p in team.store.lowBalancePlayers) {
          final amount = find.text(': ${vnd(team.store.balanceOf(p.id))}');
          // Chữ cực lớn: hàng thao tác nhanh (nằm trên thẻ "Sắp hết quỹ") đã
          // chiếm gần hết màn hình đầu, cuộn tới chip rồi mới đo.
          await t.scrollUntilVisible(amount, 100, scrollable: verticalList());
          await t.pumpAndSettle();
          final chip = find.ancestor(of: amount, matching: find.byType(Chip));
          final para = t.renderObject<RenderParagraph>(amount);
          expect(para.size.width, closeTo(para.getMaxIntrinsicWidth(double.infinity), 0.5),
              reason: 'số dư của ${p.name} bị cắt');
          expect(t.getRect(amount).right, lessThanOrEqualTo(t.getRect(chip).right), reason: p.name);
        }
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });

  group('Tổng quan: Giục nạp quỹ khi mất mạng', () {
    const bot = {'zaloBotToken': 'bot-thu', 'zaloGroupId': 'g1'};
    const webhook = {
      ...bot,
      'zaloWebhookUrl': 'https://pickleball-bot.example.workers.dev',
      'zaloWebhookSecret': 's3cret',
    };
    for (final (label, settings, reason) in [
      ('có webhook (gửi kèm QR)', webhook, 'Không kết nối được, kiểm tra mạng rồi thử lại'),
      ('không webhook (gửi thẳng Zalo)', bot, 'Không kết nối được Zalo, kiểm tra mạng rồi thử lại'),
    ]) {
      testWidgets('$label: báo câu tiếng Việt, không lộ địa chỉ webhook hay mã nhóm, bấm lại được',
          (t) async {
        useDevice(t, Device.iphone15);
        _useHttp(_NoNetwork());
        final team = await FakeTeam.create(t, settings: settings);
        await t.pumpWidget(team.app(const DashboardScreen()));
        await team.settle(t);
        await t.tap(find.text('Giục nạp quỹ qua Zalo (kèm QR)'));
        await t.pump();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.text('Không gửi được: $reason'), findsOneWidget);
        for (final leak in ['Exception', 'workers.dev', 'uri=', FakeTeam.teamId, 'Zalo Bot:']) {
          expect(find.textContaining(leak), findsNothing, reason: leak);
        }
        expect(find.byType(ButtonSpinner), findsNothing);
      }, variant: ios);
    }

    testWidgets('sóng yếu, webhook không trả lời: 20 giây thì báo mạng chậm, thôi quay', (t) async {
      useDevice(t, Device.iphone15);
      _useHttp(_NoNetwork(hang: true));
      final team = await FakeTeam.create(t, settings: webhook);
      await t.pumpWidget(team.app(const DashboardScreen()));
      await team.settle(t);
      await t.tap(find.text('Giục nạp quỹ qua Zalo (kèm QR)'));
      await t.pump();
      await t.pump(const Duration(seconds: 15));
      expect(find.byType(ButtonSpinner), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(find.text('Không gửi được: Mạng chậm, chưa nhận được phản hồi'), findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);
    }, variant: ios);
  });
}
