// Màn buổi chơi lúc mạng yếu ở sân. Vote lấy từ Zalo ("Đồng bộ ngay" hay app tự
// hỏi nền) quá 8 giây chưa lưu xong thì thẻ bot và dải dưới cùng màn hình dặn
// "đừng tắt app": Zalo không trao lại tin đã trao, tắt app lúc đó là mất vote.
// Rời màn buổi (quay ra danh sách, mở lại màn, đổi nhóm) thì dải vẫn dặn tới đúng
// lúc lưu xong / hỏng, không nằm lại; hỏng thì báo đúng một lần ở màn đang mở.
// (Vòng 8: dải dặn cả khi màn còn mở, lưu hỏng luôn báo bằng thanh thông báo nêu
// tên người gửi; xem thêm ui_session_round8_test.dart.)
//
// Hộp thoại có ô nhập của màn (Gán, Số khách, Nhập kết quả vote, Giá nước) theo
// bàn phím ngay: dải hiện / mất lúc bàn phím đang mở thì hộp đứng yên dưới ngón
// tay; bàn phím trượt lên / xuống thì nút không nằm dưới bàn phím.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pickleball_fund/main.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/sessions/session_detail_screen.dart';
import 'package:pickleball_fund/screens/team_gate_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/harness.dart';

/// Nhóm có Zalo bot, app tự hỏi Zalo (không webhook).
const _bot = {'zaloBotToken': 'tok', 'zaloBotName': 'Bot Quỹ', 'zaloGroupId': 'g1'};

/// Webhook bật: app không tự hỏi Zalo (không có hẹn giờ chờ).
const _webhook = {..._bot, 'zaloWebhookEnabled': true, 'zaloWebhookUrl': 'https://hook.test'};

/// Dòng trạng thái của thẻ bot khi vote lấy từ Zalo quá 8 giây chưa lưu xong.
const _votesWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. '
    'App sẽ lưu tiếp khi có mạng (đừng tắt app).';

/// Lời dặn ở dải dưới cùng màn hình (cùng câu màn Zalo Bot).
const _savingVotes = 'Mạng yếu, đang lưu vote từ Zalo… Đừng tắt app.';

/// Máy chủ không trả lời (friendlyError của lỗi 'unavailable').
const _noServer = 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';

/// Báo ở màn đang mở khi lưu vote trong tin "1" của Cường hỏng (vòng 8: nêu tên
/// người gửi).
const _goneError = 'Chưa lưu được vote trong tin Zalo của Cường: $_noServer';

/// Như [_goneError], cho tin của Đức; [_bothError]: hai lần hỏng gần nhau báo gộp.
const _ducError = 'Chưa lưu được vote trong tin Zalo của Đức: $_noServer';
const _bothError = 'Chưa lưu được vote trong tin Zalo của Đức, Cường: $_noServer';

/// Dòng trạng thái khi lưu vote hỏng lúc màn buổi còn mở.
const _lineError = 'Không ghi được vote từ Zalo: $_noServer';

final _unavailable = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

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

/// Zalo giả. Lần hỏi ngắn ("Đồng bộ ngay") lấy một lô trong [syncs]. Lần hỏi dài
/// (app tự hỏi nền) chờ lô kế tiếp trong [polls]; hết lô thì chờ 15 giây như long
/// polling thật rồi không có gì.
class _Zalo {
  final syncs = <List<Map<String, dynamic>>>[];
  final polls = <Future<List<Map<String, dynamic>>>>[];

  http.Client client() => MockClient((req) async {
        final method = req.url.pathSegments.last;
        final body = jsonDecode(req.body) as Map;
        if (method == 'getUpdates') {
          if ((body['timeout'] as num).toInt() > 3) {
            if (polls.isNotEmpty) return _ok(await polls.removeAt(0));
            await Future<void>.delayed(const Duration(seconds: 15));
          } else if (syncs.isNotEmpty) {
            return _ok(syncs.removeAt(0));
          }
          return _ok(const <Object>[]);
        }
        if (method == 'sendMessage') return _ok({'message_id': 'm1'});
        return _ok(true);
      });

  static http.Response _ok(Object result) => http.Response(
      jsonEncode({'ok': true, 'result': result}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});
}

/// Lưu qua Firestore giả. Giao dịch ghi vote của từng người (theo id) chờ tới khi
/// mục của người đó trong [holds] xong (sóng yếu ở sân); có lỗi trong [fails] thì
/// giao dịch đó hỏng.
class _Repo extends TeamRepository {
  _Repo(super.teamId, {super.firestore}) {
    sendBatch = FakeTeam.fakeSend;
  }

  final holds = <String, Completer<void>>{};
  final fails = <String, Object>{};

  @override
  Future<bool> updateVotingSessionFields(String id, Map<String, dynamic> data) async {
    for (final key in data.keys.where((k) => k.startsWith('votes.'))) {
      final pid = key.substring('votes.'.length);
      final hold = holds[pid];
      if (hold != null) await hold.future;
      final error = fails[pid];
      if (error != null) throw error;
    }
    return super.updateVotingSessionFields(id, data);
  }
}

/// TeamStore thật trên dữ liệu mẫu của [team] nhưng lưu qua [_Repo] (dựng trong
/// runAsync: kho dựng ở vùng giờ giả rồi dùng trong runAsync có thể kẹt).
Future<(TeamStore, _Repo)> _ownStore(WidgetTester t, FakeTeam team) async {
  late _Repo repo;
  late TeamStore store;
  await t.runAsync(() async {
    repo = _Repo(FakeTeam.teamId, firestore: team.db);
    store = TeamStore(repo, auth: team.auth);
    bool loading() =>
        store.players.isEmpty ||
        store.sessions.isEmpty ||
        store.drinkTypes.isEmpty ||
        store.settings.adminUid.isEmpty ||
        store.settings.zaloBotToken.isEmpty;
    for (var i = 0; i < 100 && loading(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return (store, repo);
}

/// Thanh thông báo của app, ghi lại mọi câu đã báo: mỗi lần lưu hỏng phải được
/// báo đúng một lần (báo hai lần thì câu sau cất câu trước, nhìn không ra).
class _Messenger extends ScaffoldMessenger {
  const _Messenger({super.key, required super.child});

  @override
  ScaffoldMessengerState createState() => _MessengerState();
}

class _MessengerState extends ScaffoldMessengerState {
  final told = <String>[];

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(SnackBar snackBar,
      {AnimationStyle? snackBarAnimationStyle}) {
    final content = snackBar.content;
    told.add(content is Text ? content.data ?? '' : '$content');
    return super.showSnackBar(snackBar, snackBarAnimationStyle: snackBarAnimationStyle);
  }
}

List<String> _told(GlobalKey<ScaffoldMessengerState> messenger) =>
    (messenger.currentState! as _MessengerState).told;

/// Giống lib/main.dart (theme, chạm ra ngoài cất bàn phím, tiếng Việt, thanh
/// thông báo của app phía trên dải dặn đừng tắt app dưới cùng), trên [store].
Widget _app(TeamStore store, Widget home, {Key? messenger}) => TeamScope(
      store: store,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        actions: appActions(),
        builder: (context, child) =>
            _Messenger(key: messenger, child: SlowSaveBar.builder(context, child)),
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

/// Màn trước (như danh sách buổi): nút mở màn buổi s1, để rời màn rồi mở lại.
Widget _host() => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => const SessionDetailScreen(sessionId: 's1'))),
            child: const Text('Mở buổi'),
          ),
        ),
      ),
    );

/// Cho Firestore giả, TeamStore chạy xong các lệnh đang chờ rồi vẽ lại.
Future<void> _settle(WidgetTester t, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Vài khung hình (chuyển màn, mở hộp...) mà không chờ "yên": vạch "Đang lưu"
/// chạy mãi trong lúc còn lần lưu chưa xong.
Future<void> _frames(WidgetTester t, {int count = 20}) async {
  for (var i = 0; i < count; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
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

/// Mọi lời dặn "đừng tắt app" đang thấy (dòng trạng thái của thẻ bot, dải dưới
/// cùng), bỏ chữ ẩn chỉ để giữ chỗ.
List<String> _warnings(WidgetTester t) => find
    .byElementPredicate((e) =>
        e.widget is Text &&
        RegExp('[Đđ]ừng tắt app').hasMatch((e.widget as Text).data ?? '') &&
        !_hidden(e))
    .evaluate()
    .map((e) => (e.widget as Text).data!)
    .toList();

/// Số lời dặn "đừng tắt app" VoiceOver đọc được.
int _voiceOver() => find.semantics.byLabel(RegExp('[Đđ]ừng tắt app')).evaluate().length;

/// Chữ ở dải dưới cùng màn hình; null: không có dải.
String? _strip(WidgetTester t) {
  final strips = t.widgetList<SlowSaveStrip>(find.byType(SlowSaveStrip)).toList();
  expect(strips.length, lessThanOrEqualTo(1));
  return strips.isEmpty ? null : strips.single.text;
}

/// Mở màn buổi s1 từ màn trước: máy quản trị, app tự hỏi Zalo. Lô tin cho các
/// lần hỏi nền ([_Zalo.polls]) phải đặt trước khi gọi.
Future<(FakeTeam, _Repo, GlobalKey<ScaffoldMessengerState>)> _openSession(WidgetTester t) async {
  useDevice(t, Device.iphone15);
  final team = await FakeTeam.create(t, settings: _bot);
  final (store, repo) = await _ownStore(t, team);
  final messenger = GlobalKey<ScaffoldMessengerState>();
  await t.pumpWidget(_app(store, _host(), messenger: messenger));
  await t.tap(find.text('Mở buổi'));
  await _frames(t);
  await _settle(t);
  expect(find.byType(SessionDetailScreen), findsOneWidget, reason: 'tiền đề: đã mở màn buổi');
  expect((await team.session(t, 's1')).votes['p2'], isFalse,
      reason: 'dữ liệu mẫu: Cường đang "không đi" B1');
  return (team, repo, messenger);
}

/// Bấm "Đồng bộ ngay": Zalo trao tin "1" của Cường, giao dịch ghi vote của Cường
/// chờ mạng; đợi qua mốc 8 giây. Trả về chỗ giữ giao dịch đó.
Future<Completer<void>> _syncSlow(WidgetTester t, _Zalo zalo, _Repo repo) async {
  final hold = repo.holds['p2'] = Completer<void>();
  zalo.syncs.add([_msg('z2', 'Cường', '1')]);
  await t.tap(find.text('Đồng bộ ngay'));
  await _frames(t);
  await t.pump(const Duration(seconds: 8));
  await _frames(t);
  return hold;
}

/// Quay ra màn trước (nút quay lại).
Future<void> _leaveSession(WidgetTester t) async {
  t.state<NavigatorState>(find.byType(Navigator)).pop();
  await _frames(t);
  expect(find.byType(SessionDetailScreen), findsNothing, reason: 'tiền đề: đã rời màn buổi');
}

/// Dọn app, rồi cho lần hỏi Zalo nền còn đang chờ của màn đã đóng chạy xong.
Future<void> _finish(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(seconds: 16));
  }
}

// ------------------------------------------------------------- hộp thoại

/// Tin Zalo "Long Phạm" chờ gán ở buổi s1 (nút Gán trên thẻ bot).
Future<void> _pendingLong(
        FakeFirebaseFirestore db, DocumentReference<Map<String, dynamic>> team) =>
    team.collection('sessions').doc('s1').update({
      'zaloPending': [
        ZaloPendingVote(
                zaloId: 'z-long', name: 'Long Phạm', text: '1', vote: true, date: DateTime.now())
            .toMap(),
      ],
    });

/// Cuộn tới [f] rồi chạm.
Future<void> _tapListed(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 120, scrollable: verticalList());
  await t.pumpAndSettle();
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

/// Các hộp thoại có ô nhập của màn buổi chơi và cách mở từng hộp.
final _dialogs = <(String, Future<void> Function(WidgetTester))>[
  ('Gán', (t) => _tapListed(t, find.text('Gán'))),
  ('Số khách', (t) => _tapListed(t, find.text('Khách (ngoài danh sách)'))),
  ('Nhập kết quả vote', (t) => _tapListed(t, find.text('Dán kết quả từ Zalo'))),
  (
    'Giá nước',
    (t) async {
      await t.tap(find.descendant(of: find.byType(TabBar), matching: find.text('Nước')));
      await t.pumpAndSettle();
      await t.tap(find.byType(ActionChip).first);
      await t.pumpAndSettle();
    }
  ),
];

Finder get _dialog => find.byType(AlertDialog);

Finder get _field => find.descendant(of: _dialog, matching: find.byType(EditableText)).first;

Finder get _buttons =>
    find.descendant(of: _dialog, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));

Rect _box(Element e) {
  final b = e.renderObject! as RenderBox;
  return b.localToGlobal(Offset.zero) & b.size;
}

/// Chỗ của hộp, ô nhập và từng nút trong hộp.
Map<String, Rect> _rects(WidgetTester t) => {
      'hộp': t.getRect(find.descendant(of: find.byType(Dialog), matching: find.byType(Material))
          .first),
      'ô nhập': t.getRect(_field),
      for (final (i, e) in _buttons.evaluate().indexed) 'nút $i': _box(e),
    };

/// Qua [frames] khung hình 16ms: chỗ nào nhích nhiều nhất bao nhiêu so với khung
/// trước, và so với lúc đầu.
Future<(double, double)> _track(WidgetTester t, {int frames = 10}) async {
  final start = _rects(t);
  var prev = start;
  var step = 0.0, total = 0.0;
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 16));
    final now = _rects(t);
    for (final k in now.keys) {
      final a = now[k]!;
      double moved(Rect? b) =>
          b == null ? 0 : math.max((a.top - b.top).abs(), (a.bottom - b.bottom).abs());
      step = math.max(step, moved(prev[k]));
      total = math.max(total, moved(start[k]));
    }
    prev = now;
  }
  return (step, total);
}

/// Bàn phím trượt từ [from] tới [to] trong 15 khung hình như iOS (vùng an toàn
/// dưới đáy = thanh Home trừ phần bàn phím đã che). Trả về số lần một nút nằm
/// dưới bàn phím, và lần nhích ngược chiều bàn phím lớn nhất (bàn phím lên mà
/// nút tụt xuống, hay ngược lại).
Future<(int, double)> _slide(WidgetTester t, Device d, double from, double to) async {
  final dpr = t.view.devicePixelRatio;
  final rising = to > from;
  Map<int, double> bottoms() => {
        for (final (i, e) in _buttons.evaluate().indexed) i: _box(e).bottom,
      };
  var under = 0;
  var against = 0.0;
  var prev = bottoms();
  for (var i = 1; i <= 15; i++) {
    final x = i / 15;
    final eased = x < 0.5 ? 2 * x * x : 1 - math.pow(-2 * x + 2, 2) / 2;
    final k = from + (to - from) * eased;
    t.view.viewInsets = FakeViewPadding(bottom: k * dpr);
    t.view.padding =
        FakeViewPadding(top: t.view.padding.top, bottom: math.max(0.0, d.bottom - k) * dpr);
    await t.pump(const Duration(milliseconds: 16));
    final now = bottoms();
    for (final key in now.keys) {
      if (now[key]! > d.size.height - k + 0.5) under++;
      final p = prev[key];
      if (p != null) against = math.max(against, rising ? now[key]! - p : p - now[key]!);
    }
    prev = now;
  }
  return (under, against);
}

/// Con trỏ của ô đang gõ có nằm trong phần nội dung nhìn thấy của hộp (không
/// khuất sau hàng nút) không. Chỉ cho hộp cuộn được (Gán không cuộn cả hộp).
bool _caretInView(WidgetTester t) {
  final re = t.state<EditableTextState>(_field).renderEditable;
  final caret = re.getLocalRectForCaret(re.selection!.extent);
  final top = re.localToGlobal(Offset(0, caret.top)).dy;
  final view = t.getRect(find.descendant(of: _dialog, matching: find.byType(Scrollable)).first);
  return top >= view.top - 0.5 && top + re.preferredLineHeight <= view.bottom + 0.5;
}

void main() {
  setUpAll(loadAppFonts);

  group('vote lấy từ Zalo chưa lưu xong mà đã rời màn buổi: dải dưới cùng vẫn dặn', () {
    for (final fail in [false, true]) {
      testWidgets(
          '"Đồng bộ ngay" quá 8 giây chưa lưu vote của Cường, quay ra danh sách buổi: dải dặn '
          '(một lời dặn) tới khi ${fail ? 'hỏng, báo đúng một lần ở màn đang mở' : 'lưu xong'}',
          (t) async {
        final zalo = _Zalo();
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (team, repo, messenger) = await _openSession(t);
          final hold = await _syncSlow(t, zalo, repo);
          // Vòng 8: dải dặn cả khi màn còn mở (thẻ bot có lúc không thấy được).
          expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]),
              reason: 'màn còn mở: thẻ bot và dải cùng dặn');
          expect(_strip(t), _savingVotes);
          expect(_voiceOver(), 2);

          await _leaveSession(t);
          expect((await team.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: chưa lưu');
          expect(_strip(t), _savingVotes,
              reason: 'vote của Cường chỉ còn trong bộ nhớ app mà không còn lời dặn nào');
          expect(_warnings(t), [_savingVotes]);
          expect(_voiceOver(), 1, reason: 'VoiceOver đọc lời dặn');

          if (fail) repo.fails['p2'] = _unavailable;
          hold.complete();
          await _settle(t);
          expect((await team.session(t, 's1')).votes['p2'], fail ? isFalse : isTrue);
          expect(_strip(t), isNull, reason: 'đã có kết quả mà dải vẫn dặn');
          expect(_told(messenger), fail ? [_goneError] : isEmpty);
          if (fail) {
            expect(find.text(_goneError), findsOneWidget,
                reason: 'vote của Cường chưa được tính: phải báo ở màn đang mở');
          }
          expect(t.takeException(), isNull);
          semantics.dispose();
          await _finish(t);
        }, zalo.client);
      }, variant: ios);
    }

    for (final fail in [false, true]) {
      testWidgets(
          '"Đồng bộ ngay" rồi rời màn ngay (trước mốc 8 giây), vote của Cường chưa lưu: tới mốc 8 '
          'giây thì dải dặn, ${fail ? 'hỏng thì thôi dặn và báo một lần' : 'lưu xong thì thôi'}',
          (t) async {
        final zalo = _Zalo();
        await http.runWithClient(() async {
          final (team, repo, messenger) = await _openSession(t);
          final hold = repo.holds['p2'] = Completer<void>();
          zalo.syncs.add([_msg('z2', 'Cường', '1')]);
          await t.tap(find.text('Đồng bộ ngay'));
          await _frames(t);
          await _leaveSession(t);
          expect(_strip(t), isNull, reason: 'chưa tới mốc 8 giây: chưa dặn');

          await t.pump(const Duration(seconds: 7));
          await _frames(t);
          expect((await team.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề');
          expect(_strip(t), _savingVotes,
              reason: 'quá 8 giây chưa lưu mà màn đã đóng: không còn dòng nào khác dặn');

          if (fail) repo.fails['p2'] = _unavailable;
          hold.complete();
          await _settle(t);
          expect(_strip(t), isNull);
          expect(_told(messenger), fail ? [_goneError] : isEmpty);
          expect(t.takeException(), isNull);
          await _finish(t);
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets(
        'rời màn trước mốc 8 giây, lưu vote hỏng ngay sau đó: báo đúng một lần ở màn đang mở, '
        'không có dải (cả khi qua mốc 8 giây)', (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final (team, repo, messenger) = await _openSession(t);
        final hold = repo.holds['p2'] = Completer<void>();
        zalo.syncs.add([_msg('z2', 'Cường', '1')]);
        await t.tap(find.text('Đồng bộ ngay'));
        await _frames(t);
        await _leaveSession(t);

        repo.fails['p2'] = _unavailable;
        hold.complete();
        await _settle(t);
        expect(_told(messenger), [_goneError]);
        expect(find.text(_goneError), findsOneWidget);
        expect(_strip(t), isNull);
        await t.pump(const Duration(seconds: 9));
        await _frames(t);
        expect(_strip(t), isNull, reason: 'đã hỏng: qua mốc 8 giây cũng không dặn');
        expect(_told(messenger), [_goneError], reason: 'báo đúng một lần');
        expect((await team.session(t, 's1')).votes['p2'], isFalse);
        expect(t.takeException(), isNull);
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    for (final fail in [false, true]) {
      testWidgets(
          'app tự hỏi Zalo (nền) lấy được tin của Cường, quá 8 giây chưa lưu, quay ra danh sách '
          'buổi: dải dặn tới khi ${fail ? 'hỏng, báo đúng một lần' : 'lưu xong'}', (t) async {
        final zalo = _Zalo();
        final batch = Completer<List<Map<String, dynamic>>>();
        zalo.polls.add(batch.future);
        await http.runWithClient(() async {
          final (team, repo, messenger) = await _openSession(t);
          final hold = repo.holds['p2'] = Completer<void>();
          batch.complete([_msg('z2', 'Cường', '1')]);
          await _frames(t);
          await t.pump(const Duration(seconds: 8));
          await _frames(t);
          expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]),
              reason: 'tiền đề: thẻ bot và dải (vòng 8) cùng dặn');
          expect(_strip(t), _savingVotes);

          await _leaveSession(t);
          expect(_strip(t), _savingVotes);
          if (fail) repo.fails['p2'] = _unavailable;
          hold.complete();
          await _settle(t);
          expect((await team.session(t, 's1')).votes['p2'], fail ? isFalse : isTrue);
          expect(_strip(t), isNull);
          expect(_told(messenger), fail ? [_goneError] : isEmpty);
          expect(t.takeException(), isNull);
          await _finish(t);
        }, zalo.client);
      }, variant: ios);
    }

    for (final fail in [false, true]) {
      testWidgets(
          'rời màn lúc app đang hỏi Zalo (nền), tin của Cường về sau khi đã rời màn và lưu chậm: '
          'vẫn được lưu; quá 8 giây thì dải dặn tới khi '
          '${fail ? 'hỏng (báo một lần)' : 'lưu xong'}',
          (t) async {
        final zalo = _Zalo();
        final batch = Completer<List<Map<String, dynamic>>>();
        zalo.polls.add(batch.future);
        await http.runWithClient(() async {
          final (team, repo, messenger) = await _openSession(t);
          await _leaveSession(t);
          expect(_strip(t), isNull, reason: 'chưa có vote nào chờ lưu');

          final hold = repo.holds['p2'] = Completer<void>();
          batch.complete([_msg('z2', 'Cường', '1')]);
          await _frames(t);
          expect(_strip(t), isNull, reason: 'chưa tới mốc 8 giây');
          await t.pump(const Duration(seconds: 8));
          await _frames(t);
          expect(_strip(t), _savingVotes,
              reason: 'Zalo đã trao tin của Cường: tắt app lúc này là mất vote');

          if (fail) repo.fails['p2'] = _unavailable;
          hold.complete();
          await _settle(t);
          expect((await team.session(t, 's1')).votes['p2'], fail ? isFalse : isTrue,
              reason: 'tin Zalo đã trao phải được lưu, kể cả khi đã rời màn');
          expect(_strip(t), isNull);
          expect(_told(messenger), fail ? [_goneError] : isEmpty);
          expect(t.takeException(), isNull);
          await _finish(t);
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets(
        'rời màn lúc vote của Cường chưa lưu rồi mở lại màn buổi: màn mới không dặn cho lần cũ, '
        'dải vẫn dặn (một lời dặn), lưu xong thì thôi', (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (team, repo, messenger) = await _openSession(t);
        final hold = await _syncSlow(t, zalo, repo);
        await _leaveSession(t);
        expect(_strip(t), _savingVotes, reason: 'tiền đề');

        await t.tap(find.text('Mở buổi'));
        await _frames(t);
        await _settle(t);
        expect(find.byType(SessionDetailScreen), findsOneWidget);
        expect(_warnings(t), [_savingVotes],
            reason: 'màn mới không biết lần cũ (không có dòng ⏳), dải vẫn dặn');
        expect(_voiceOver(), 1);

        hold.complete();
        await _settle(t);
        expect((await team.session(t, 's1')).votes['p2'], isTrue);
        expect(_strip(t), isNull, reason: 'đã lưu xong mà dải vẫn dặn');
        expect(_warnings(t), isEmpty);
        expect(_told(messenger), isEmpty);
        expect(t.takeException(), isNull);
        semantics.dispose();
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'tin của Đức (app tự hỏi nền) và của Cường ("Đồng bộ ngay") cùng chưa lưu, rời màn, cả '
        'hai về sau hỏng: mỗi lần hỏng báo đúng một lần (lần sau gộp lần trước đang hiện), dải '
        'dặn tới khi hết chờ', (t) async {
      final zalo = _Zalo();
      final batch = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(batch.future);
      await http.runWithClient(() async {
        final (team, repo, messenger) = await _openSession(t);
        final duc = repo.holds['p5'] = Completer<void>();
        batch.complete([_msg('z5', 'Đức', '1')]);
        await _frames(t);
        final cuong = await _syncSlow(t, zalo, repo);
        expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]),
            reason: 'tiền đề: một dòng ⏳ và một lời dặn ở dải cho cả hai');
        await _leaveSession(t);
        expect(_strip(t), _savingVotes);

        repo.fails['p5'] = _unavailable;
        duc.complete();
        await _settle(t);
        expect(_told(messenger), [_ducError]);
        expect(_strip(t), _savingVotes, reason: 'vote của Cường còn chờ');

        repo.fails['p2'] = _unavailable;
        cuong.complete();
        await _settle(t);
        // Câu báo của Đức còn hiện: báo gộp, không cất mất tên Đức.
        expect(_told(messenger), [_ducError, _bothError], reason: 'mỗi lần hỏng báo một lần');
        expect(_strip(t), isNull);
        final s1 = await team.session(t, 's1');
        expect(s1.votes['p2'], isFalse);
        expect(s1.votes.containsKey('p5'), isFalse);
        expect(t.takeException(), isNull);
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'tin của Đức (app tự hỏi nền) quá 8 giây chưa lưu; bấm "Đồng bộ ngay" (Cường) rồi rời màn '
        'ngay, tin của Cường cũng quá 8 giây: vẫn một lời dặn, cả hai lưu xong thì dải mất hẳn',
        (t) async {
      final zalo = _Zalo();
      final batch = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(batch.future);
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (team, repo, messenger) = await _openSession(t);
        final duc = repo.holds['p5'] = Completer<void>();
        batch.complete([_msg('z5', 'Đức', '1')]);
        await _frames(t);
        await t.pump(const Duration(seconds: 8));
        await _frames(t);
        expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]), reason: 'tiền đề');

        final cuong = repo.holds['p2'] = Completer<void>();
        zalo.syncs.add([_msg('z2', 'Cường', '1')]);
        await t.tap(find.text('Đồng bộ ngay'));
        await _frames(t);
        await _leaveSession(t);
        expect(_strip(t), _savingVotes, reason: 'vote của Đức chưa lưu');
        await t.pump(const Duration(seconds: 7));
        await _frames(t);
        expect(_strip(t), _savingVotes);
        expect(_voiceOver(), 1, reason: 'một lời dặn');

        duc.complete();
        await _settle(t);
        expect(_strip(t), _savingVotes, reason: 'vote của Cường còn chờ');
        cuong.complete();
        await _settle(t);
        final s1 = await team.session(t, 's1');
        expect(s1.votes['p2'], isTrue);
        expect(s1.votes['p5'], isTrue);
        expect(_strip(t), isNull, reason: 'đã lưu xong hết mà dải nằm lại');
        expect(_told(messenger), isEmpty);
        semantics.dispose();
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'rời màn, dải dặn cho vote của Cường rồi thôi khi lưu xong; tin của Đức về sau (lần hỏi '
        'nền còn đang chờ của màn đã đóng) cũng lưu chậm: dải dặn lại lần nữa tới khi lưu xong',
        (t) async {
      final zalo = _Zalo();
      final batch = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(batch.future);
      await http.runWithClient(() async {
        final (team, repo, messenger) = await _openSession(t);
        final cuong = await _syncSlow(t, zalo, repo);
        await _leaveSession(t);
        expect(_strip(t), _savingVotes, reason: 'tiền đề');
        cuong.complete();
        await _settle(t);
        expect(_strip(t), isNull, reason: 'tiền đề: vote của Cường đã lưu');

        final duc = repo.holds['p5'] = Completer<void>();
        batch.complete([_msg('z5', 'Đức', '1')]);
        await _frames(t);
        await t.pump(const Duration(seconds: 8));
        await _frames(t);
        expect(_strip(t), _savingVotes,
            reason: 'vote của Đức chỉ còn trong bộ nhớ app: dải phải dặn lại');
        duc.complete();
        await _settle(t);
        expect((await team.session(t, 's1')).votes['p5'], isTrue);
        expect(_strip(t), isNull);
        expect(_told(messenger), isEmpty);
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'màn còn mở: lưu vote hỏng về muộn (lần hỏi nền và "Đồng bộ ngay"), lần đầu lúc dòng ⏳ '
        'còn dặn cho lô kia: mỗi lần hỏng một thanh thông báo nêu tên (lần sau gộp lần trước), '
        'dòng trạng thái cũng ghi lỗi; hết chờ thì hết dải', (t) async {
      final zalo = _Zalo();
      final batch = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(batch.future);
      await http.runWithClient(() async {
        final (team, repo, messenger) = await _openSession(t);
        final duc = repo.holds['p5'] = Completer<void>();
        batch.complete([_msg('z5', 'Đức', '1')]);
        await _frames(t);
        final cuong = await _syncSlow(t, zalo, repo);
        expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]), reason: 'tiền đề');

        repo.fails['p5'] = _unavailable;
        duc.complete();
        await _settle(t);
        expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]),
            reason: 'vote của Cường còn chờ');
        // Dòng trạng thái đang dặn ⏳ cho Cường (che lỗi của Đức): phải báo riêng.
        expect(_told(messenger), [_ducError], reason: 'vote của Đức mất mà không ai biết');
        repo.fails['p2'] = _unavailable;
        cuong.complete();
        await _settle(t);
        expect(_warnings(t), isEmpty);
        expect(find.text(_lineError), findsOneWidget, reason: 'dòng trạng thái báo hỏng');
        expect(_told(messenger), [_ducError, _bothError]);
        expect(_strip(t), isNull);
        expect(t.takeException(), isNull);
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets('rời màn khi vote đã lưu xong (quá 8 giây rồi mới xong): không có dải', (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final (team, repo, messenger) = await _openSession(t);
        final hold = await _syncSlow(t, zalo, repo);
        hold.complete();
        await _settle(t);
        expect((await team.session(t, 's1')).votes['p2'], isTrue, reason: 'tiền đề');
        expect(_warnings(t), isEmpty);
        await _leaveSession(t);
        expect(_strip(t), isNull);
        await t.pump(const Duration(seconds: 9));
        await _frames(t);
        expect(_strip(t), isNull);
        expect(_told(messenger), isEmpty);
        await _finish(t);
      }, zalo.client);
    }, variant: ios);

    for (final fail in [false, true]) {
      testWidgets(
          'app thật: vote của Cường chưa lưu, quay ra danh sách buổi rồi "Đổi nhóm / thoát": dải '
          'vẫn dặn tới khi ${fail ? 'hỏng (báo ở màn vào nhóm)' : 'lưu xong'}, không nằm lại',
          (t) async {
        final zalo = _Zalo();
        await http.runWithClient(() async {
          useDevice(t, Device.iphone15);
          SharedPreferences.setMockInitialValues({'teamId': FakeTeam.teamId});
          final seed = await FakeTeam.create(t, settings: _bot);
          final repos = <_Repo>[];
          await t.pumpWidget(PickleballFundApp(
            auth: FakeAuth(),
            initialTeamId: FakeTeam.teamId,
            repositoryFor: (id) {
              final repo = _Repo(id, firestore: seed.db);
              repos.add(repo);
              return repo;
            },
          ));
          await _settle(t);
          Finder tab(String label) =>
              find.descendant(of: find.byType(NavigationBar), matching: find.text(label));
          await t.tap(tab('Buổi chơi'));
          await _frames(t);
          await t.tap(find.text('[B1] Tối thứ 5 sân Cầu Giấy').hitTestable());
          await _frames(t);
          await _settle(t);
          expect(find.byType(SessionDetailScreen), findsOneWidget, reason: 'tiền đề');
          final hold = await _syncSlow(t, zalo, repos.single);
          expect(_warnings(t), unorderedEquals([_votesWaiting, _savingVotes]), reason: 'tiền đề');

          await t.tap(find.byType(BackButton));
          await _frames(t);
          expect(_strip(t), _savingVotes);
          await t.tap(tab('Cài đặt'));
          await _frames(t);
          await t.scrollUntilVisible(find.text('Đổi nhóm / thoát'), 100,
              scrollable: verticalList());
          await t.tap(find.text('Đổi nhóm / thoát'));
          await _frames(t);
          await t.tap(find.text('Thoát'));
          await _frames(t);
          expect(find.byType(TeamGateScreen), findsOneWidget, reason: 'tiền đề: đã thoát nhóm');
          expect(_strip(t), _savingVotes,
              reason: 'thoát nhóm lúc vote của Cường còn chỉ trong bộ nhớ app: vẫn phải dặn');

          if (fail) repos.single.fails['p2'] = _unavailable;
          hold.complete();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], fail ? isFalse : isTrue);
          expect(_strip(t), isNull, reason: 'đã có kết quả mà dải nằm lại');
          if (fail) expect(find.text(_goneError), findsOneWidget);
          expect(t.takeException(), isNull);
          await _finish(t);
        }, zalo.client);
      }, variant: ios);
    }
  });

  group('hộp thoại có ô nhập của màn buổi chơi theo bàn phím ngay', () {
    // Hộp Gán đổi sang bố cục gọn (lề nhỏ, tiêu đề một dòng) khi bàn phím bật và
    // đổi lại khi bàn phím cất: nút Huỷ nhích theo lề mới ở khung đầu / cuối của
    // lần trượt (có từ trước, cố ý). Với hộp này chỉ kiểm nút không nằm dưới bàn
    // phím; các hộp khác còn không được nhích ngược chiều bàn phím.
    for (final d in [Device.se, Device.iphone15]) {
      for (final scale in [1.0, 1.35, 2.0]) {
        testWidgets(
            '${d.name} chữ x$scale, cả hai cỡ bàn phím: dải "đừng tắt app" hiện rồi mất lúc bàn '
            'phím đang mở thì hộp, ô nhập, nút không nhích quá 0,5pt ở khung nào; bàn phím trượt '
            'lên / xuống thì nút không nằm dưới bàn phím', (t) async {
          useDevice(t, d, textScale: scale);
          final team = await FakeTeam.create(t, settings: _webhook, extra: _pendingLong);
          final problems = <String>[];
          for (final (name, open) in _dialogs) {
            for (final kb in d == Device.se ? [260.0, 216.0] : [336.0, 291.0]) {
              final tag = '$name, bàn phím $kb';
              t.view.viewInsets = FakeViewPadding.zero;
              t.view.padding = FakeViewPadding(top: d.top * 3, bottom: d.bottom * 3);
              await t.pumpWidget(const SizedBox());
              await t.pumpWidget(team.app(const SessionDetailScreen(sessionId: 's1')));
              await team.settle(t);
              await t.pumpAndSettle();
              await open(t);
              expect(_dialog, findsOneWidget, reason: tag);
              if (!t.widget<EditableText>(_field).focusNode.hasFocus) {
                await t.tap(_field);
                await t.pump();
              }
              final (upUnder, upAgainst) = await _slide(t, d, 0, kb);
              await t.pumpAndSettle();
              final up = _rects(t);
              if (name != 'Gán' && !_caretInView(t)) {
                problems.add('$tag: con trỏ khuất sau hàng nút');
              }

              final note = SlowSaves.of(t.element(find.byType(SessionDetailScreen))).begin();
              final (beginStep, beginTotal) = await _track(t);
              await t.pumpAndSettle();
              expect(find.byType(SlowSaveStrip), findsOneWidget, reason: 'tiền đề: $tag');
              final withStrip = _rects(t);
              note.end();
              final (endStep, endTotal) = await _track(t);
              await t.pumpAndSettle();
              final after = _rects(t);
              FocusManager.instance.primaryFocus?.unfocus();
              final (downUnder, downAgainst) = await _slide(t, d, kb, 0);
              await t.pumpAndSettle();

              String pt(double v) => v.toStringAsFixed(1);
              if ([beginStep, beginTotal, endStep, endTotal].any((v) => v >= 0.5)) {
                problems.add('$tag: dải hiện / mất mà hộp nhích (từng khung / tổng) '
                    '${pt(beginStep)}/${pt(beginTotal)}, ${pt(endStep)}/${pt(endTotal)}pt');
              }
              if ('$withStrip' != '$up' || '$after' != '$up') {
                problems.add('$tag: có dải thì hộp nằm chỗ khác');
              }
              if (upUnder > 0 || downUnder > 0) {
                problems.add('$tag: nút nằm dưới bàn phím $upUnder / $downUnder khung');
              }
              if (name != 'Gán' && (upAgainst >= 0.5 || downAgainst >= 0.5)) {
                problems.add('$tag: nút nhích ngược chiều bàn phím ${pt(upAgainst)} / '
                    '${pt(downAgainst)}pt');
              }
              expect(t.takeException(), isNull, reason: tag);
              await t.tap(find.descendant(of: _dialog, matching: find.text('Huỷ')));
              await t.pumpAndSettle();
            }
          }
          await t.pumpWidget(const SizedBox());
          expect(problems, isEmpty);
        }, variant: ios);
      }
    }

    testWidgets(
        'iPhone 15: lần tích tên lúc sóng yếu còn chưa vào máy (dải dặn), mở "Gán", gõ tìm tên; '
        'lần tích vào máy (dải mất) lúc đang gõ: hộp Gán, ô tìm, nút Huỷ đứng yên', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, settings: _webhook, extra: _pendingLong);
      final (store, repo) = await _ownStore(t, team);
      await t.pumpWidget(_app(store, const SessionDetailScreen(sessionId: 's1')));
      await _settle(t);
      await t.pumpAndSettle();
      final cuong = find.descendant(
          of: find.ancestor(of: find.text('Cường'), matching: find.byType(ListTile)),
          matching: find.byType(Checkbox));
      await t.scrollUntilVisible(cuong, 120, scrollable: verticalList());
      await t.pumpAndSettle();
      // Sóng yếu: lần lưu xếp hàng, chưa ghi được gì vào bộ nhớ máy tới khi cổng mở.
      final gate = Completer<void>();
      repo.sendBatch = (batch) {
        final applied = gate.future.then((_) => batch.commit());
        return (applied: applied, acked: applied);
      };
      await t.tap(cuong);
      await _frames(t);
      await t.pump(const Duration(seconds: 8));
      await _frames(t);
      expect(_strip(t), savingSlowly, reason: 'tiền đề: lần tích chưa vào máy, dải dặn');

      await t.drag(verticalList(), const Offset(0, 3000));
      await _frames(t, count: 40);
      await t.tap(find.text('Gán'));
      await _frames(t);
      await t.tap(_field);
      await setKeyboard(t, Device.iphone15.keyboard);
      await _frames(t);
      await t.enterText(_field, 'an');
      await _frames(t);
      expect(find.byType(SlowSaveStrip), findsOneWidget, reason: 'tiền đề: dải sau bàn phím');
      final start = _rects(t);
      var worst = 0.0;
      var prev = start;
      gate.complete();
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 16));
        // Firestore giả ghi lần tích (chạy ngoài đồng hồ giả của test).
        if (i % 3 == 0) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        }
        final now = _rects(t);
        for (final k in now.keys) {
          worst = math.max(worst, (now[k]!.top - prev[k]!.top).abs());
          worst = math.max(worst, (now[k]!.top - start[k]!.top).abs());
        }
        prev = now;
      }
      expect(_strip(t), isNull, reason: 'tiền đề: lần tích đã vào máy, dải đã mất');
      expect(worst, lessThan(0.5), reason: 'hộp Gán giật dưới ngón tay đang gõ');
      expect((await team.session(t, 's1')).votes['p2'], isTrue);
      expect(t.takeException(), isNull);
      await setKeyboard(t, 0);
      await t.pumpWidget(const SizedBox());
    }, variant: ios);
  });
}
