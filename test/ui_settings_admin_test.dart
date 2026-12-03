// Màn Cài đặt, Zalo Bot và các hộp nhập mã bảo mật quản trị trên iPhone:
// phím Tiếp / Xong của bàn phím, hộp không tràn khi chữ lớn hoặc bàn phím
// bật, hỏi mã TRƯỚC khi sửa, đang lưu thì nút quay, lỗi hiện đúng chỗ bằng
// tiếng Việt. Số thứ tự (#..) là mục trong bản rà soát giao diện.
import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pickleball_fund/screens/settings/settings_screen.dart';
import 'package:pickleball_fund/screens/settings/zalo_bot_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/widgets/admin_gate.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';

import 'support/harness.dart';

// ------------------------------------------------------------------ tiện ích

Finder _inDialog(Finder f) => find.descendant(of: find.byType(AlertDialog), matching: f);

/// Ô nhập theo nhãn.
Finder _field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
    description: 'ô "$label"');

/// Ô nhập duy nhất trong hộp thoại đang mở.
Finder get _dialogField => _inDialog(find.byType(TextField));

EditableText _editable(WidgetTester t, Finder field) =>
    t.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));

bool _focused(WidgetTester t, Finder field) => _editable(t, field).focusNode.hasFocus;

String _text(WidgetTester t, Finder field) => _editable(t, field).controller.text;

String? _errorOf(WidgetTester t, String label) =>
    t.widget<TextField>(_field(label)).decoration?.errorText;

FilledButton _primary(WidgetTester t) => t.widget<FilledButton>(_inDialog(find.byType(FilledButton)));

/// [f] nằm trọn trong phần cuộn nhìn thấy của hộp thoại: không khuất sau hàng
/// nút hay mép trên (ô nhập tính cả nhãn và dòng báo lỗi bên dưới).
void _expectInView(WidgetTester t, Finder f, {String? reason}) {
  final view = t.getRect(_inDialog(find.byType(SingleChildScrollView)));
  final r = t.getRect(f);
  expect(r.top, greaterThanOrEqualTo(view.top - 0.5), reason: reason);
  expect(r.bottom, lessThanOrEqualTo(view.bottom + 0.5), reason: reason);
}

/// Cấu hình bàn phím app gửi cho iOS cho ô đang nhập.
Map<String, dynamic> get _keyboardArgs =>
    TestWidgetsFlutterBinding.instance.testTextInput.setClientArgs!;

/// Gõ vào ô đang có con trỏ (không chạm lại ô, để thử đúng chuyện con trỏ tự chuyển).
Future<void> _type(WidgetTester t, String text) async {
  t.testTextInput.enterText(text);
  await t.pump();
}

Future<void> _press(WidgetTester t, TextInputAction action) async {
  await t.testTextInput.receiveAction(action);
  await t.pump();
}

/// Bàn phím trồi lên dần theo từng khung hình, chậm dần ở cuối (như iPhone),
/// không nhảy một lần như [setKeyboard].
Future<void> _slideKeyboardUp(WidgetTester t, double height) async {
  const frames = 20;
  for (var i = 1; i <= frames; i++) {
    final left = 1 - i / frames;
    await setKeyboard(t, height * (1 - left * left));
    await t.pump(const Duration(milliseconds: 16));
  }
  await t.pumpAndSettle();
}

/// Màn có nút "Sửa" gọi requireAdmin (như mọi nút sửa trong app) và ổ khoá
/// trên thanh tiêu đề.
Widget _gate(void Function(bool) onResult) => Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(title: const Text('Màn dưới'), actions: const [AdminLockButton()]),
        body: Center(
          child: TextButton(
            onPressed: () async => onResult(await requireAdmin(context)),
            child: const Text('Sửa'),
          ),
        ),
      ),
    );

Future<void> _openSettings(WidgetTester t, FakeTeam team) async {
  await t.pumpWidget(team.app(SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
  await team.settle(t);
}

Future<void> _openChangePin(WidgetTester t, FakeTeam team) async {
  await _openSettings(t, team);
  await t.tap(find.text('Mã bảo mật quản trị'));
  await t.pumpAndSettle();
  await t.tap(find.text('Đổi mã bảo mật'));
  await t.pumpAndSettle();
}

Future<Map<String, dynamic>> _doc(WidgetTester t, DocumentReference<Map<String, dynamic>> ref) async {
  late Map<String, dynamic> d;
  await t.runAsync(() async => d = (await ref.get()).data() ?? {});
  return d;
}

const _bot = {'zaloBotToken': 'tok-123', 'zaloBotName': 'Bot PB'};

final _group = {
  'zaloChats': {
    'g1': {
      'chatId': 'g1',
      'isGroup': true,
      'lastFromName': 'Bình',
      'lastText': '@Bot PB 1',
      'lastDate': Timestamp.fromDate(DateTime(2026, 11, 30)),
    },
  },
};

/// Người chơi p0 (An) đã liên kết Zalo.
Future<void> _linkAn(FakeFirebaseFirestore db, DocumentReference<Map<String, dynamic>> team) =>
    team.collection('players').doc('p0').update({'zaloId': 'z0', 'zaloName': 'An Zalo'});

/// Một nhóm Zalo bot đã thấy tin (để chọn làm nhóm nhận vote).
Map<String, dynamic> _chat(String id, String from, DateTime date) => {
      'chatId': id,
      'isGroup': true,
      'lastFromName': from,
      'lastText': '@Bot PB 1',
      'lastDate': Timestamp.fromDate(date),
    };

/// Một tin nhắn trong nhóm Zalo (kết quả getUpdates).
Map<String, dynamic> _msg(String fromId, String name, String text) => {
      'event_name': 'message.text.received',
      'message': {
        'message_id': 'msg-$fromId-$text',
        'from': {'id': fromId, 'display_name': name},
        'chat': {'id': 'g1', 'chat_type': 'GROUP'},
        'text': text,
        'date': DateTime.now().millisecondsSinceEpoch,
      },
    };

/// Zalo giả: ghi lại mọi lệnh gọi; getUpdates chờ [pollDelay] (long polling)
/// rồi trả [updates].
class _Zalo {
  final calls = <String>[];
  List<Map<String, dynamic>> updates = const [];
  Duration pollDelay = const Duration(seconds: 2);

  http.Client client() => MockClient((req) async {
        final method = req.url.pathSegments.last;
        calls.add(method);
        switch (method) {
          case 'getUpdates':
            await Future<void>.delayed(pollDelay);
            return _ok(updates);
          case 'getMe':
            return _ok({'id': 'b1', 'display_name': 'Bot PB', 'can_join_groups': true});
          case 'sendMessage':
            return _ok({'message_id': 'm${calls.length}'});
          case 'setWebhook':
            return _ok({
              'verification': {'ok': true, 'outcome': 'ok'},
            });
        }
        return _ok(true);
      });

  static http.Response _ok(Object result) => http.Response(
      jsonEncode({'ok': true, 'result': result}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});
}

/// Chữ chỉ để giữ chỗ (nằm trong Visibility ẩn): không vẽ, VoiceOver không đọc.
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

/// Chữ [text] đang hiện (bỏ qua bản ẩn giữ chỗ), kể cả khi vừa cuộn khuất mép
/// trên danh sách.
Finder _shown(String text) => find.byElementPredicate(
    (e) => e.widget is Text && (e.widget as Text).data == text && !_hidden(e),
    skipOffstage: false);

Finder _shownContaining(String part) => find.byElementPredicate(
    (e) => e.widget is Text && ((e.widget as Text).data ?? '').contains(part) && !_hidden(e),
    skipOffstage: false);

/// Câu ⏳ khi vote lấy từ Zalo chưa lưu xong sau 8 giây.
const _votesWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. App sẽ lưu tiếp khi có '
    'mạng (đừng tắt app).';

/// Nút (bất kỳ kiểu nào) có nhãn [label].
ButtonStyleButton _button(WidgetTester t, String label) => t.widget<ButtonStyleButton>(
    find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()).first);

/// Không tiêu đề dòng danh sách nào hẹp hơn chữ dài nhất của nó: chữ trợ năng
/// rất lớn mà phần đầu / cuối dòng chiếm hết bề ngang thì tên bị bẻ mỗi dòng
/// một chữ cái.
void _expectTitlesFitWords(WidgetTester t) {
  for (final tile in t.widgetList<ListTile>(find.byType(ListTile))) {
    final title = tile.title;
    if (title == null) continue;
    final p = t.renderObject<RenderParagraph>(
        find.descendant(of: find.byWidget(title), matching: find.byType(RichText)).first);
    final text = p.text.toPlainText();
    for (final word in text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty)) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: p.text.style),
        textDirection: TextDirection.ltr,
        textScaler: p.textScaler,
      )..layout();
      expect(painter.width, lessThanOrEqualTo(p.constraints.maxWidth + 0.5),
          reason: 'chữ "$word" của "$text" bị bẻ (rộng ${painter.width.toStringAsFixed(0)}, '
              'ô tiêu đề ${p.constraints.maxWidth.toStringAsFixed(0)})');
      painter.dispose();
    }
  }
}

// ------------------------------------- nhóm tự dựng: chặn / làm lỗi lệnh ghi

/// Lệnh ghi cài đặt / người chơi chờ [gate] (để thấy lúc đang lưu) rồi ném
/// [error] nếu có (giả lập máy chủ từ chối).
class _GateRepo extends TeamRepository {
  _GateRepo(super.teamId, {super.firestore}) {
    sendBatch = FakeTeam.fakeSend;
  }

  Completer<void>? gate;
  Object? error;
  int writes = 0;

  /// Đặt thì lệnh ghi uid quản trị (đặt mã lần đầu) chờ tới khi hoàn thành.
  Completer<void>? claimGate;

  Future<void> _guard(Future<void> Function() write) async {
    writes++;
    if (gate != null) await gate!.future;
    if (error != null) throw error!;
    await write();
  }

  @override
  Future<void> updateSettings(Map<String, dynamic> data) =>
      _guard(() => super.updateSettings(data));

  @override
  Future<void> updatePlayer(String id, Map<String, dynamic> data) =>
      _guard(() => super.updatePlayer(id, data));

  @override
  Future<void> claimAdmin(String uid) async {
    if (claimGate != null) await claimGate!.future;
    await super.claimAdmin(uid);
  }
}

/// Đăng nhập giả: mỗi lần mở khoá có độ trễ riêng, và khoá lại thì chậm như
/// thật: đăng xuất ngay trên máy, tài khoản xem (ẩn danh) cần mạng nên về sau
/// mới thay chỗ tài khoản đang đăng nhập, kể cả tài khoản vừa mở khoá xong.
class _SlowAuth extends FakeAuth {
  _SlowAuth() : super(admin: false);

  final unlockDelays = <Duration>[];
  Duration lockDelay = Duration.zero;
  int lockCalls = 0;

  @override
  Future<String> unlock(String teamId, String pin) async {
    unlockCalls++;
    final d = unlockDelays.isEmpty ? Duration.zero : unlockDelays.removeAt(0);
    await Future<void>.delayed(d);
    if (pin != this.pin) throw FirebaseAuthException(code: 'wrong-password');
    setAdmin(true);
    return kAdminUid;
  }

  @override
  Future<void> lock() async {
    lockCalls++;
    setAdmin(false);
    await Future<void>.delayed(lockDelay);
    setAdmin(false);
  }
}

/// Firebase chặn tạm vì thử sai nhiều lần: câu báo dài nhất của hộp mở khoá.
class _ThrottledAuth extends FakeAuth {
  _ThrottledAuth() : super(admin: false);

  @override
  Future<String> unlock(String teamId, String pin) async {
    unlockCalls++;
    throw FirebaseAuthException(code: 'too-many-requests');
  }
}

class _Team {
  _Team(this.repo, this.store);
  final _GateRepo repo;
  final TeamStore store;

  static Future<_Team> create(WidgetTester t,
      {FakeAuth? auth, Map<String, dynamic> settings = const {}}) async {
    late _Team team;
    await t.runAsync(() async {
      final db = FakeFirebaseFirestore();
      final doc = db.collection('teams').doc(FakeTeam.teamId);
      await doc.set({
        'name': 'Nhóm thử',
        'lowBalanceThreshold': 50000,
        'adminUid': kAdminUid,
        ...settings,
      });
      await doc.collection('players').doc('p0').set({
        'name': 'An',
        'active': true,
        'zaloId': 'z0',
        'zaloName': 'An Zalo',
        'createdAt': Timestamp.now(),
      });
      final repo = _GateRepo(FakeTeam.teamId, firestore: db);
      final store = TeamStore(repo, auth: auth ?? FakeAuth());
      for (var i = 0; i < 50 && (store.players.isEmpty || store.settings.adminUid.isEmpty); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      team = _Team(repo, store);
    });
    addTearDown(team.store.dispose);
    return team;
  }

  /// Giống FakeTeam.app (và lib/main.dart).
  Widget app(Widget home) => TeamScope(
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

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
  }

  /// Như [create] nhưng trên nhóm mẫu đầy đủ của [seed] (có buổi B1 để vote).
  static Future<_Team> over(WidgetTester t, FakeTeam seed) async {
    late _Team team;
    await t.runAsync(() async {
      final repo = _GateRepo(FakeTeam.teamId, firestore: seed.db);
      final store = TeamStore(repo, auth: FakeAuth());
      for (var i = 0; i < 50 && (store.players.isEmpty || store.sessions.isEmpty); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      team = _Team(repo, store);
    });
    addTearDown(team.store.dispose);
    return team;
  }
}

void main() {
  setUpAll(loadAppFonts);

  // ======================================================= mã bảo mật quản trị
  group('hộp Mã bảo mật quản trị (mở khoá)', () {
    for (final (device, scale) in [(Device.se, 1.35), (Device.iphone15, 1.35), (Device.se, 2.0)]) {
      testWidgets('#68 #106 #113: tiêu đề xuống dòng, không tràn (${device.name}, chữ x$scale)',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t, admin: false);
        await t.pumpWidget(team.app(_gate((_) {})));
        await t.tap(find.text('Sửa'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'tiêu đề cũ là Row không co được → tràn');
        final dialog = t.getRect(find.byType(AlertDialog));
        final title = t.getRect(find.text('Mã bảo mật quản trị'));
        expect(title.left, greaterThanOrEqualTo(dialog.left));
        expect(title.right, lessThanOrEqualTo(dialog.right));
        expect(t.widget<AlertDialog>(find.byType(AlertDialog)).icon, isNotNull,
            reason: 'ổ khoá đặt ở chỗ biểu tượng của hộp, tiêu đề là chữ thường xuống dòng được');

        // #36: bàn phím bật + dòng báo lỗi: hộp cuộn được, thấy trọn ô mã và dòng lỗi.
        await setKeyboard(t, device.keyboard);
        await t.pumpAndSettle();
        await _type(t, '000000');
        await _press(t, TextInputAction.done);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(_errorOf(t, 'Mã bảo mật'), 'Sai mã bảo mật');
        _expectInView(t, _dialogField,
            reason: 'Flutter chỉ đưa con trỏ lên, dòng "Sai mã bảo mật" bị hàng nút che');
      }, variant: ios);
    }

    testWidgets('#36 #114: Xong làm bàn phím cất, sai mã thì bàn phím bật lại: dòng báo lỗi vẫn '
        'thấy trọn, không khuất sau hàng nút (SE, chữ x2.0)', (t) async {
      useDevice(t, Device.se, textScale: 2.0);
      final team = await FakeTeam.create(t, admin: false);
      team.auth.delay = const Duration(milliseconds: 500);
      await t.pumpWidget(team.app(_gate((_) {})));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await _type(t, '000000');
      await _press(t, TextInputAction.done);
      // Như iPhone: ô mất con trỏ thì bàn phím cất trong lúc chờ mạng...
      expect(t.testTextInput.isVisible, isFalse);
      await setKeyboard(t, 0);
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      expect(_errorOf(t, 'Mã bảo mật'), 'Sai mã bảo mật');
      expect(_focused(t, _dialogField), isTrue);
      // ...ô nhận lại con trỏ thì bàn phím trồi lên, đẩy hộp lên lần nữa.
      await _slideKeyboardUp(t, Device.se.keyboard);
      expect(t.takeException(), isNull);
      _expectInView(t, _dialogField,
          reason: 'hộp co trễ sau bàn phím thì ô / dòng lỗi lại khuất sau hàng nút');
      _expectInView(t, find.text('Sai mã bảo mật'));
    }, variant: ios);

    testWidgets('#114: gõ sai mã → ô được xoá và bàn phím bật lại để gõ lại ngay', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false);
      bool? result;
      await t.pumpWidget(team.app(_gate((r) => result = r)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      expect(_focused(t, _dialogField), isTrue, reason: 'hộp mở là gõ được ngay');
      expect(_keyboardArgs['autocorrect'], isFalse);
      expect(_keyboardArgs['enableSuggestions'], isFalse);
      expect(_keyboardArgs['inputAction'], 'TextInputAction.done');

      await _type(t, '000000');
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(_errorOf(t, 'Mã bảo mật'), 'Sai mã bảo mật');
      expect(_text(t, _dialogField), isEmpty, reason: 'mã sai bị ẩn, không xoá thì gõ nối vào lại sai');
      expect(_focused(t, _dialogField), isTrue);
      expect(t.testTextInput.isVisible, isTrue);

      // Gõ lại đúng mã rồi Xong là mở khoá luôn.
      await _type(t, kAdminPin);
      await _press(t, TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(result, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(team.auth.unlockCalls, 2);
    }, variant: ios);

    testWidgets('#114 #112: đang chờ mạng thì Xong lần nữa không gửi thêm; Huỷ vẫn bấm được, '
        'kết quả về muộn không đóng nhầm màn bên dưới', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false);
      team.auth.delay = const Duration(seconds: 3);
      bool? result;
      await t.pumpWidget(team.app(_gate((r) => result = r)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      expect(_inDialog(find.byType(ButtonSpinner)), findsOneWidget, reason: 'đang chờ: nút quay');
      expect(_primary(t).onPressed, isNull, reason: 'đang chờ: nút Mở khoá khoá lại');

      // Chạm lại ô, bấm Xong lần nữa: không gửi thêm yêu cầu.
      await t.showKeyboard(_dialogField);
      await _press(t, TextInputAction.done);
      expect(team.auth.unlockCalls, 1);

      // Mạng ở sân chập chờn: Huỷ phải bấm được ngay.
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(result, isFalse);

      // Kết quả về sau khi đã huỷ: không pop thêm (màn dưới vẫn còn), không lỗi.
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Màn dưới'), findsOneWidget);
    }, variant: ios);

    testWidgets('Huỷ lúc đang chờ mở khoá, mã đúng về muộn: máy vẫn khoá, không báo gì, lần sửa '
        'sau vẫn hỏi mã', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false);
      team.auth.delay = const Duration(seconds: 3);
      bool? result;
      await t.pumpWidget(team.app(_gate((r) => result = r)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(result, isFalse);

      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(team.store.isAdmin, isFalse,
          reason: 'đã bấm Huỷ mà máy lặng lẽ thành quản trị (máy mượn của người khác)');
      expect(find.byIcon(Icons.lock_outline), findsOneWidget, reason: 'ổ khoá trên thanh tiêu đề vẫn đóng');
      expect(find.byType(SnackBar), findsNothing, reason: 'người dùng đã chọn Huỷ: không báo gì');

      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      expect(_inDialog(find.text('Mã bảo mật quản trị')), findsOneWidget);
    }, variant: ios);

    testWidgets('Huỷ rồi mở khoá lại ngay: lần đã Huỷ về muộn (lúc hộp mới còn mở) không khoá đè '
        'lên lần mở khoá mới', (t) async {
      useDevice(t, Device.se);
      final auth = _SlowAuth()
        ..unlockDelays.addAll(const [Duration(seconds: 3), Duration(seconds: 5)])
        ..lockDelay = const Duration(seconds: 3);
      final team = await _Team.create(t, auth: auth);
      final results = <bool>[];
      await t.pumpWidget(team.app(_gate(results.add)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();

      // Mở lại ngay, Mở khoá; lần trước về trong lúc lần này đang chờ.
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      await t.pump(const Duration(seconds: 3));
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(results, [false, true]);
      expect(team.store.isAdmin, isTrue,
          reason: 'lệnh khoá của lần đã Huỷ về sau, đè mất lần mở khoá vừa thành công');
      expect(auth.lockCalls, 0);
    }, variant: ios);

    testWidgets('Huỷ, mở lại hộp rồi lại Huỷ (lần trước về lúc hộp mới còn mở): máy vẫn khoá',
        (t) async {
      useDevice(t, Device.se);
      final auth = _SlowAuth()..unlockDelays.add(const Duration(seconds: 3));
      final team = await _Team.create(t, auth: auth);
      final results = <bool>[];
      await t.pumpWidget(team.app(_gate(results.add)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      // Hộp mới còn mở nên lần trước chưa bị khoá lại...
      expect(_inDialog(find.text('Mã bảo mật quản trị')), findsOneWidget);
      // ...người dùng lại Huỷ: máy phải về khoá.
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(results, [false, false]);
      expect(team.store.isAdmin, isFalse);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    }, variant: ios);

    testWidgets('Huỷ hộp mở khoá không khoá nhầm phiên quản trị có từ trước (không do lần mở khoá '
        'nào đã Huỷ, vd. dữ liệu nhóm vừa đọc xong)', (t) async {
      useDevice(t, Device.se);
      final auth = _SlowAuth();
      final team = await _Team.create(t, auth: auth);
      final results = <bool>[];
      await t.pumpWidget(team.app(_gate(results.add)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      auth.setAdmin(true);
      await t.pump();
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(results, [false]);
      expect(auth.lockCalls, 0);
      expect(team.store.isAdmin, isTrue);
    }, variant: ios);

    testWidgets('mở khoá lại đúng lúc máy đang khoá lại lần đã Huỷ: đợi khoá xong rồi mới đăng '
        'nhập, không bị khoá đè', (t) async {
      useDevice(t, Device.se);
      final auth = _SlowAuth()
        ..unlockDelays.addAll(const [Duration(seconds: 3), Duration(milliseconds: 500)])
        ..lockDelay = const Duration(seconds: 3);
      final team = await _Team.create(t, auth: auth);
      final results = <bool>[];
      await t.pumpWidget(team.app(_gate(results.add)));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      // Lần đã Huỷ về: máy bắt đầu khoá lại (cần mạng, 3 giây).
      await t.pump(const Duration(seconds: 3));
      expect(auth.lockCalls, 1);
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump();
      expect(_inDialog(find.byType(ButtonSpinner)), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(results, [false, true]);
      expect(team.store.isAdmin, isTrue);
    }, variant: ios);

    testWidgets('kết quả về đúng lúc hộp đang đóng (sau Huỷ): không đóng nhầm màn bên dưới, '
        'máy vẫn khoá', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false);
      team.auth.delay = const Duration(milliseconds: 1000);
      await t.pumpWidget(team.app(Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Màn gốc')),
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.push(
                  context, MaterialPageRoute<void>(builder: (_) => _gate((_) {}))),
              child: const Text('Mở'),
            ),
          ),
        ),
      )));
      await t.tap(find.text('Mở'));
      await t.pumpAndSettle();
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await t.pump(const Duration(milliseconds: 950));
      await t.tap(find.text('Huỷ'));
      await t.pump(); // bắt đầu hiệu ứng đóng hộp
      await t.pump(const Duration(milliseconds: 60)); // kết quả về giữa lúc hộp đang đóng
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'hộp còn đang chạy hiệu ứng đóng');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Màn dưới'), findsOneWidget, reason: 'pop thêm lần nữa là đóng nhầm màn này');
      expect(team.store.isAdmin, isFalse);
    }, variant: ios);

    testWidgets('#38: câu báo dài (thử sai quá nhiều lần) hiện đủ, không bị cắt "…"', (t) async {
      useDevice(t, Device.se);
      final team = await _Team.create(t, auth: _ThrottledAuth());
      await t.pumpWidget(team.app(_gate((_) {})));
      await t.tap(find.text('Sửa'));
      await t.pumpAndSettle();
      await _type(t, '123456');
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      const msg = 'Thử sai quá nhiều lần, đợi một lúc rồi thử lại';
      expect(find.text(msg), findsOneWidget);
      final p = t.renderObject<RenderParagraph>(find.text(msg));
      expect(p.didExceedMaxLines, isFalse, reason: 'theme cho lỗi xuống tối đa 3 dòng');
      expect(_text(t, _dialogField), '123456', reason: 'không phải gõ sai mã: giữ nguyên để thử lại');
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  group('hộp Đặt mã bảo mật quản trị', () {
    for (final scale in [1.0, 1.24]) {
      testWidgets('#36 #103 #115: SE + bàn phím (chữ x$scale): không tràn, phím Tiếp sang ô '
          'Nhập lại và ô đó nằm trên hàng nút, Xong là lưu', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t, admin: false, hasAdminPin: false);
        await _openSettings(t, team);
        await t.tap(find.text('Mã bảo mật quản trị'));
        await t.pumpAndSettle();
        expect(find.text('Đặt mã bảo mật quản trị'), findsOneWidget);
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'hộp cũ không cuộn được nên tràn khi bàn phím bật');

        await _type(t, '123456');
        expect(_keyboardArgs['inputAction'], 'TextInputAction.next');
        await _press(t, TextInputAction.next);
        await t.pumpAndSettle();
        expect(_focused(t, _field('Nhập lại')), isTrue, reason: 'phím Tiếp sang ô sau');
        final buttons = t.getRect(find.text('Huỷ')).top;
        expect(t.getRect(_field('Nhập lại')).bottom, lessThanOrEqualTo(buttons),
            reason: 'ô đang gõ không bị vẽ chui dưới hàng nút');

        // Gõ lệch: xoá cả hai ô, báo ngay dưới ô đầu (đang có con trỏ) và thấy được.
        await _type(t, '654321');
        await _press(t, TextInputAction.done);
        await t.pumpAndSettle();
        expect(_errorOf(t, 'Mã bảo mật'), 'Hai lần nhập không khớp, gõ lại cả hai ô');
        expect(_text(t, _field('Mã bảo mật')), isEmpty);
        expect(_text(t, _field('Nhập lại')), isEmpty);
        expect(_focused(t, _field('Mã bảo mật')), isTrue);
        expect(t.getRect(find.text('Hai lần nhập không khớp, gõ lại cả hai ô')).bottom,
            lessThanOrEqualTo(t.getRect(find.text('Huỷ')).top));
        expect(t.takeException(), isNull);

        // Gõ lại đúng: Tiếp, rồi Xong ở ô cuối là lưu luôn.
        await _type(t, '123456');
        await _press(t, TextInputAction.next);
        await _type(t, '123456');
        await _press(t, TextInputAction.done);
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Đã đặt mã bảo mật. Bạn đang ở chế độ quản trị.'), findsOneWidget);
        expect(team.store.isAdmin, isTrue);
        expect((await _doc(t, team.teamDoc))['adminUid'], kAdminUid);
      }, variant: ios);
    }

    testWidgets('#112: đang chờ mạng vẫn Huỷ được; máy chủ vẫn tạo mã thì nhóm vẫn ghi nhận và '
        'có báo, không kẹt ở "chưa đặt mã"; máy vẫn khoá như lúc bấm Huỷ', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false, hasAdminPin: false);
      team.auth.delay = const Duration(seconds: 3);
      await _openSettings(t, team);
      await t.tap(find.text('Mã bảo mật quản trị'));
      await t.pumpAndSettle();
      await _type(t, '123456');
      await _press(t, TextInputAction.next);
      await _type(t, '123456');
      await t.tap(find.text('Lưu mã'));
      await t.pump();
      expect(_inDialog(find.byType(ButtonSpinner)), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      await t.pump(const Duration(seconds: 3));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect((await _doc(t, team.teamDoc))['adminUid'], kAdminUid,
          reason: 'tài khoản đã tạo mà nhóm không ghi uid thì đặt lại sẽ báo "đã có mã"');
      expect(find.text('Mã bảo mật vừa nhập đã được đặt. Máy này vẫn khoá.'), findsOneWidget);
      expect(team.store.isAdmin, isFalse, reason: 'đã bấm Huỷ: không lặng lẽ để máy ở chế độ quản trị');
      expect(find.text('Đang khoá. Nhập mã để sửa quỹ, buổi chơi, chi phí, cài đặt.'), findsOneWidget);
      expect(find.text('Cài đặt'), findsOneWidget);
    }, variant: ios);

    testWidgets('Huỷ lúc đang đặt mã mà uid chưa lên tới máy chủ (mất mạng): giữ chế độ quản trị '
        'để lệnh ghi còn gửi được, và báo đúng như vậy', (t) async {
      useDevice(t, Device.se);
      final auth = FakeAuth(admin: false)..delay = const Duration(seconds: 3);
      final team = await _Team.create(t, auth: auth, settings: {'adminUid': ''});
      team.repo.claimGate = Completer<void>();
      await t.pumpWidget(team.app(SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      await t.tap(find.text('Mã bảo mật quản trị'));
      await t.pumpAndSettle();
      await _type(t, '123456');
      await _press(t, TextInputAction.next);
      await _type(t, '123456');
      await t.tap(find.text('Lưu mã'));
      await t.pump();
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      // Tài khoản tạo xong, lệnh ghi uid không được máy chủ xác nhận trong 8 giây.
      await t.pump(const Duration(seconds: 3));
      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(team.store.isAdmin, isTrue,
          reason: 'khoá lúc này thì lệnh ghi uid (chỉ gửi dưới tài khoản quản trị) kẹt lại');
      expect(find.text('Đã đặt mã bảo mật. Bạn đang ở chế độ quản trị.'), findsOneWidget);
    }, variant: ios);

    testWidgets('mã quá ngắn: báo dưới ô đầu, con trỏ về ô đầu', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t, admin: false, hasAdminPin: false);
      await _openSettings(t, team);
      await t.tap(find.text('Mã bảo mật quản trị'));
      await t.pumpAndSettle();
      await _type(t, '123');
      await _press(t, TextInputAction.next);
      await _type(t, '123');
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(_errorOf(t, 'Mã bảo mật'), 'Cần ít nhất 6 ký tự');
      expect(_focused(t, _field('Mã bảo mật')), isTrue);
      expect(find.byType(AlertDialog), findsOneWidget);
    }, variant: ios);
  });

  group('hộp Đổi mã bảo mật', () {
    for (final (scale, withError) in [(1.0, true), (1.35, false)]) {
      testWidgets('#36 #103: SE + bàn phím (chữ x$scale${withError ? ', có lỗi' : ''}): không tràn',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        await _openChangePin(t, team);
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        if (withError) {
          await _type(t, '000000');
          await _press(t, TextInputAction.next);
          await _type(t, '1234567');
          await _press(t, TextInputAction.next);
          await _type(t, '1234567');
          await _press(t, TextInputAction.done);
          await t.pumpAndSettle();
          expect(_errorOf(t, 'Mã hiện tại'), 'Sai mã bảo mật');
          _expectInView(t, _field('Mã hiện tại'),
              reason: 'con trỏ về ô đầu: cuộn lên thấy trọn ô và dòng lỗi');
        }
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('#104 #112: chạm vùng tối chỉ cất bàn phím, hộp không đóng, mã đã gõ còn nguyên',
        (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _openChangePin(t, team);
      await _type(t, kAdminPin);
      expect(t.testTextInput.isVisible, isTrue);
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      expect(find.text('Đổi mã bảo mật'), findsWidgets);
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'trước đây chạm vùng tối là mất cả 3 mã');
      expect(_text(t, _field('Mã hiện tại')), kAdminPin);
      expect(t.testTextInput.isVisible, isFalse);
    }, variant: ios);

    testWidgets('#104 #115: phím Tiếp chuyển lần lượt 3 ô, Xong ở ô cuối là đổi mã', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _openChangePin(t, team);
      expect(_focused(t, _field('Mã hiện tại')), isTrue);
      expect(_keyboardArgs['inputAction'], 'TextInputAction.next');
      await _type(t, kAdminPin);
      await _press(t, TextInputAction.next);
      expect(_focused(t, _field('Mã mới (≥ 6 ký tự)')), isTrue);
      expect(_keyboardArgs['inputAction'], 'TextInputAction.next');
      await _type(t, '654321');
      await _press(t, TextInputAction.next);
      expect(_focused(t, _field('Nhập lại mã mới')), isTrue);
      expect(_keyboardArgs['inputAction'], 'TextInputAction.done');
      await _type(t, '654321');
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(team.auth.changePinCalls, 1);
      expect(team.auth.pin, '654321');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Đã đổi mã bảo mật'), findsOneWidget);
    }, variant: ios);

    testWidgets('#105 #115: lỗi hiện dưới đúng ô (sai mã hiện tại, mã mới ngắn, gõ lệch)', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _openChangePin(t, team);

      Future<void> fill(String cur, String p1, String p2) async {
        await t.enterText(_field('Mã hiện tại'), cur);
        await t.enterText(_field('Mã mới (≥ 6 ký tự)'), p1);
        await t.enterText(_field('Nhập lại mã mới'), p2);
        await _press(t, TextInputAction.done);
        await t.pumpAndSettle();
      }

      // Sai mã hiện tại: lỗi ở ô "Mã hiện tại", ô đó được xoá và có con trỏ.
      await fill('000000', '654321', '654321');
      expect(_errorOf(t, 'Mã hiện tại'), 'Sai mã bảo mật');
      expect(_errorOf(t, 'Mã mới (≥ 6 ký tự)'), isNull);
      expect(_text(t, _field('Mã hiện tại')), isEmpty);
      expect(_focused(t, _field('Mã hiện tại')), isTrue);

      // Mã mới quá ngắn: báo ngay trên máy, không gọi mạng.
      final calls = team.auth.changePinCalls;
      await fill(kAdminPin, '123', '123');
      expect(_errorOf(t, 'Mã hiện tại'), isNull);
      expect(_errorOf(t, 'Mã mới (≥ 6 ký tự)'), 'Cần ít nhất 6 ký tự');
      expect(_focused(t, _field('Mã mới (≥ 6 ký tự)')), isTrue);
      expect(team.auth.changePinCalls, calls);

      // Hai lần gõ lệch: xoá hai ô mã mới, con trỏ về ô mã mới.
      await fill(kAdminPin, '654321', '654320');
      expect(_errorOf(t, 'Mã mới (≥ 6 ký tự)'), 'Hai lần nhập không khớp, gõ lại mã mới');
      expect(_text(t, _field('Mã mới (≥ 6 ký tự)')), isEmpty);
      expect(_text(t, _field('Nhập lại mã mới')), isEmpty);
      expect(_text(t, _field('Mã hiện tại')), kAdminPin);
      expect(_focused(t, _field('Mã mới (≥ 6 ký tự)')), isTrue);
      expect(team.auth.changePinCalls, calls);
    }, variant: ios);

    testWidgets('#105 #116 #112: đang đổi thì nút quay, bấm thêm không gửi trùng; Huỷ vẫn bấm '
        'được và nếu máy chủ vẫn đổi thì vẫn báo', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      team.auth.delay = const Duration(seconds: 3);
      await _openChangePin(t, team);
      await t.enterText(_field('Mã hiện tại'), kAdminPin);
      await t.enterText(_field('Mã mới (≥ 6 ký tự)'), '654321');
      await t.enterText(_field('Nhập lại mã mới'), '654321');
      await t.tap(find.text('Đổi'));
      await t.pump();
      expect(_inDialog(find.byType(ButtonSpinner)), findsOneWidget);
      expect(_primary(t).onPressed, isNull);
      await t.showKeyboard(_field('Nhập lại mã mới'));
      await _press(t, TextInputAction.done);
      expect(team.auth.changePinCalls, 1, reason: 'không gửi hai yêu cầu song song');

      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await t.pump(const Duration(seconds: 3));
      await t.pump();
      expect(t.takeException(), isNull);
      expect(team.auth.pin, '654321');
      expect(find.text('Đã đổi mã bảo mật'), findsOneWidget,
          reason: 'mã đã đổi trên máy chủ: phải báo, không thì người dùng cứ nhập mã cũ');
      expect(find.text('Cài đặt'), findsOneWidget, reason: 'không pop nhầm màn Cài đặt');
    }, variant: ios);

    testWidgets('đổi xong đúng lúc hộp đang đóng (sau Huỷ): không đóng nhầm màn Cài đặt, '
        'vẫn báo đã đổi', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      team.auth.delay = const Duration(milliseconds: 1000);
      await t.pumpWidget(team.app(Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Màn gốc')),
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {}),
                ),
              ),
              child: const Text('Mở'),
            ),
          ),
        ),
      )));
      await team.settle(t);
      await t.tap(find.text('Mở'));
      await t.pumpAndSettle();
      await t.tap(find.text('Mã bảo mật quản trị'));
      await t.pumpAndSettle();
      await t.tap(find.text('Đổi mã bảo mật'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await _press(t, TextInputAction.next);
      await _type(t, '654321');
      await _press(t, TextInputAction.next);
      await _type(t, '654321');
      await _press(t, TextInputAction.done);
      await t.pump(const Duration(milliseconds: 950));
      await t.tap(find.text('Huỷ'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'hộp còn đang chạy hiệu ứng đóng');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Cài đặt'), findsOneWidget, reason: 'pop thêm lần nữa là đóng nhầm Cài đặt');
      expect(find.text('Đã đổi mã bảo mật'), findsOneWidget);
      expect(team.auth.pin, '654321');
    }, variant: ios);
  });

  // ================================================================ Cài đặt
  group('Cài đặt: hộp sửa một ô', () {
    testWidgets('#102: Tên nhóm: phím Xong là Lưu; để trống thì báo ngay trong hộp', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _openSettings(t, team);
      await t.tap(find.text('Tên nhóm'));
      await t.pumpAndSettle();
      expect(_focused(t, _dialogField), isTrue);
      expect(_keyboardArgs['inputAction'], 'TextInputAction.done');
      expect(_keyboardArgs['textCapitalization'], 'TextCapitalization.sentences');

      await _type(t, '   ');
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'trước đây hộp đóng, tên cũ giữ nguyên, không báo gì');
      expect(find.text('Nhập tên nhóm'), findsOneWidget);
      expect(_focused(t, _dialogField), isTrue, reason: 'Xong với ô trống: giữ con trỏ để gõ luôn');
      expect(t.testTextInput.isVisible, isTrue);
      // iOS đọc lỗi cho VoiceOver sau 1 giây.
      await t.pump(const Duration(seconds: 1));

      await t.enterText(_dialogField, 'Nhóm Cầu Giấy');
      await _press(t, TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _doc(t, team.teamDoc))['name'], 'Nhóm Cầu Giấy');
      expect(find.text('Nhóm Cầu Giấy'), findsOneWidget);
    }, variant: ios);

    testWidgets('quyết định 1: Tên nhóm: chạm vùng tối chỉ cất bàn phím, không đóng hộp', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _openSettings(t, team);
      await t.tap(find.text('Tên nhóm'));
      await t.pumpAndSettle();
      await t.enterText(_dialogField, 'Tên mới');
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(_text(t, _dialogField), 'Tên mới');
      expect(t.testTextInput.isVisible, isFalse);
    }, variant: ios);

    testWidgets('#32 #117: Ngưỡng cảnh báo: bàn phím số có phím Xong và gõ được "80k"; '
        'Xong kiểm tra rồi lưu', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _openSettings(t, team);
      await t.tap(find.text('Ngưỡng cảnh báo hết quỹ'));
      await t.pumpAndSettle();
      final type = _keyboardArgs['inputType'] as Map;
      expect(type['signed'], isTrue, reason: 'iPhone: bàn phím số và dấu, có phím Xong và ABC');
      expect(_keyboardArgs['inputAction'], 'TextInputAction.done');

      await t.enterText(_dialogField, '0');
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Nhập số tiền hợp lệ'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.pump(const Duration(seconds: 1));

      await t.enterText(_dialogField, '80k');
      await _press(t, TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _doc(t, team.teamDoc))['lowBalanceThreshold'], 80000);
    }, variant: ios);

    testWidgets('quyết định 5: đang lưu thì nút quay và khoá; lưu bị từ chối thì báo tiếng Việt, '
        'hộp vẫn mở', (t) async {
      useDevice(t, Device.se);
      final team = await _Team.create(t);
      await t.pumpWidget(team.app(SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      await t.tap(find.text('Tên nhóm'));
      await t.pumpAndSettle();
      team.repo.gate = Completer<void>();
      await t.enterText(_dialogField, 'Tên mới');
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(_inDialog(find.byType(ButtonSpinner)), findsOneWidget);
      expect(_primary(t).onPressed, isNull);
      await t.showKeyboard(_dialogField);
      await _press(t, TextInputAction.done);
      expect(team.repo.writes, 1, reason: 'không lưu hai lần');

      team.repo.error = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      team.repo.gate!.complete();
      await t.pump();
      await t.pump();
      expect(_inDialog(find.text('Cần mã bảo mật quản trị để sửa')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'giữ hộp để không mất chữ đã gõ');
      expect(_text(t, _dialogField), 'Tên mới');
      expect(_inDialog(find.byType(ButtonSpinner)), findsNothing);
      expect(_primary(t).onPressed, isNotNull);
    }, variant: ios);

    testWidgets('quyết định 5: mất mạng: sau 8 giây đóng hộp, báo đã lưu trên máy', (t) async {
      useDevice(t, Device.se);
      final team = await _Team.create(t);
      await t.pumpWidget(team.app(SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
      await team.settle(t);
      await t.tap(find.text('Ngưỡng cảnh báo hết quỹ'));
      await t.pumpAndSettle();
      team.repo.gate = Completer<void>();
      await t.enterText(_dialogField, '100k');
      await _press(t, TextInputAction.done);
      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
    }, variant: ios);

    for (final (device, scale) in [(Device.se, 1.0), (Device.se, 2.0), (Device.iphone15, 2.0)]) {
      testWidgets('Ngưỡng cảnh báo + bàn phím (${device.name}, chữ x$scale): gợi ý "50k, 1tr" đọc '
          'được khi gõ; Xong với số sai giữ bàn phím và dòng lỗi nằm trên hàng nút', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _openSettings(t, team);
        await t.scrollUntilVisible(find.text('Ngưỡng cảnh báo hết quỹ'), 100,
            scrollable: verticalList());
        await t.pumpAndSettle();
        await t.tap(find.text('Ngưỡng cảnh báo hết quỹ'));
        await t.pumpAndSettle();
        await _slideKeyboardUp(t, device.keyboard);
        expect(t.takeException(), isNull);
        _expectInView(t, find.text(AmountField.hint),
            reason: 'trước đây dòng gợi ý nằm khuất sau hàng nút ngay lúc gõ');

        await _type(t, '0');
        await _press(t, TextInputAction.done);
        await t.pumpAndSettle();
        expect(find.text('Nhập số tiền hợp lệ'), findsOneWidget);
        expect(_focused(t, _dialogField), isTrue,
            reason: 'trước đây Xong cất bàn phím, phải chạm lại vào ô mới sửa được');
        expect(t.testTextInput.isVisible, isTrue);
        _expectInView(t, _dialogField);
        _expectInView(t, find.text('Nhập số tiền hợp lệ'));

        // Chạm ra ngoài cất bàn phím rồi chạm lại vào ô: bàn phím trồi lên, dòng lỗi vẫn thấy trọn.
        await t.tapAt(const Offset(10, 10));
        await setKeyboard(t, 0);
        await t.pumpAndSettle();
        expect(t.testTextInput.isVisible, isFalse);
        await t.tap(_dialogField);
        await t.pump();
        await _slideKeyboardUp(t, device.keyboard);
        expect(t.takeException(), isNull);
        _expectInView(t, find.text('Nhập số tiền hợp lệ'),
            reason: 'hộp co trễ sau bàn phím thì dòng lỗi khuất sau hàng nút');
      }, variant: ios);
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('lưu lỗi (mất mạng): báo ngay trong hộp, không phải thanh thông báo nằm dưới lớp '
          'tối (SE, chữ x$scale); Lưu lại được thì lỗi cũ mất', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await _Team.create(t);
        team.repo.error = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        await t.pumpWidget(team.app(SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {})));
        await team.settle(t);
        await t.tap(find.text('Tên nhóm'));
        await t.pumpAndSettle();
        await _type(t, 'Tên mới');
        await _press(t, TextInputAction.done);
        await t.pumpAndSettle();
        const msg = 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';
        expect(_inDialog(find.text(msg)), findsOneWidget,
            reason: 'thanh thông báo của màn hình bị lớp tối của hộp phủ lên, mờ, dễ bỏ qua');
        expect(find.byType(SnackBar), findsNothing);
        _expectInView(t, find.text(msg));
        expect(_text(t, _dialogField), 'Tên mới');

        team.repo.error = null;
        await t.tap(find.text('Lưu'));
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(msg), findsNothing);
        expect((await _doc(t, team.repo.teamDoc))['name'], 'Tên mới');
      }, variant: ios);
    }

    // Hộp lưu ngay trong hộp: mạng yếu ở sân là vòng quay tới 8 giây. Hai cách
    // bấm lưu: phím Xong (ô thôi giữ con trỏ trước khi lưu) và VoiceOver nhấn
    // đúp nút Lưu (không có lần chạm nào ra ngoài ô, ô còn đang giữ con trỏ).
    for (final (item, typed, key, saved, voiceOver) in [
      ('Tên nhóm', 'Nhóm Cầu Giấy', 'name', 'Nhóm Cầu Giấy', false),
      ('Ngưỡng cảnh báo hết quỹ', '80k', 'lowBalanceThreshold', 80000, true),
    ]) {
      testWidgets(
          '$item lúc mạng chậm (iPhone SE, lưu bằng ${voiceOver ? 'VoiceOver' : 'phím Xong'}): '
          'đang lưu thì ô thôi nhận con trỏ, bàn phím cất; chạm lại ô không mở bàn phím, không '
          'sửa được; lưu đúng chữ đang hiện', (t) async {
        useDevice(t, Device.se);
        final semantics = t.ensureSemantics();
        final team = await _Team.create(t);
        final screen = SettingsScreen(teamId: FakeTeam.teamId, onLeaveTeam: () async {});
        await t.pumpWidget(team.app(screen));
        await team.settle(t);
        await t.tap(find.text(item));
        await t.pumpAndSettle();
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        await t.enterText(_dialogField, typed);
        await t.pump();
        expect(_focused(t, _dialogField), isTrue, reason: 'tiền đề: đang gõ');

        team.repo.gate = Completer<void>();
        if (voiceOver) {
          t.semantics.tap(find.semantics.byLabel('Lưu'));
        } else {
          await _press(t, TextInputAction.done);
        }
        await t.pump();
        expect(_inDialog(find.byType(ButtonSpinner)), findsOneWidget, reason: 'tiền đề: đang lưu');
        expect(_focused(t, _dialogField), isFalse,
            reason: 'ô vẫn nhận chữ trong lúc lưu: gõ thêm là mất mà không báo');
        expect(t.testTextInput.isVisible, isFalse, reason: 'bàn phím phải cất');
        await setKeyboard(t, 0);
        await t.pump(const Duration(milliseconds: 300));

        // Thấy gõ nhầm, chạm lại ô để sửa trong lúc vòng quay còn chạy.
        await t.tap(_dialogField, warnIfMissed: false);
        await t.pump();
        expect(_focused(t, _dialogField), isFalse, reason: 'ô nhận con trỏ trong lúc lưu');
        expect(t.testTextInput.isVisible, isFalse, reason: 'bàn phím bật lại trong lúc lưu');
        expect(_text(t, _dialogField), typed);
        expect(team.repo.writes, 1);

        team.repo.gate!.complete();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect((await _doc(t, team.repo.teamDoc))[key], saved);
        semantics.dispose();
      }, variant: ios);
    }
  });

  // ================================================================ Zalo Bot
  group('Zalo Bot', () {
    Future<void> openBot(WidgetTester t, FakeTeam team) async {
      await t.pumpWidget(team.app(const ZaloBotScreen()));
      await team.settle(t);
    }

    testWidgets('#33: người thường bấm "Gỡ bot": hỏi mã TRƯỚC hộp xác nhận; Huỷ thì không gỡ',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, settings: _bot);
      await openBot(t, team);
      await t.tap(find.text('Gỡ bot'));
      await t.pumpAndSettle();
      expect(_inDialog(find.text('Mã bảo mật quản trị')), findsOneWidget);
      expect(find.text('Gỡ bot khỏi app?'), findsNothing, reason: 'không hỏi "Gỡ?" rồi mới bị từ chối');
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((await _doc(t, team.teamDoc))['zaloBotToken'], 'tok-123');

      // Mở khoá được thì mới hỏi xác nhận, rồi gỡ.
      await t.tap(find.text('Gỡ bot'));
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Gỡ bot khỏi app?'), findsOneWidget);
      await t.tap(find.text('Gỡ'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect((await _doc(t, team.teamDoc))['zaloBotToken'], '');
      expect(find.text('Đã gỡ bot'), findsOneWidget);
    }, variant: ios);

    testWidgets('#33 #102: "Nhập tay chat_id": hỏi mã trước khi mở hộp; ô không tự sửa chữ; '
        'Xong là lưu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, settings: _bot);
      await openBot(t, team);
      await t.tap(find.byTooltip('Nhập tay chat_id'));
      await t.pumpAndSettle();
      expect(find.text('Nhập chat_id nhóm'), findsNothing, reason: 'không cho gõ rồi mới từ chối');
      await _type(t, kAdminPin);
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Nhập chat_id nhóm'), findsOneWidget);
      expect(_keyboardArgs['autocorrect'], isFalse);
      expect(_keyboardArgs['enableSuggestions'], isFalse);
      expect(_keyboardArgs['textCapitalization'], 'TextCapitalization.none');
      expect(_keyboardArgs['inputAction'], 'TextInputAction.done');
      await _type(t, 'g-123');
      await _press(t, TextInputAction.done);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      final d = await _doc(t, team.teamDoc);
      expect(d['zaloGroupId'], 'g-123');
      expect(d['zaloGroupName'], 'Nhóm g-123');
    }, variant: ios);

    testWidgets('#33: chạm nhóm phát hiện được / "Gỡ liên kết": người thường được hỏi mã trước, '
        'Huỷ thì không đổi gì', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          admin: false, settings: {..._bot, ..._group}, extra: _linkAn);
      await openBot(t, team);
      final card = find.text('Nhóm · tin gần nhất từ Bình');
      await t.scrollUntilVisible(card, 200, scrollable: verticalList());
      await t.tap(card);
      await t.pumpAndSettle();
      expect(_inDialog(find.text('Mã bảo mật quản trị')), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect((await _doc(t, team.teamDoc))['zaloGroupId'], isNull);
      expect(find.byIcon(Icons.check_circle), findsNothing, reason: 'dấu tích không hiện rồi tắt');

      final unlink = find.byTooltip('Gỡ liên kết');
      await t.scrollUntilVisible(unlink, 200, scrollable: verticalList());
      await t.tap(unlink);
      await t.pumpAndSettle();
      expect(_inDialog(find.text('Mã bảo mật quản trị')), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      final p0 = team.teamDoc.collection('players').doc('p0');
      expect((await _doc(t, p0))['zaloId'], 'z0');

      // Mở khoá → hỏi xác nhận → gỡ.
      await t.tap(unlink);
      await t.pumpAndSettle();
      await _type(t, kAdminPin);
      await _press(t, TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('Gỡ liên kết Zalo của An?'), findsOneWidget);
      await t.tap(find.text('Gỡ'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect((await _doc(t, p0))['zaloId'], '');
      expect(find.text('Đã gỡ liên kết Zalo của An'), findsOneWidget);
    }, variant: ios);

    testWidgets('#33: "Tìm nhóm" (app tự hỏi Zalo): người thường được hỏi mã trước', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, settings: _bot);
      await openBot(t, team);
      await t.tap(find.text('Tìm nhóm'));
      await t.pumpAndSettle();
      expect(_inDialog(find.text('Mã bảo mật quản trị')), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.textContaining('Đang lắng nghe'), findsNothing);
      expect(find.text('Tìm nhóm'), findsOneWidget);
    }, variant: ios);

    testWidgets('#33: "Tìm nhóm" ở chế độ webhook không ghi gì nên không cần mã', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false, settings: {
        ..._bot,
        'zaloWebhookEnabled': true,
        'zaloWebhookUrl': 'https://pb-webhook.vercel.app/demo',
      });
      await openBot(t, team);
      await t.tap(find.text('Tìm nhóm'));
      await t.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('Đang lắng nghe 25 giây'), findsOneWidget);
      await t.pump(const Duration(seconds: 25));
      await t.pump();
      expect(find.textContaining('Chưa thấy tin nào qua webhook'), findsOneWidget);
    }, variant: ios);

    testWidgets('#33: máy chủ từ chối lệnh ghi: báo bằng tiếng Việt, không im lặng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await _Team.create(t, settings: {..._bot, ..._group});
      team.repo.error = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await t.pumpWidget(team.app(const ZaloBotScreen()));
      await team.settle(t);
      final card = find.text('Nhóm · tin gần nhất từ Bình');
      await t.scrollUntilVisible(card, 200, scrollable: verticalList());
      await t.tap(card);
      await team.settle(t);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Cần mã bảo mật quản trị để sửa'), findsOneWidget);
      expect(find.textContaining('cloud_firestore'), findsNothing);
    }, variant: ios);

    testWidgets('#107: Token / URL / Secret: bàn phím đúng loại, Xong không chèn xuống dòng, '
        'Tiếp ở ô URL sang ô Secret', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, settings: _bot);
      await openBot(t, team);

      await t.tap(_field('Bot Token'));
      await t.pump();
      var args = _keyboardArgs;
      expect((args['inputType'] as Map)['name'], 'TextInputType.visiblePassword',
          reason: 'ô 2 dòng mặc định là bàn phím xuống dòng');
      expect(args['inputAction'], 'TextInputAction.done');
      expect(args['autocorrect'], isFalse);
      expect(args['enableSuggestions'], isFalse);
      await _type(t, 'tok-moi');
      await _press(t, TextInputAction.done);
      expect(_text(t, _field('Bot Token')), 'tok-moi');
      expect(t.testTextInput.isVisible, isFalse);

      final url = _field('URL webhook (Vercel)');
      await t.scrollUntilVisible(url, 200, scrollable: verticalList());
      await t.tap(url);
      await t.pump();
      args = _keyboardArgs;
      expect((args['inputType'] as Map)['name'], 'TextInputType.url');
      expect(args['inputAction'], 'TextInputAction.next');
      expect(args['autocorrect'], isFalse);
      await _press(t, TextInputAction.next);
      final secret = _field('Secret (ZALO_SECRET trên Vercel)');
      expect(_focused(t, secret), isTrue, reason: 'phím Tiếp sang ô Secret');
      args = _keyboardArgs;
      expect(args['inputAction'], 'TextInputAction.done');
      expect(args['autocorrect'], isFalse);
      expect(args['enableSuggestions'], isFalse);
    }, variant: ios);

    testWidgets(
        'VoiceOver: nút xoá trong ô Bot Token đọc "Xoá token" (không chỉ "nút"); bấm thì xoá '
        'chữ trong ô', (t) async {
      useDevice(t, Device.iphone15);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t, settings: _bot);
      await openBot(t, team);
      final clear = find.descendant(of: _field('Bot Token'), matching: find.byIcon(Icons.clear));
      expect(clear, findsOneWidget);
      expect(t.getSemantics(clear),
          isSemantics(isButton: true, hasTapAction: true, tooltip: 'Xoá token'));
      await t.enterText(_field('Bot Token'), 'tok-moi');
      await t.tap(clear);
      await t.pump();
      expect(_text(t, _field('Bot Token')), isEmpty);
      semantics.dispose();
    }, variant: ios);

    testWidgets('#108: hàng nút "Kiểm tra & lưu" / "Gỡ bot" không tràn ở chữ trợ năng rất lớn',
        (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t, settings: _bot);
      await openBot(t, team);
      await t.scrollUntilVisible(find.text('Kiểm tra & lưu'), 200, scrollable: verticalList());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(t.getRect(find.text('Gỡ bot')).right, lessThanOrEqualTo(Device.se.size.width));
    }, variant: ios);

    for (final leave in [false, true]) {
      testWidgets('"Tìm nhóm" (app tự hỏi Zalo): vote trong tin lấy về được ghi'
          '${leave ? ', cả khi đã rời màn hình trong lúc chờ' : ''}', (t) async {
        final zalo = _Zalo()..updates = [_msg('z2', 'Cường', 'B1 1')];
        await http.runWithClient(() async {
          useDevice(t, Device.iphone15);
          final team = await FakeTeam.create(t, settings: _bot);
          expect((await team.session(t, 's1')).votes['p2'], isFalse);
          await t.pumpWidget(team.app(Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.push(
                      context, MaterialPageRoute<void>(builder: (_) => const ZaloBotScreen())),
                  child: const Text('Mở'),
                ),
              ),
            ),
          )));
          await t.tap(find.text('Mở'));
          await t.pumpAndSettle();
          await team.settle(t);
          await t.tap(find.text('Tìm nhóm'));
          await t.pump();
          expect(find.text('Đang lắng nghe...'), findsOneWidget);
          if (leave) {
            // Zalo đã trao tin thì lần hỏi sau không còn: rời màn hình không được làm mất vote.
            t.state<NavigatorState>(find.byType(Navigator)).pop();
            await t.pumpAndSettle();
            expect(find.byType(ZaloBotScreen), findsNothing);
          }
          await t.pump(const Duration(seconds: 3));
          for (var i = 0; i < 5; i++) {
            await team.settle(t);
          }
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          expect((await team.session(t, 's1')).votes['p2'], isTrue,
              reason: 'vote "B1 1" của Cường đã lấy từ Zalo mà không được ghi');
          expect(zalo.calls, ['getUpdates', 'sendMessage'], reason: 'bot báo lại cho người vote');
          if (!leave) {
            expect(find.text('Nhận được 1 tin. Chọn nhóm bên dưới.'), findsOneWidget);
            expect(find.text('Tìm nhóm'), findsOneWidget);
          }
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets('"Tìm nhóm": áp vote bị từ chối → giữ dòng "Nhận được N tin", thêm dòng báo lỗi; '
        'thẻ nhóm hiện cùng lúc với dòng báo, không nhảy sau đó', (t) async {
      final zalo = _Zalo()..updates = [_msg('z2', 'Cường', 'B1 1')];
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await _Team.create(t, settings: _bot);
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        // Máy chủ trả lời từ chối sau một lúc (như mạng thật).
        team.repo.gate = Completer<void>();
        team.repo.error = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        await t.pump(const Duration(seconds: 3));
        final card = find.text('Nhóm · tin gần nhất từ Cường');
        Rect? firstSeen = card.evaluate().isEmpty ? null : t.getRect(card);
        team.repo.gate!.complete();
        await t.pump();
        firstSeen ??= t.getRect(card);
        await team.settle(t);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(
            find.text('Nhận được 1 tin. Chọn nhóm bên dưới.\n'
                '❌ Chưa áp được vote trong các tin này: Cần mã bảo mật quản trị để sửa'),
            findsOneWidget);
        expect(card, findsOneWidget, reason: 'vẫn chọn được nhóm');
        expect(t.getRect(card), firstSeen,
            reason: 'dòng lỗi thêm vào sau, nằm trên danh sách: thẻ nhảy dưới ngón tay');
        expect(find.text('Tìm nhóm'), findsOneWidget);
      }, zalo.client);
    }, variant: ios);

    testWidgets('"Tìm nhóm" lúc mất mạng: lưu vote quá 8 giây thì nút thôi quay, báo đang chờ '
        'mạng; lỗi về sau thay đúng chỗ dòng đó bằng câu ngắn, lỗi cụ thể ở thanh thông báo',
        (t) async {
      final zalo = _Zalo()..updates = [_msg('z2', 'Cường', 'B1 1')];
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await _Team.create(t, settings: _bot);
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        team.repo.gate = Completer<void>();
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        await t.pump(const Duration(seconds: 3));
        expect(find.text('Đang lắng nghe...'), findsOneWidget, reason: 'đang lưu vote');
        await t.pump(const Duration(seconds: 8));
        await t.pumpAndSettle();
        expect(find.text('Tìm nhóm'), findsOneWidget, reason: 'trước đây nút quay mãi khi mất mạng');
        expect(_button(t, 'Tìm nhóm').onPressed, isNotNull);
        expect(
            find.text('Nhận được 1 tin. Chọn nhóm bên dưới.\n'
                '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. App sẽ lưu tiếp khi có mạng '
                '(đừng tắt app).'),
            findsOneWidget);
        final card = find.text('Nhóm · tin gần nhất từ Cường');
        final before = t.getRect(card);

        // Lệnh ghi về sau mới lỗi: báo, thay dòng "đang chờ mạng" bằng câu ngắn
        // (câu kèm lỗi cao hơn câu chờ ở nhiều cỡ chữ, thẻ nhóm bị đẩy xuống);
        // lỗi cụ thể ở thanh thông báo.
        team.repo.error = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        team.repo.gate!.complete();
        await t.pump();
        await t.pump();
        expect(
            find.text('Nhận được 1 tin. Chọn nhóm bên dưới.\n'
                '❌ Chưa lưu được vote trong các tin này.'),
            findsOneWidget);
        expect(
            find.descendant(
                of: find.byType(SnackBar),
                matching: find.text('Chưa lưu được vote trong các tin vừa nhận: Không kết nối '
                    'được máy chủ, kiểm tra mạng rồi thử lại')),
            findsOneWidget);
        expect(t.getRect(card), before);
      }, zalo.client);
    }, variant: ios);

    for (final (device, scale) in [(Device.iphone15, 1.0), (Device.se, 1.0), (Device.se, 1.35)]) {
      testWidgets(
          '"Tìm nhóm" lúc mạng chập chờn (${device.name}, chữ x$scale): quá 8 giây chưa lưu xong '
          'vote thì báo đừng tắt app; có mạng lại, lưu xong thì câu đó đổi ngay tại chỗ thành '
          '"đã lưu xong", thẻ nhóm không xê dịch', (t) async {
        final zalo = _Zalo()..updates = [_msg('z2', 'Cường', 'B1 1')];
        await http.runWithClient(() async {
          useDevice(t, device, textScale: scale);
          final semantics = t.ensureSemantics();
          final seed = await FakeTeam.create(t, settings: _bot);
          final team = await _Team.over(t, seed);
          await t.pumpWidget(team.app(const ZaloBotScreen()));
          await team.settle(t);
          // Lấy được tin rồi mất mạng: lệnh nhớ nhóm (ghi cài đặt) chưa được nhận.
          team.repo.gate = Completer<void>();
          await t.tap(find.text('Tìm nhóm'));
          await t.pump();
          await t.pump(const Duration(seconds: 3));
          await t.pump(const Duration(seconds: 8));
          await t.pumpAndSettle();
          const received = 'Nhận được 1 tin. Chọn nhóm bên dưới.';
          expect(_shown('$received\n$_votesWaiting'), findsOneWidget, reason: 'tiền đề');
          expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: chưa ghi');
          // Như người dùng sắp chạm chọn nhóm: kéo vừa đủ thấy trọn thẻ (máy nhỏ,
          // chữ lớn); thẻ đã thấy trọn thì không kéo.
          final card = find.text('Nhóm · tin gần nhất từ Cường', skipOffstage: false);
          await Scrollable.ensureVisible(t.element(card),
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
          await t.pumpAndSettle();
          final before = t.getRect(card);
          expect(before.bottom, lessThanOrEqualTo(device.size.height - device.bottom),
              reason: 'tiền đề: thấy trọn thẻ nhóm');

          // Có mạng lại: máy chủ nhận, vote "B1 1" của Cường được ghi.
          team.repo.gate!.complete();
          for (var i = 0; i < 5; i++) {
            await team.settle(t);
          }
          await t.pumpAndSettle();
          expect((await seed.session(t, 's1')).votes['p2'], isTrue, reason: 'vote đã lưu thật');
          expect(zalo.calls, ['getUpdates', 'sendMessage'], reason: 'bot báo lại cho người vote');
          expect(_shown('$received\n✅ Đã lưu xong vote trong các tin này.'), findsOneWidget);
          expect(_shownContaining('đừng tắt app'), findsNothing,
              reason: 'vote đã lưu xong mà màn vẫn bảo chưa lưu xong, đừng tắt app');
          expect(find.semantics.byLabel(RegExp('đừng tắt app')), findsNothing,
              reason: 'VoiceOver không được đọc câu cũ (bản giữ chỗ)');
          expect(t.getRect(card), before,
              reason: 'câu ⏳ dài đổi thành câu ngắn: thẻ nhóm trượt lên dưới ngón tay');
          expect(t.takeException(), isNull);
          semantics.dispose();
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets(
        '"Tìm nhóm" lần hai khi lần đầu còn chờ mạng (iPhone 15): lần đầu lưu xong lúc lần hai '
        'đang nghe thì không đè dòng "Đang lắng nghe"; lần hai xong thì báo như thường', (t) async {
      final zalo = _Zalo()..updates = [_msg('z2', 'Cường', 'B1 1')];
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final seed = await FakeTeam.create(t, settings: _bot);
        final team = await _Team.over(t, seed);
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        team.repo.gate = Completer<void>();
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        await t.pump(const Duration(seconds: 3));
        await t.pump(const Duration(seconds: 8));
        await t.pumpAndSettle();
        expect(_shownContaining(_votesWaiting), findsOneWidget, reason: 'tiền đề');

        // Bấm "Tìm nhóm" lần nữa; trong lúc đang nghe thì có mạng, lần đầu lưu xong.
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        team.repo.gate!.complete();
        for (var i = 0; i < 3; i++) {
          await team.settle(t);
        }
        expect(find.text('Đang lắng nghe...'), findsOneWidget, reason: 'tiền đề: lần hai còn nghe');
        expect(_shownContaining('Đang lắng nghe 25 giây'), findsOneWidget,
            reason: 'kết quả của lần đầu không được đè dòng trạng thái của lần hai');
        expect(_shownContaining('Đã lưu xong vote'), findsNothing);

        await t.pump(const Duration(seconds: 3));
        for (var i = 0; i < 3; i++) {
          await team.settle(t);
        }
        await t.pump(const Duration(seconds: 9));
        await t.pumpAndSettle();
        expect(_shown('Nhận được 1 tin. Chọn nhóm bên dưới.'), findsOneWidget);
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    testWidgets('mất mạng khi lưu token / bật / tắt webhook: quá 8 giây thì các nút mở lại, báo '
        'đã lưu trên máy; lỗi về trước đó vẫn báo', (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await _Team.create(t, settings: {
          ..._bot,
          'zaloWebhookEnabled': true,
          'zaloWebhookUrl': 'https://pb-webhook.vercel.app/demo',
          'zaloWebhookSecret': 'secret-123',
        });
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        const offline = 'Đã lưu trên máy, sẽ gửi lên khi có mạng';
        Future<void> snackGone() async {
          await t.pump(const Duration(seconds: 1));
          await t.pump(const Duration(seconds: 5));
          await t.pumpAndSettle();
          expect(find.byType(SnackBar), findsNothing);
        }

        // Lưu token: máy chủ từ chối ngay thì báo lỗi.
        team.repo.error = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
        await t.tap(find.text('Kiểm tra & lưu'));
        await t.pump();
        await t.pump();
        expect(find.text('❌ Cần mã bảo mật quản trị để sửa'), findsOneWidget);

        // Mất mạng: lệnh ghi không được xác nhận.
        team.repo.error = null;
        team.repo.gate = Completer<void>();
        await t.tap(find.text('Kiểm tra & lưu'));
        await t.pump();
        expect(_button(t, 'Kiểm tra & lưu').onPressed, isNull, reason: 'đang lưu');
        await t.pump(const Duration(seconds: 9));
        await t.pump();
        expect(find.text('✅ Kết nối OK: Bot PB · được phép vào nhóm'), findsOneWidget);
        expect(find.descendant(of: find.byType(SnackBar), matching: find.text(offline)),
            findsOneWidget);
        expect(_button(t, 'Kiểm tra & lưu').onPressed, isNotNull,
            reason: 'trước đây nút xám mãi tới khi có mạng');
        await snackGone();

        // Bật / tắt webhook ở cuối màn: báo bằng thanh thông báo (dòng trạng thái ở
        // đầu màn đang khuất).
        final update = find.text('Cập nhật webhook');
        await t.scrollUntilVisible(update, 200, scrollable: verticalList());
        await t.pumpAndSettle();
        await t.tap(update);
        await t.pump();
        expect(_button(t, 'Cập nhật webhook').onPressed, isNull, reason: 'đang lưu');
        await t.pump(const Duration(seconds: 9));
        await t.pump();
        expect(find.descendant(of: find.byType(SnackBar), matching: find.text(offline)),
            findsOneWidget);
        expect(_button(t, 'Cập nhật webhook').onPressed, isNotNull);
        await snackGone();

        await t.tap(find.text('Tắt webhook'));
        await t.pump();
        expect(_button(t, 'Tắt webhook').onPressed, isNull, reason: 'đang lưu');
        await t.pump(const Duration(seconds: 9));
        await t.pump();
        expect(find.descendant(of: find.byType(SnackBar), matching: find.text(offline)),
            findsOneWidget);
        expect(_button(t, 'Tắt webhook').onPressed, isNotNull);
        expect(zalo.calls, ['getMe', 'getMe', 'setWebhook', 'deleteWebhook']);
        await snackGone();
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    for (final (device, scale) in [(Device.iphone15, 1.0), (Device.se, 1.0), (Device.se, 1.35)]) {
      testWidgets('chạm chọn nhóm phát hiện được (${device.name}, chữ x$scale): thẻ vừa chạm và các '
          'thẻ khác không nhảy dưới ngón tay', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t, settings: {
          ..._bot,
          // Tên vừa đủ dài: tiêu đề thẻ trên xuống dòng hay không tuỳ có dấu tích ở cuối.
          'zaloChats': {
            'g1': _chat('g1', 'Minh Khôi', DateTime(2026, 11, 30)),
            'g2': _chat('g2-7f3a9c2e5b1d4a6f', 'Nguyễn Thị Phương Thảo', DateTime(2026, 11, 29)),
          },
        });
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        final first = find.text('Nhóm · tin gần nhất từ Minh Khôi');
        final second = find.text('Nhóm · tin gần nhất từ Nguyễn Thị Phương Thảo');
        await t.scrollUntilVisible(second, 100, scrollable: verticalList());
        // Thẻ đầu lên sát mép trên: thấy trọn cả hai thẻ.
        await t.ensureVisible(first);
        await t.pumpAndSettle();
        Rect card(Finder f) => t.getRect(find.ancestor(of: f, matching: find.byType(Card)));

        // Chọn thẻ trên, rồi đổi sang thẻ dưới (thẻ trên mất dấu tích).
        for (final (tap, other) in [(first, second), (second, first)]) {
          final before = (card(tap), card(other));
          await t.tap(tap);
          await team.settle(t);
          await t.pumpAndSettle();
          expect(card(tap), before.$1, reason: 'thẻ vừa chạm nhảy dưới ngón tay');
          expect(card(other), before.$2);
        }
        expect((await _doc(t, team.teamDoc))['zaloGroupId'], 'g2-7f3a9c2e5b1d4a6f');
        expect(find.text('chat_id: g2-7f3a9c2e5b1d4a6f'), findsOneWidget,
            reason: 'dòng nhóm đang chọn (dưới danh sách) cập nhật theo');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final scale in [1.0, 1.35]) {
      testWidgets('cuộn hết danh sách (iPhone 15, chữ x$scale): thẻ lưu ý cuối cùng nằm trên thanh Home',
          (t) async {
        useDevice(t, Device.iphone15, textScale: scale);
        final team = await FakeTeam.create(t, settings: _bot);
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        final last = find.textContaining('Token được lưu trong dữ liệu nhóm');
        await t.scrollUntilVisible(last, 300, scrollable: verticalList());
        await t.drag(verticalList(), const Offset(0, -2000));
        await t.pumpAndSettle();
        final card = t.getRect(find.ancestor(of: last, matching: find.byType(Card)));
        expect(card.bottom, lessThanOrEqualTo(Device.iphone15.size.height - Device.iphone15.bottom),
            reason: 'cuối danh sách nằm dưới thanh Home');
      }, variant: ios);
    }

    for (final (device, scale) in [(Device.se, 1.0), (Device.se, 2.0), (Device.iphone15, 1.0)]) {
      testWidgets('ô URL webhook + bàn phím (${device.name}, chữ x$scale): phím Tiếp sang ô Secret',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t, settings: _bot);
        await t.pumpWidget(team.app(const ZaloBotScreen()));
        await team.settle(t);
        final url = _field('URL webhook (Vercel)');
        await t.scrollUntilVisible(url, 100, scrollable: verticalList());
        await t.pumpAndSettle();
        await t.tap(url);
        await setKeyboard(t, device.keyboard);
        await t.pumpAndSettle();
        await _press(t, TextInputAction.next);
        await t.pumpAndSettle();
        expect(_focused(t, _field('Secret (ZALO_SECRET trên Vercel)')), isTrue);
        expect(t.testTextInput.isVisible, isTrue);
      }, variant: ios);
    }
  });

  // ============================================ phím Tiếp trong hộp nhập mã
  group('phím Tiếp sang đúng ô kế tiếp, không nhảy sang nút', () {
    /// Người dùng kéo nội dung hộp lên xuống (đọc lại lời dặn) rồi kéo về tới
    /// chỗ ô đang gõ vừa ló ra trên hàng nút, ô vẫn giữ con trỏ: ô kế tiếp lúc
    /// này nằm dưới hàng nút. Hộp không cuộn được (đủ chỗ) thì giữ nguyên.
    Future<void> peekAboveButtons(WidgetTester t, Finder field) async {
      final scroll = t.state<ScrollableState>(find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down)));
      final buttons = t.getRect(find.widgetWithText(TextButton, 'Huỷ')).top;
      final pos = scroll.position;
      final delta = t.getRect(field).top - (buttons - 10);
      pos.jumpTo((pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent));
      await t.pumpAndSettle();
    }

    for (final (device, scale) in [(Device.se, 1.0), (Device.se, 2.0), (Device.iphone15, 1.0)]) {
      testWidgets('Đổi mã (${device.name}, chữ x$scale, bàn phím bật): Tiếp đi lần lượt 3 ô',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _openChangePin(t, team);
        await setKeyboard(t, device.keyboard);
        await t.pumpAndSettle();
        await _type(t, kAdminPin);
        await _press(t, TextInputAction.next);
        await t.pumpAndSettle();
        expect(_focused(t, _field('Mã mới (≥ 6 ký tự)')), isTrue);
        await _type(t, '654321');
        await peekAboveButtons(t, _field('Mã mới (≥ 6 ký tự)'));
        expect(_focused(t, _field('Mã mới (≥ 6 ký tự)')), isTrue);
        await _press(t, TextInputAction.next);
        await t.pumpAndSettle();
        expect(_focused(t, _field('Nhập lại mã mới')), isTrue,
            reason: 'ô sau khuất dưới hàng nút thì Tiếp nhảy sang nút Huỷ, bàn phím cất');
        expect(t.testTextInput.isVisible, isTrue);
        await _type(t, '654321');
        await _press(t, TextInputAction.done);
        await t.pumpAndSettle();
        expect(team.auth.pin, '654321');
        expect(find.byType(AlertDialog), findsNothing);
      }, variant: ios);

      testWidgets('Đặt mã (${device.name}, chữ x$scale, bàn phím bật): Tiếp sang ô Nhập lại',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t, admin: false, hasAdminPin: false);
        await _openSettings(t, team);
        await t.tap(find.text('Mã bảo mật quản trị'));
        await t.pumpAndSettle();
        await setKeyboard(t, device.keyboard);
        await t.pumpAndSettle();
        await _type(t, '123456');
        await peekAboveButtons(t, _field('Mã bảo mật'));
        expect(_focused(t, _field('Mã bảo mật')), isTrue);
        await _press(t, TextInputAction.next);
        await t.pumpAndSettle();
        expect(_focused(t, _field('Nhập lại')), isTrue,
            reason: 'ô sau khuất dưới hàng nút thì Tiếp nhảy sang nút Huỷ, bàn phím cất');
        expect(t.testTextInput.isVisible, isTrue);
      }, variant: ios);
    }
  });

  // ====================================================== chữ trợ năng rất lớn
  group('chữ trợ năng rất lớn (SE, x2.35): tiêu đề dòng không bị bẻ giữa chữ', () {
    testWidgets('Cài đặt', (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t, admin: false);
      await _openSettings(t, team);
      for (var i = 0; i < 12; i++) {
        _expectTitlesFitWords(t);
        await t.drag(verticalList(), const Offset(0, -200));
        await t.pumpAndSettle();
      }
      expect(find.textContaining('Firebase project'), findsOneWidget, reason: 'đã cuộn hết danh sách');
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets('Zalo Bot (có nhóm đã chọn, nhóm phát hiện được, người đã liên kết)', (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t, extra: _linkAn, settings: {
        ..._bot,
        ..._group,
        'zaloGroupId': 'g1',
        'zaloGroupName': 'Nhóm Zalo (Bình đã @bot)',
      });
      await t.pumpWidget(team.app(const ZaloBotScreen()));
      await team.settle(t);
      for (var i = 0; i < 30; i++) {
        _expectTitlesFitWords(t);
        await t.drag(verticalList(), const Offset(0, -200));
        await t.pumpAndSettle();
      }
      expect(find.textContaining('Token được lưu trong dữ liệu nhóm'), findsOneWidget,
          reason: 'đã cuộn hết danh sách');
      expect(t.takeException(), isNull);
    }, variant: ios);
  });
}
