// Màn Chi tiết buổi chơi trên iPhone: thao tác hiện ngay khi đang lưu (ở mọi
// lần mở màn, kể cả khi mất mạng), hỏi mã quản trị TRƯỚC khi mở hộp sửa, chỉ
// máy quản trị hỏi Zalo, hộp thoại không vỡ khi bàn phím lên hay chữ lớn, nút
// đủ lớn, và không dòng nào xê dịch dưới ngón tay khi đang bấm.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/sessions/session_detail_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

/// Nhóm có Zalo bot, app tự hỏi Zalo (không webhook).
const _bot = {'zaloBotToken': 'tok', 'zaloBotName': 'Bot Quỹ', 'zaloGroupId': 'g1'};

/// Nhóm có Zalo bot chạy webhook: app không tự hỏi Zalo (không có hẹn giờ chờ).
const _webhook = {..._bot, 'zaloWebhookEnabled': true, 'zaloWebhookUrl': 'https://hook.test'};

final _unavailable = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
const _offline = 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';

/// Rules của Firestore từ chối lệnh ghi (như máy chủ thật).
final _denied = FirebaseException(
    plugin: 'cloud_firestore',
    code: 'permission-denied',
    message: 'Missing or insufficient permissions.');
const _onDevice = 'Đã lưu trên máy, sẽ gửi lên khi có mạng';
const _plusAn = 'Thêm 1 Revive cho An';

/// Máy cao, mọi thứ nằm trong màn hình (so thứ tự trên dưới).
const _tall = Device('máy cao', Size(393, 1800), 59, 34, 336);

/// iPhone 15 Pro Max: máy rộng nhất.
const _proMax = Device('iPhone 15 Pro Max', Size(430, 932), 59, 34, 346);

/// Dòng trạng thái thẻ bot khi vote lấy từ Zalo chưa lưu xong (như "Tìm nhóm").
const _votesWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. '
    'App sẽ lưu tiếp khi có mạng (đừng tắt app).';

/// Mất mạng: lệnh ghi vào máy ngay, máy chủ không bao giờ nhận.
SentWrite _neverAcked(WriteBatch batch) {
  final applied = batch.commit();
  return (applied: applied, acked: applied.then((_) => Completer<void>().future));
}

/// Mất mạng như app thật trên Android: lệnh ghi vào máy ngay, máy chủ không
/// nhận, hàng đợi lưu chờ 1 giây mỗi lệnh rồi mới chạy việc sau
/// (TeamRepository.sendBatch). Bấm liền nhiều lần thì các lần sau vào máy chậm
/// dần, mỗi giây một lần (mạng yếu mà còn sóng: mỗi lần lưu còn đọc máy chủ vài
/// lượt, cũng vậy).
SentWrite _offlineOnePerSecond(WriteBatch batch) {
  final commit = batch.commit();
  final acked = commit.then((_) => Completer<void>().future);
  final applied = Future.any<void>([
    acked.then<void>((_) {}, onError: (Object _) {}),
    Future<void>.delayed(const Duration(seconds: 1)),
  ]);
  return (applied: applied, acked: acked);
}

/// Bắt chữ app đưa vào bảng chia sẻ của iOS ("Gửi tổng kết lên Zalo"...).
List<String> _captureShare(WidgetTester t) {
  final shared = <String>[];
  const channel = MethodChannel('dev.fluttercommunity.plus/share');
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
    shared.add('${(call.arguments as Map)['text']}');
    return 'dev.fluttercommunity.plus/share/dismissed';
  });
  addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
  return shared;
}

/// Một tin trong hộp thư Zalo do webhook ghi (máy quản trị xử lý).
Future<void> _inbox(WidgetTester t, FakeTeam team, String id, String fromId, String fromName,
        {String text = '1'}) =>
    t.runAsync(() => team.teamDoc.collection('zaloInbox').doc(id).set({
          'eventName': 'message.text.received',
          'messageId': id,
          'fromId': fromId,
          'fromName': fromName,
          'chatId': 'g1',
          'chatType': 'GROUP',
          'text': text,
          'date': Timestamp.now(),
          'sessionId': 's1',
        }));

/// Sửa buổi s1 của dữ liệu mẫu trước khi TeamStore đọc.
Future<void> Function(FakeFirebaseFirestore, DocumentReference<Map<String, dynamic>>) _s1(
        Map<String, dynamic> data) =>
    (db, team) => team.collection('sessions').doc('s1').update(data);

Map<String, dynamic> _pending(String name, {String zaloId = 'z-long', bool? vote = true}) =>
    ZaloPendingVote(zaloId: zaloId, name: name, text: '1', vote: vote, date: DateTime.now())
        .toMap();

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

/// Zalo giả: ghi lại mọi lệnh gọi và chữ bot đã gửi; getUpdates dài (15 s) chờ
/// như long polling thật, trừ khi có sẵn lô tin trong [polls].
class _FakeZalo {
  final calls = <String>[];
  final sent = <String>[];
  final polls = <Future<List<Map<String, dynamic>>>>[];

  /// Lô tin trả cho lần hỏi ngắn ("Đồng bộ ngay"), mỗi lần lấy một lô.
  final syncs = <List<Map<String, dynamic>>>[];

  /// Số lần hỏi dài kế tiếp bị rớt mạng (sóng yếu ở sân).
  int dropPolls = 0;

  /// Đặt thì sendMessage chờ tới khi hoàn thành (mạng chậm).
  Completer<void>? sendGate;

  http.Client client() => MockClient((req) async {
        final method = req.url.pathSegments.last;
        calls.add(method);
        final body = jsonDecode(req.body) as Map;
        if (method == 'getUpdates') {
          final timeout = (body['timeout'] as num).toInt();
          if (timeout > 3) {
            if (dropPolls > 0) {
              dropPolls--;
              throw http.ClientException('Connection closed before full header was received');
            }
            if (polls.isNotEmpty) return _ok(await polls.removeAt(0));
            await Future<void>.delayed(const Duration(seconds: 15));
          } else if (syncs.isNotEmpty) {
            return _ok(syncs.removeAt(0));
          }
          return _ok(const <Object>[]);
        }
        if (method == 'sendMessage') {
          sent.add('${body['text']}');
          final gate = sendGate;
          if (gate != null) await gate.future;
          return _ok({'message_id': 'm${calls.length}'});
        }
        return _ok(true);
      });

  static http.Response _ok(Object result) => http.Response(
      jsonEncode({'ok': true, 'result': result}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});
}

/// Kho dữ liệu thật trên Firestore giả, giữ lại / làm hỏng được từng lần lưu.
class _TestRepo extends TeamRepository {
  _TestRepo(super.teamId, {super.firestore}) {
    sendBatch = FakeTeam.fakeSend;
  }

  /// Đặt thì mỗi lần lưu buổi phải chờ tới khi hoàn thành (mạng chậm ở sân).
  Completer<void>? gate;

  /// Mỗi lần lưu buổi lấy một mục ở đầu danh sách và chờ nó (giữ riêng từng
  /// lần lưu).
  final holds = <Completer<void>>[];

  /// Lần lưu buổi kế tiếp ném lỗi này (mất mạng).
  Object? failSave;

  /// Lần ghi vài trường kế tiếp ném lỗi này.
  Object? failFields;

  /// Lần lưu giá mặc định kế tiếp ném lỗi này.
  Object? failDrinkPrice;

  /// Lưu giá mặc định / hồ sơ người chơi không bao giờ xong (mất mạng: máy chủ
  /// không xác nhận).
  bool hangDirectWrites = false;

  /// Máy chủ đã xoá buổi mà máy này chưa nhận tin (danh sách buổi trên máy vẫn
  /// còn): lần sửa buổi đọc bản mới nhất thì không thấy buổi, không ghi gì.
  bool sessionGoneOnServer = false;

  @override
  Future<Session?> editSessionFresh(String id, Session? Function(Session fresh) edit,
      {bool keepRemoteVotes = true, void Function()? onSent, bool serverOnly = false}) async {
    final g = gate;
    if (g != null) await g.future;
    if (holds.isNotEmpty) await holds.removeAt(0).future;
    final f = failSave;
    if (f != null) {
      failSave = null;
      throw f;
    }
    if (sessionGoneOnServer) return null;
    return super.editSessionFresh(id, edit,
        keepRemoteVotes: keepRemoteVotes, onSent: onSent, serverOnly: serverOnly);
  }

  @override
  Future<void> updateSessionFields(String id, Map<String, dynamic> data) {
    final f = failFields;
    if (f != null) {
      failFields = null;
      return Future.error(f);
    }
    return super.updateSessionFields(id, data);
  }

  @override
  Future<void> setDrinkPrice(DrinkType type, DateTime date, int price, {DateTime? replacing}) {
    final f = failDrinkPrice;
    if (f != null) {
      failDrinkPrice = null;
      return Future.error(f);
    }
    if (hangDirectWrites) return Completer<void>().future;
    return super.setDrinkPrice(type, date, price, replacing: replacing);
  }

  @override
  Future<void> updatePlayer(String id, Map<String, dynamic> data) {
    if (hangDirectWrites) return Completer<void>().future;
    return super.updatePlayer(id, data);
  }

  /// Đặt thì lệnh ghi vote (người thường ghi thẳng) phải chờ tới khi hoàn thành
  /// (sóng yếu), rồi máy chủ mới xét như rules thật, trên bản MỚI NHẤT: buổi
  /// không còn mở vote hay đã quá hạn vote thì từ chối.
  Completer<void>? voteGate;

  /// Lần ghi vote kế tiếp bị rules từ chối dù máy này thấy buổi còn mở vote
  /// (giờ máy chủ đã quá hạn, máy này chưa nhận bản buổi mới...).
  bool denyNextVote = false;

  @override
  Future<void> setVote(String sessionId, String playerId, bool vote, {int companions = 0}) async {
    final g = voteGate;
    if (g != null) {
      await g.future;
      final latest = Session.fromDoc(await sessions.doc(sessionId).get());
      if (latest.status != SessionStatus.voting || latest.voteExpired) throw _denied;
    }
    if (denyNextVote) {
      denyNextVote = false;
      throw _denied;
    }
    return super.setVote(sessionId, playerId, vote, companions: companions);
  }

  /// Mỗi lệnh ghi cài đặt (bot nhớ nhóm Zalo) lấy một mục ở đầu danh sách:
  /// vào máy ngay nhưng máy chủ chưa nhận tới khi mục đó hoàn thành (vừa lấy
  /// tin Zalo xong thì mất mạng).
  final settingsHolds = <Completer<void>>[];

  @override
  Future<void> updateSettings(Map<String, dynamic> data) {
    if (settingsHolds.isEmpty) return super.updateSettings(data);
    final hold = settingsHolds.removeAt(0);
    return super.updateSettings(data).then((_) => hold.future);
  }

  /// Đặt thì lệnh xoá buổi phải chờ tới khi hoàn thành (màn xoá qua hàng đợi
  /// lưu: [queueSessionDelete]).
  Completer<void>? deleteGate;

  @override
  SentWrite queueSessionDelete(String id) {
    final g = deleteGate;
    if (g == null) return super.queueSessionDelete(id);
    final sent = g.future.then((_) => super.queueSessionDelete(id));
    return (applied: sent.then((w) => w.applied), acked: sent.then((w) => w.acked));
  }
}

/// TeamStore thật trên dữ liệu mẫu của [team] nhưng lưu qua [_TestRepo].
Future<(TeamStore, _TestRepo)> _ownStore(WidgetTester t, FakeTeam team) async {
  final repo = _TestRepo(FakeTeam.teamId, firestore: team.db);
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
  return (store, repo);
}

/// Như FakeTeam.app nhưng với [store] tự dựng.
Widget _app(TeamStore store, Widget home) => TeamScope(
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

/// Màn trước (như danh sách buổi): nút mở màn chi tiết, để rời màn rồi mở lại.
Widget _host(String id) => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => SessionDetailScreen(sessionId: id))),
            child: const Text('Mở buổi'),
          ),
        ),
      ),
    );

Future<void> _open(WidgetTester t, FakeTeam team, {TeamStore? store, String id = 's1'}) async {
  final screen = SessionDetailScreen(sessionId: id);
  await t.pumpWidget(store == null ? team.app(screen) : _app(store, screen));
  await team.settle(t);
}

/// Mở màn chi tiết từ màn trước ([_host] đang hiện).
Future<void> _openFromHost(WidgetTester t, FakeTeam team) async {
  await t.tap(find.text('Mở buổi'));
  await _frames(t);
  await team.settle(t);
}

/// Cho Firestore giả, TeamStore và các hẹn giờ ngắn chạy xong.
Future<void> _settle(WidgetTester t, FakeTeam team, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Chạy vài khung hình (chuyển màn, mở hộp...) mà không chờ "yên": vạch "Đang
/// lưu" chạy mãi trong lúc còn lần lưu chưa xong.
Future<void> _frames(WidgetTester t, {int count = 20}) async {
  for (var i = 0; i < count; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Rời màn rồi cho đồng hồ giả chạy qua lần hỏi Zalo đang chờ.
Future<void> _leave(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(seconds: 16));
  }
}

/// Cuộn tới [f] cho tới khi nó nằm hẳn trong vùng nhìn thấy (bấm được).
Future<void> _reveal(WidgetTester t, Finder f, {double delta = 200}) async {
  await t.scrollUntilVisible(f, delta, scrollable: verticalList());
  await t.ensureVisible(f);
  await t.pumpAndSettle();
}

/// Cuộn từng chút tới khi [f] vừa hiện hết ở mép dưới, như người dùng vuốt
/// vừa đủ: những thẻ phía trên vẫn còn trên màn (khác [_reveal], kéo [f] lên
/// tận mép trên).
Future<void> _revealAtBottom(WidgetTester t, Finder f) async {
  final viewport = t.getRect(verticalList());
  final position = t.state<ScrollableState>(verticalList()).position;
  for (var i = 0; i < 200; i++) {
    if (f.evaluate().isNotEmpty && t.getRect(f).bottom <= viewport.bottom) break;
    position.jumpTo(math.min(position.pixels + 20, position.maxScrollExtent));
    await t.pump();
  }
  await t.pumpAndSettle();
}

/// Như [_reveal] nhưng không chờ "yên" (đang có lần lưu chờ).
Future<void> _scrollTo(WidgetTester t, Finder f, {double delta = 200}) async {
  await t.scrollUntilVisible(f, delta, scrollable: verticalList());
  await t.ensureVisible(f);
  await _frames(t);
}

/// Dòng tên người chơi ở tab Người đi (cả dòng là một ô tích).
Finder _tile(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(ListTile));

Finder _checkbox(String name) =>
    find.descendant(of: _tile(name), matching: find.byType(Checkbox));

bool _ticked(WidgetTester t, String name) => t.widget<Checkbox>(_checkbox(name)).value ?? false;

/// Chạm vào giữa [f] có trúng [f] không (hay trúng thứ đang đè lên nó).
bool _reachable(WidgetTester t, Finder f) {
  final hit = t.hitTestOnBinding(t.getCenter(f)).path.map((e) => e.target).toSet();
  return hit.contains(t.renderObject(f));
}

/// Chữ chỉ để giữ chỗ (không vẽ, xem _SteadyText của màn).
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

/// Chữ [text] đang thấy trên màn (bỏ các bản chữ ẩn chỉ dùng để giữ chỗ).
Finder _shown(String text) => find.byElementPredicate(
    (e) => e.widget is Text && (e.widget as Text).data == text && !_hidden(e));

Finder _shownContaining(String part) => find.byElementPredicate((e) =>
    e.widget is Text && ((e.widget as Text).data ?? '').contains(part) && !_hidden(e));

/// Câu trạng thái đang thấy ở dòng của [name] ("Đi", "Không đi"...).
String _status(WidgetTester t, String name) => find
    .descendant(of: _tile(name), matching: find.byType(Text))
    .evaluate()
    .where((e) => !_hidden(e))
    .map((e) => (e.widget as Text).data ?? '')
    .last;

Finder _button(String label) => find.ancestor(
    of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));

Finder _iconButton(String tooltip) =>
    find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(IconButton));

/// Nút người đính kèm trong dòng của [name].
Finder _companion(String name) => _iconButton('Người đính kèm của $name');

/// Số chai đang hiện giữa nút "−" và "+" của một loại nước.
int _qty(WidgetTester t, String plusTooltip) {
  final row = find.ancestor(of: find.byTooltip(plusTooltip), matching: find.byType(Row)).first;
  for (final w in t.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))) {
    final n = int.tryParse(w.data ?? '');
    if (n != null) return n;
  }
  return -1;
}

int _tabIndex(WidgetTester t) => t.widget<TabBar>(find.byType(TabBar)).controller!.index;

/// Mép trên của mọi dòng (ListTile) đang dựng, theo chữ ở tên dòng.
Map<String, double> _rowTops(WidgetTester t) => {
      for (final e in find.byType(ListTile).evaluate())
        if ((e.widget as ListTile).title case final Text title)
          title.data!: (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
    };

/// Mép trên của mọi thẻ đang dựng (tab Nước).
List<double> _cardTops(WidgetTester t) => [
      for (final e in find.byType(Card).evaluate())
        (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
    ];

Future<void> _menu(WidgetTester t, String item, {bool settle = true}) async {
  await t.tap(find.byType(PopupMenuButton<String>));
  settle ? await t.pumpAndSettle() : await _frames(t);
  await t.tap(find.text(item));
}

/// Xoá buổi qua menu (đã là quản trị) khi có thể còn lần lưu đang chờ.
Future<void> _deleteViaMenu(WidgetTester t) async {
  await _menu(t, 'Xoá buổi chơi', settle: false);
  await _frames(t);
  await t.tap(find.text('Xoá'));
  await _frames(t);
}

/// Gán tin chờ "Long Phạm" cho Phạm Hoàng Long rồi bấm quay lại danh sách buổi
/// ngay, lúc lần gán còn chờ lưu (vạch "Đang lưu" còn chạy).
Future<void> _assignThenLeave(WidgetTester t) async {
  await t.tap(find.text('Gán'));
  await t.pumpAndSettle();
  await t.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
  await _frames(t, count: 8);
  expect(find.text('Long Phạm'), findsNothing, reason: 'tin rời mục chờ gán ngay');
  await t.tap(find.byType(BackButton));
  await _frames(t);
  expect(find.byType(SessionDetailScreen), findsNothing);
  expect(find.text('Mở buổi'), findsOneWidget);
}

/// Chữ dòng phụ của dòng [tile] (các khối chữ nối lại theo thứ tự đang vẽ).
String _subtitleText(WidgetTester t, Finder tile) => t
    .widgetList<Text>(find.descendant(
        of: find.byWidget(t.widget<ListTile>(tile).subtitle!), matching: find.byType(Text)))
    .map((w) => w.data ?? '')
    .join();

/// Câu thông báo (SnackBar) đang hiện.
String _snackText(WidgetTester t) => t
    .widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)))
    .map((w) => w.data ?? '')
    .join(' ');

/// Bấm [open] khi máy chưa mở khoá quản trị: phải hỏi mã TRƯỚC, [after] (hộp
/// sửa, form, xác nhận...) chưa được hiện; huỷ thì cũng không hiện gì thêm.
Future<void> _expectPinFirst(WidgetTester t, Future<void> Function() open, Finder after) async {
  await open();
  await t.pumpAndSettle();
  expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
  expect(after, findsNothing);
  await t.tap(find.text('Huỷ'));
  await t.pumpAndSettle();
  expect(find.text('Mã bảo mật quản trị'), findsNothing);
  expect(after, findsNothing);
}

/// Ô đang nhập của hộp thoại đang mở.
EditableText _dialogField(WidgetTester t) => t.widget<EditableText>(
    find.descendant(of: find.byType(AlertDialog), matching: find.byType(EditableText)));

/// Con trỏ đang ở một nút / ô tích (không phải ô nhập, cũng không ở đâu cả).
bool _focusOnControl() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  var control = false;
  ctx.visitAncestorElements((a) {
    final w = a.widget;
    if (w is EditableText) return false;
    if (w is ButtonStyleButton || w is IconButton || w is Checkbox || w is ListTile) {
      control = true;
      return false;
    }
    return true;
  });
  return control;
}

/// Bề ngang chữ dài nhất của đoạn [p], đúng kiểu chữ và cỡ chữ đang vẽ.
double _widestWord(RenderParagraph p) {
  final span = p.text as TextSpan;
  var widest = 0.0;
  for (final w in span.toPlainText().split(RegExp(r'\s+'))) {
    if (w.isEmpty) continue;
    final painter = TextPainter(
        text: TextSpan(text: w, style: span.style),
        textDirection: TextDirection.ltr,
        textScaler: p.textScaler)
      ..layout();
    widest = math.max(widest, painter.width);
    painter.dispose();
  }
  return widest;
}

/// Mọi tên dòng (ListTile) đang dựng, và các chữ [also], không bị bóp hẹp hơn
/// chữ dài nhất của nó (chữ bị bẻ giữa từ, mỗi dòng một chữ). Trả về số chữ
/// đã kiểm.
int _expectTitlesFit(WidgetTester t, String where, {Iterable<String> also = const []}) {
  final paragraphs = <RenderParagraph>[
    for (final e in find.byType(ListTile).evaluate())
      if ((e.widget as ListTile).title case final Widget title)
        for (final r in find
            .descendant(
                of: find.byElementPredicate((x) => x == e),
                matching: find.descendant(of: find.byWidget(title), matching: find.byType(RichText)))
            .evaluate())
          r.renderObject! as RenderParagraph,
    for (final text in also)
      for (final e in _shown(text).evaluate())
        for (final r in find
            .descendant(of: find.byElementPredicate((x) => x == e), matching: find.byType(RichText))
            .evaluate())
          r.renderObject! as RenderParagraph,
  ];
  for (final p in paragraphs) {
    expect(p.constraints.maxWidth, greaterThanOrEqualTo(_widestWord(p) - 0.5),
        reason: '$where: "${p.text.toPlainText()}" bị bóp còn ${p.constraints.maxWidth}pt');
  }
  return paragraphs.length;
}

/// Cuộn hết danh sách đang hiện, kiểm [_expectTitlesFit] ở từng đoạn.
Future<void> _scrollAndCheckTitles(WidgetTester t, String where,
    {Iterable<String> also = const []}) async {
  final position = t.state<ScrollableState>(verticalList()).position;
  position.jumpTo(0);
  await t.pumpAndSettle();
  var checked = 0;
  while (true) {
    checked += _expectTitlesFit(t, where, also: also);
    if (position.pixels >= position.maxScrollExtent) break;
    position.jumpTo(math.min(position.pixels + 300, position.maxScrollExtent));
    await t.pumpAndSettle();
  }
  expect(checked, greaterThan(0), reason: where);
}

void main() {
  setUpAll(loadAppFonts);

  group('lưu: hiện ngay, báo đúng kết quả', () {
    testWidgets('quản trị tích tên: ô tích và số suất đổi ngay khi máy chủ chưa trả lời; '
        'vạch "Đang lưu" dưới thanh tab, tiêu đề không bị co', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      final title = find.text('[B1] Tối thứ 5 sân Cầu Giấy');
      final titleWidth = t.getSize(title).width;
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await _reveal(t, find.text('Cường'));
      repo.gate = Completer<void>();
      await t.tap(find.text('Cường'));
      await t.pump();

      expect(_ticked(t, 'Cường'), isTrue);
      expect(_status(t, 'Cường'), 'Đi');
      expect(find.text('Người đi (6)'), findsOneWidget);
      expect(store.sessions.firstWhere((s) => s.id == 's1').votes['p2'], isFalse,
          reason: 'máy chủ chưa lưu xong');
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.descendant(of: find.byType(AppBar), matching: find.byType(CircularProgressIndicator)),
          findsNothing);
      expect(t.getSize(title).width, titleWidth, reason: 'đang lưu không chiếm chỗ tiêu đề');

      repo.gate!.complete();
      repo.gate = null;
      await team.settle(t, rounds: 6);
      expect((await team.session(t, 's1')).votes['p2'], isTrue);
      expect(_ticked(t, 'Cường'), isTrue);
      expect(find.text('Người đi (6)'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }, variant: ios);

    testWidgets('tab Nước: bấm "+" là số đổi ngay, nút "−" bật ngay', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      final minus = _iconButton('Bớt 1 Revive của An');
      expect(t.widget<IconButton>(minus).onPressed, isNull);

      repo.gate = Completer<void>();
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      expect(_qty(t, _plusAn), 1);
      expect(t.widget<IconButton>(minus).onPressed, isNotNull);

      repo.gate!.complete();
      repo.gate = null;
      await team.settle(t, rounds: 6);
      expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 1);
    }, variant: ios);

    testWidgets('lưu hỏng: màn quay về dữ liệu thật và báo lỗi; không báo "Đã đánh dấu", '
        'không nhảy sang Tổng kết', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);

      repo.failSave = _unavailable;
      await t.tap(find.text('Dán kết quả từ Zalo'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Cường');
      await t.tap(find.text('Khớp tên'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(find.textContaining('Đã đánh dấu'), findsNothing);
      expect(find.text('Không lưu được: $_offline'), findsOneWidget);
      await _reveal(t, find.text('Cường'));
      expect(_ticked(t, 'Cường'), isFalse, reason: 'quay về dữ liệu thật');

      await _reveal(t, find.text('Chốt danh sách'), delta: -300);
      repo.failSave = _unavailable;
      await t.tap(find.text('Chốt danh sách'));
      await t.pumpAndSettle();
      await t.tap(find.text('Chốt'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(_tabIndex(t), 0, reason: 'chưa chốt được thì ở lại tab Người đi');
      expect(find.text('Không lưu được: $_offline'), findsOneWidget);
      expect((await team.session(t, 's1')).status, SessionStatus.voting);
    }, variant: ios);

    testWidgets('dán kết quả Zalo lưu được: mới báo "Đã đánh dấu"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Dán kết quả từ Zalo'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Cường');
      await t.tap(find.text('Khớp tên'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(find.text('Đã đánh dấu 1 người: Cường'), findsOneWidget);
      expect((await team.session(t, 's1')).votes['p2'], isTrue);
    }, variant: ios);

    testWidgets('chốt khi vượt giới hạn: hộp xác nhận nói số suất SAU khi cắt và tên người bị cắt; '
        'chốt xong mới sang Tổng kết', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: _s1({'maxPlayers': 4}));
      await _open(t, team);
      await t.tap(find.text('Chốt danh sách'));
      await t.pumpAndSettle();
      expect(find.text('Chốt danh sách 4 suất (3 người đi)?'), findsOneWidget);
      expect(find.textContaining('• Trần Đức Minh Khôi'), findsOneWidget);
      await t.tap(find.text('Chốt'));
      await _settle(t, team, rounds: 8);
      await t.pumpAndSettle();
      final s1 = await team.session(t, 's1');
      expect(s1.status, SessionStatus.closed);
      expect(s1.playerIds, ['p0', 'p1', 'p3']);
      expect(_tabIndex(t), 2);
    }, variant: ios);

    testWidgets('xoá buổi (quản trị): đóng màn ngay không chờ máy chủ, xoá xong báo, buổi biến mất',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await t.pumpWidget(_app(store, _host('s1')));
      await t.tap(find.text('Mở buổi'));
      await t.pumpAndSettle();
      await team.settle(t);
      await _menu(t, 'Xoá buổi chơi');
      await t.pumpAndSettle();
      repo.deleteGate = Completer<void>();
      await t.tap(find.text('Xoá'));
      await t.pumpAndSettle();
      expect(find.byType(SessionDetailScreen), findsNothing, reason: 'không đứng chờ máy chủ');
      expect(find.text('Mở buổi'), findsOneWidget);
      expect(store.sessions.any((s) => s.id == 's1'), isTrue, reason: 'máy chủ chưa xoá xong');

      repo.deleteGate!.complete();
      await _settle(t, team);
      expect(find.text('Đã xoá buổi chơi'), findsOneWidget);
      expect(store.sessions.any((s) => s.id == 's1'), isFalse);
    }, variant: ios);
  });

  group('lần sửa chưa lưu xong là của chung, không của một lần mở màn', () {
    testWidgets('mạng chậm: +3 Revive rồi quay ra mở lại khi chưa lưu xong → vẫn thấy 3 (không nhập '
        'lại thành 6); bấm thêm thì lưu đúng 4', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await t.pumpWidget(_app(store, _host('s1')));
      await _openFromHost(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();

      repo.gate = Completer<void>();
      for (var i = 0; i < 3; i++) {
        await t.tap(find.byTooltip(_plusAn));
        await t.pump();
      }
      expect(_qty(t, _plusAn), 3);

      await t.tap(find.byType(BackButton));
      await _frames(t);
      await _openFromHost(t, team);
      await t.tap(find.text('Nước'));
      await _frames(t);
      expect(_qty(t, _plusAn), 3, reason: 'mở lại vẫn thấy các lần chưa lưu xong');
      expect(find.byType(LinearProgressIndicator), findsOneWidget, reason: 'vẫn báo đang lưu');

      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      expect(_qty(t, _plusAn), 4);

      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 12);
      expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 4);
      expect(_qty(t, _plusAn), 4, reason: 'không cộng trùng khi lưu xong');
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }, variant: ios);

    testWidgets('mạng chậm: trong lúc còn lần lưu chờ, vote của máy khác vẫn hiện ngay (tên được '
        'tích, số người đi tăng)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      repo.gate = Completer<void>();
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      await t.tap(find.textContaining('Người đi ('));
      await _frames(t);

      // Máy khác: Đức vote đi.
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').update({
            'votes.p5': true,
            'voteTimes.p5': Timestamp.now(),
          }));
      await _settle(t, team);
      await _scrollTo(t, find.text('Đức'));
      expect(_ticked(t, 'Đức'), isTrue);
      expect(find.text('Người đi (6)'), findsOneWidget);
      expect(store.sessionView('s1')!.drinkQty('p0', 'd1'), 1, reason: 'lần sửa đang chờ vẫn hiện');

      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 10);
      final s1 = await team.session(t, 's1');
      expect(s1.votes['p5'], isTrue);
      expect(s1.drinkQty('p0', 'd1'), 1);
    }, variant: ios);

    testWidgets('một lần lưu hỏng chỉ bỏ đúng lần đó: lần khác đang chờ vẫn hiện, bấm tiếp tính đúng',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();

      final first = Completer<void>();
      final second = Completer<void>();
      repo.holds.addAll([first, second]);
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      expect(_qty(t, _plusAn), 2);

      // Lần đầu hỏng, lần hai vẫn đang chờ mạng.
      repo.failSave = _unavailable;
      first.complete();
      await _settle(t, team);
      expect(find.text('Không lưu được: $_offline'), findsOneWidget);
      expect(_qty(t, _plusAn), 1, reason: 'lần hai vẫn đang lưu, phải còn hiện');

      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      expect(_qty(t, _plusAn), 2);
      await _settle(t, team);
      second.complete();
      await _settle(t, team, rounds: 10);
      expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 2);
      expect(_qty(t, _plusAn), 2);
    }, variant: ios);

    testWidgets('buổi đã chốt, còn lần lưu chờ: tiền nước, tổng kết và số dư theo đúng số chai đang '
        'hiện', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store, id: 's0');
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      expect(_qty(t, _plusAn), 2);
      expect(_shown('-24.000đ'), findsOneWidget);

      repo.gate = Completer<void>();
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      expect(_qty(t, _plusAn), 3);
      expect(_shown('-36.000đ'), findsOneWidget, reason: 'tiền theo số chai đang hiện');
      expect(_shown('Tổng tiền nước: 51.000đ'), findsOneWidget);

      await t.tap(find.text('Tổng kết'));
      await _frames(t);
      final an = find.ancestor(of: find.text('An'), matching: find.byType(ListTile));
      expect(find.descendant(of: an, matching: find.text('-52.667đ')), findsOneWidget);
      expect(find.descendant(of: an, matching: find.textContaining('còn 447.333đ')), findsOneWidget);

      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 10);
      expect((await team.session(t, 's0')).drinkQty('p0', 'd1'), 3);
      expect(find.descendant(of: an, matching: find.text('-52.667đ')), findsOneWidget);
      expect(find.descendant(of: an, matching: find.textContaining('còn 447.333đ')), findsOneWidget);
    }, variant: ios);

    testWidgets('lưu hỏng sau khi đã rời màn: vẫn báo ở màn đang mở, nói rõ buổi nào', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await t.pumpWidget(_app(store, _host('s1')));
      await _openFromHost(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();

      repo.gate = Completer<void>();
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      await t.tap(find.byType(BackButton));
      await _frames(t);
      expect(find.text('Mở buổi'), findsOneWidget);

      repo.failSave = _unavailable;
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 8);
      expect(find.text('Không lưu được thay đổi của buổi "Tối thứ 5 sân Cầu Giấy": $_offline'),
          findsOneWidget);
      expect((await team.session(t, 's1')).drinkQty('p0', 'd1'), 0);
    }, variant: ios);

    testWidgets('xoá buổi khi còn lần lưu đang chờ: lần lưu ghi trước, xoá sau, buổi không bị ghi lại',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(_host('s1')));
      await _openFromHost(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();

      // Lệnh ghi đầu tiên đi qua hàng đợi lưu bị giữ (mạng rất yếu).
      final gate = Completer<void>();
      final send = team.repo.sendBatch;
      var held = false;
      team.repo.sendBatch = (batch) {
        if (held) return send(batch);
        held = true;
        final applied = gate.future.then((_) => send(batch).applied);
        return (applied: applied, acked: applied);
      };
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      await _settle(t, team);
      await _deleteViaMenu(t);
      await _settle(t, team);
      expect(find.byType(SessionDetailScreen), findsNothing);
      expect((await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get()))!.exists,
          isTrue, reason: 'xoá phải chờ lần lưu bấm trước');

      gate.complete();
      await _settle(t, team, rounds: 12);
      expect(find.text('Đã xoá buổi chơi'), findsOneWidget);
      await _settle(t, team, rounds: 6);
      final doc = await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get());
      expect(doc!.exists, isFalse, reason: 'lần lưu đã ghi trước khi xoá, không ghi lại buổi');
      expect(team.store.sessions.any((s) => s.id == 's1'), isFalse);
    }, variant: ios);

    testWidgets('mất mạng, còn lần lưu chưa gửi được: xoá buổi vẫn xoá ngay trên máy và báo "Đã xoá '
        'trên máy"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(_host('s1')));
      await _openFromHost(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();

      team.goOffline();
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      await _settle(t, team);
      await _deleteViaMenu(t);
      await _settle(t, team);
      expect(find.byType(SessionDetailScreen), findsNothing);
      expect(team.store.sessions.any((s) => s.id == 's1'), isFalse, reason: 'đã xoá trên máy');

      await t.pump(const Duration(seconds: 9));
      expect(find.text('Đã xoá trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      team.goOnline();
      await _settle(t, team);
      final doc = await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get());
      expect(doc!.exists, isFalse);
    }, variant: ios);

    testWidgets('vote Zalo về ngay sau khi buổi vừa bị xoá: ghi vào buổi đang mở mà người đó nhắn, '
        'không báo nhầm "đã chốt"', (t) async {
      final zalo = _FakeZalo();
      final first = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(first.future);
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, settings: _bot);
        await t.pumpWidget(team.app(_host('s1')));
        await _openFromHost(t, team);
        expect(zalo.calls, ['getUpdates']);

        await _menu(t, 'Xoá buổi chơi');
        await t.pumpAndSettle();
        await t.tap(find.text('Xoá'));
        await t.pumpAndSettle();
        await _settle(t, team);
        expect(team.store.sessions.any((s) => s.id == 's1'), isFalse);

        first.complete([_msg('z2', 'Cường', 'B2 1')]);
        await _settle(t, team, rounds: 12);
        expect((await team.session(t, 's2')).votes['p2'], isTrue);
        expect(zalo.sent.where((m) => m.contains('đã chốt danh sách')), isEmpty);
        await _leave(t);
      }, zalo.client);
    }, variant: ios);
  });

  group('mất mạng: không chờ mãi', () {
    testWidgets('tích tên: hiện ngay; sau 8 giây báo một lần "Đã lưu trên máy"; có mạng lại thì thôi '
        'báo đang lưu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await _reveal(t, find.text('Cường'));
      team.goOffline();
      await t.tap(find.text('Cường'));
      await t.pump();
      expect(_ticked(t, 'Cường'), isTrue);
      await _settle(t, team);
      expect((await team.session(t, 's1')).votes['p2'], isTrue, reason: 'đã vào bộ nhớ máy');
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      await t.pump(const Duration(seconds: 9));
      expect(find.text(_onDevice), findsOneWidget);
      // Thông báo tự tắt sau 4 giây.
      await _frames(t, count: 120);
      expect(find.text(_onDevice), findsNothing);

      // Bấm tiếp trong lúc vẫn mất mạng: không báo lại.
      await _scrollTo(t, find.text('Đức'));
      await t.tap(find.text('Đức'));
      await t.pump();
      await _settle(t, team);
      await t.pump(const Duration(seconds: 9));
      expect(find.text(_onDevice), findsNothing);
      expect(_ticked(t, 'Đức'), isTrue);

      team.goOnline();
      await _settle(t, team);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }, variant: ios);

    testWidgets('dán kết quả Zalo, chốt danh sách: sau 8 giây báo đã đánh dấu / sang Tổng kết, kèm '
        '"đã lưu trên máy"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      team.goOffline();
      await t.tap(find.text('Dán kết quả từ Zalo'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Cường');
      await t.tap(find.text('Khớp tên'));
      await _settle(t, team);
      expect(find.textContaining('Đã đánh dấu'), findsNothing, reason: 'chưa quá 8 giây');
      await t.pump(const Duration(seconds: 9));
      expect(find.text('Đã đánh dấu 1 người: Cường. $_onDevice'), findsOneWidget);

      await t.tap(find.text('Chốt danh sách'));
      await _frames(t);
      await t.tap(find.text('Chốt'));
      await _frames(t);
      await _settle(t, team);
      expect(_shown('Đã chốt danh sách'), findsOneWidget, reason: 'hiện ngay');
      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(_tabIndex(t), 2);

      team.goOnline();
      await _settle(t, team);
      expect((await team.session(t, 's1')).status, SessionStatus.closed);
    }, variant: ios);

    testWidgets('gán tin Zalo khi mất mạng: vote vào máy ngay (không chờ lệnh nhớ Zalo id), '
        'sau 8 giây báo sẽ gửi khi có mạng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      // Lệnh nhớ Zalo id của người chơi không bao giờ được máy chủ nhận.
      repo.hangDirectWrites = true;
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await _frames(t, count: 8);
      await _settle(t, team);
      // Tin rời mục chờ gán ngay, vote đã nằm trong bộ nhớ máy: tắt app lúc này
      // cũng không mất.
      expect(find.text('Long Phạm'), findsNothing);
      final s1 = await team.session(t, 's1');
      expect(s1.zaloPending, isEmpty);
      expect(s1.votes['p8'], isTrue);

      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(find.text('Đã gán "Long Phạm" cho Phạm Hoàng Long trên máy, sẽ gửi lên khi có mạng'),
          findsOneWidget);
      expect(find.byType(ButtonSpinner), findsNothing);
    }, variant: ios);
  });

  group('hỏi mã quản trị trước khi mở hộp sửa', () {
    testWidgets('người thường: Dán kết quả, Chốt, Nhập / sửa, Khách, Sửa thông tin, Xoá, giá nước '
        'đều hỏi mã TRƯỚC; huỷ thì không ghi gì', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await _open(t, team);
      await _expectPinFirst(
          t, () => t.tap(find.text('Dán kết quả từ Zalo')), find.text('Nhập kết quả vote từ Zalo'));
      await _expectPinFirst(
          t, () => t.tap(find.text('Chốt danh sách')), find.textContaining('Chốt danh sách 5 suất'));
      await _expectPinFirst(t, () => t.tap(find.text('Nhập / sửa')), find.byType(SessionFormScreen));
      await _reveal(t, find.text('Khách (ngoài danh sách)'));
      await _expectPinFirst(
          t, () => t.tap(find.text('Khách (ngoài danh sách)')), find.text('Số khách'));
      await _expectPinFirst(
          t, () => _menu(t, 'Sửa thông tin / tiền sân / ảnh'), find.byType(SessionFormScreen));
      await _expectPinFirst(t, () => _menu(t, 'Xoá buổi chơi'), find.text('Xoá buổi chơi này?'));
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      await _expectPinFirst(
          t, () => t.tap(find.textContaining('Revive: ')), find.text('Giá Revive buổi này'));

      await team.settle(t);
      final s1 = await team.session(t, 's1');
      expect(s1.status, SessionStatus.voting);
      expect(s1.guestCount, 0);
      expect(s1.drinkPrices, isEmpty);
      expect(team.store.sessions.any((s) => s.id == 's1'), isTrue);
    }, variant: ios);

    testWidgets('người thường mở lại vote buổi đã chốt: hỏi mã trước; mã đúng mới tới bước dời hạn vote',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await _open(t, team, id: 's0');
      await _expectPinFirst(t, () => _menu(t, 'Mở lại vote'), find.text('Hạn vote đã qua'));

      await _menu(t, 'Mở lại vote');
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Hạn vote đã qua'), findsOneWidget);
      await t.tap(find.text('Dời hạn vote'));
      await t.pumpAndSettle();
      expect(find.byType(SessionFormScreen), findsOneWidget);
    }, variant: ios);

    testWidgets('người thường bấm Gửi vote qua bot / Đồng bộ ngay / Gán / bỏ qua tin: hỏi mã trước, '
        'chưa gọi Zalo, chưa ghi gì', (t) async {
      final zalo = _FakeZalo();
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t,
            admin: false, settings: _bot, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
        await _open(t, team);
        await _expectPinFirst(t, () => t.tap(find.text('Gửi vote qua bot')), find.byType(SnackBar));
        await _expectPinFirst(t, () => t.tap(find.text('Đồng bộ ngay')), find.byType(SnackBar));
        await _expectPinFirst(t, () => t.tap(find.text('Gán')), find.text('"Long Phạm" là ai?'));
        await _expectPinFirst(
            t, () => t.tap(find.byTooltip('Bỏ qua tin này')), find.byType(SnackBar));
        expect(zalo.calls, isEmpty);
        expect((await team.session(t, 's1')).zaloPending, hasLength(1));
        expect(find.text('Long Phạm'), findsOneWidget);
      }, zalo.client);
    }, variant: ios);
  });

  group('Zalo', () {
    testWidgets('máy người thường không hỏi Zalo (lấy tin về mà không ghi được là mất vote); '
        'mở khoá quản trị là bắt đầu hỏi', (t) async {
      final zalo = _FakeZalo();
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, admin: false, settings: _bot);
        await _open(t, team);
        await t.pump(const Duration(seconds: 2));
        expect(zalo.calls, isEmpty);
        expect(find.text('Vote Zalo do máy quản trị xử lý.'), findsOneWidget);

        team.auth.setAdmin(true);
        await team.settle(t);
        await t.pump();
        expect(zalo.calls, contains('getUpdates'));
        expect(find.text('Đang chờ vote từ Zalo...'), findsOneWidget);
        await _leave(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets('vote Zalo về đúng lúc vừa rời màn: vẫn được ghi', (t) async {
      final zalo = _FakeZalo();
      final first = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(first.future);
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, settings: _bot);
        await _open(t, team);
        expect(zalo.calls, ['getUpdates']);

        await t.pumpWidget(team.app(const Scaffold(body: Text('Trang khác'))));
        first.complete([_msg('z2', 'Cường', '1')]);
        await _settle(t, team, rounds: 10);
        expect((await team.session(t, 's1')).votes['p2'], isTrue);
        await _leave(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets('sang tab Nước khi đang hỏi Zalo: vẫn hỏi tiếp; quay lại vẫn thấy dòng "Đã nhận vote"',
        (t) async {
      final zalo = _FakeZalo();
      final first = Completer<List<Map<String, dynamic>>>();
      zalo.polls.add(first.future);
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, settings: _bot);
        await _open(t, team);
        expect(zalo.calls, ['getUpdates']);

        await t.tap(find.text('Nước'));
        await t.pumpAndSettle();
        first.complete([_msg('z2', 'Cường', '1')]);
        await _settle(t, team, rounds: 10);
        expect((await team.session(t, 's1')).votes['p2'], isTrue);
        expect(zalo.calls.where((c) => c == 'getUpdates'), hasLength(2),
            reason: 'đang ở tab Nước vẫn hỏi Zalo tiếp');

        await t.tap(find.textContaining('Người đi ('));
        await t.pumpAndSettle();
        expect(find.textContaining('Đã nhận vote: Cường'), findsOneWidget);
        expect(zalo.calls.where((c) => c == 'getUpdates'), hasLength(2),
            reason: 'không mở thêm vòng hỏi thứ hai');
        await _leave(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets('vote Zalo về trong nền: chỉ cập nhật dòng trạng thái, không bật thông báo; '
        'bấm Đồng bộ ngay thì có thông báo', (t) async {
      final zalo = _FakeZalo()..polls.add(Future.value([_msg('z2', 'Cường', '1')]));
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, settings: _bot);
        await _open(t, team);
        await _settle(t, team, rounds: 10);
        expect(find.textContaining('Đã nhận vote: Cường'), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect((await team.session(t, 's1')).votes['p2'], isTrue);

        await t.tap(find.text('Đồng bộ ngay'));
        await _settle(t, team);
        expect(find.text('Không có tin mới từ Zalo'), findsOneWidget);
        await _leave(t);
      }, zalo.client);
    }, variant: ios);

    testWidgets('gửi vote qua bot: vòng quay ở đúng nút; tin đã lên nhóm mà chưa lưu được mã tin '
        'thì nói đúng như vậy (bấm lại là nhóm nhận tin trùng)', (t) async {
      final zalo = _FakeZalo();
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, settings: _webhook);
        final (store, repo) = await _ownStore(t, team);
        await _open(t, team, store: store);
        zalo.sendGate = Completer<void>();
        repo.failFields = _unavailable;
        await t.tap(find.text('Gửi vote qua bot'));
        await t.pump();
        expect(find.descendant(of: _button('Gửi vote qua bot'), matching: find.byType(ButtonSpinner)),
            findsOneWidget);
        expect(t.widget<ButtonStyleButton>(_button('Đồng bộ ngay')).onPressed, isNull);

        zalo.sendGate!.complete();
        await _settle(t, team);
        expect(zalo.calls.where((c) => c == 'sendMessage'), hasLength(1));
        expect(find.text('Đã gửi lên nhóm nhưng chưa lưu được mã tin vote: $_offline'), findsOneWidget);
        expect(find.byType(ButtonSpinner), findsNothing);
      }, zalo.client);
    }, variant: ios);

    testWidgets('chọn người cho tin Zalo: tên gần giống lên đầu, còn lại theo vần, có ô tìm '
        'không dấu, dòng cao ≥ 48, có nút Huỷ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      await _open(t, team);
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);
      double y(String name) => t.getTopLeft(inDialog(find.text(name))).dy;
      expect(inDialog(find.text('Gần giống tên Zalo')), findsOneWidget);
      expect(y('Phạm Hoàng Long'), lessThan(y('An')));
      expect(y('An'), lessThan(y('Ánh')));
      expect(y('Ánh'), lessThan(y('Bình')));
      expect(y('Bình'), lessThan(y('Cường')));
      expect(y('Cường'), lessThan(y('Đức')));
      final row = find.ancestor(of: inDialog(find.text('Bình')), matching: find.byType(ListTile));
      expect(t.getSize(row).height, greaterThanOrEqualTo(48));

      await t.enterText(inDialog(find.byType(TextField)), 'cuong');
      await t.pump();
      expect(inDialog(find.byType(ListTile)), findsOneWidget);
      expect(inDialog(find.text('Cường')), findsOneWidget);

      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect((await team.session(t, 's1')).zaloPending, hasLength(1));
    }, variant: ios);

    for (final (device, scale) in [
      (Device.se, 1.35),
      (Device.se, 2.0),
      (Device.se, 2.35),
      (Device.iphone15, 2.0),
    ]) {
      testWidgets('chọn người cho tin Zalo, ${device.name} chữ x$scale, bàn phím ô Tìm tên đang mở: '
          'không tràn, thấy trọn ít nhất một tên để chọn và nút Huỷ', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t,
            settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
        await _open(t, team);
        await _reveal(t, find.text('Gán'), delta: 150);
        await t.tap(find.text('Gán'));
        await t.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        await t.tap(find.descendant(of: dialog, matching: find.byType(TextField)));
        await setKeyboard(t, device.keyboard);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final keyboardTop = device.size.height - device.keyboard;
        expect(t.getRect(find.text('Huỷ')).bottom, lessThanOrEqualTo(keyboardTop));
        Iterable<Rect> fullRows() => find
            .descendant(of: dialog, matching: find.byType(ListTile))
            .evaluate()
            .map((e) => (e.renderObject! as RenderBox).localToGlobal(Offset.zero) &
                (e.renderObject! as RenderBox).size)
            .where((r) => r.top >= 0 && r.bottom <= keyboardTop);
        expect(fullRows(), isNotEmpty, reason: 'chưa gõ gì');

        await t.enterText(find.descendant(of: dialog, matching: find.byType(TextField)), 'an');
        await t.pumpAndSettle();
        expect(fullRows(), isNotEmpty, reason: 'đang gõ tìm');
        await setKeyboard(t, 0);
      }, variant: ios);
    }

    testWidgets('gán tin Zalo hỏng lúc lệnh nhớ Zalo id còn chờ mạng: báo không gán được ngay, '
        'không báo "đã gán trên máy", tin vẫn chờ gán', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      // Lệnh nhớ Zalo id không bao giờ được máy chủ nhận; lần gán bị từ chối.
      repo.hangDirectWrites = true;
      repo.failSave = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await _frames(t, count: 8);
      await _settle(t, team);
      expect(find.textContaining('Không gán được'), findsOneWidget);
      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(find.textContaining('trên máy'), findsNothing);
      expect(find.text('Long Phạm'), findsOneWidget, reason: 'tin vẫn chờ gán');
      expect((await team.session(t, 's1')).zaloPending, hasLength(1));
    }, variant: ios);

    testWidgets('gán tin Zalo: tin rời mục chờ gán ngay, người đó được tích; lưu xong báo đã gán',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      repo.gate = Completer<void>();
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await t.pump(const Duration(milliseconds: 400));
      await team.settle(t);
      // Mạng chậm, chưa lưu xong mà màn đã hiện kết quả như mọi lần sửa khác:
      // không còn nút Gán để bấm lần hai.
      expect(find.text('Long Phạm'), findsNothing);
      expect(store.sessionView('s1')!.votes['p8'], isTrue);
      expect(store.isSavingSession('s1'), isTrue);
      expect((await team.session(t, 's1')).zaloPending, hasLength(1), reason: 'chưa ghi');

      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team);
      expect(find.text('Đã gán "Long Phạm" cho Phạm Hoàng Long'), findsOneWidget);
      final s1 = await team.session(t, 's1');
      expect(s1.zaloPending, isEmpty);
      expect(s1.votes['p8'], isTrue);
    }, variant: ios);

    testWidgets('nút bỏ qua tin Zalo có nhãn, cách nút Gán, bỏ nhầm thì Hoàn tác được', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook,
          extra: _s1({
            'zaloPending': [_pending('Long Phạm'), _pending('Tèo', zaloId: 'z-teo', vote: null)],
          }));
      await _open(t, team);
      final x = find.byTooltip('Bỏ qua tin này');
      expect(x, findsNWidgets(2));
      expect(t.getRect(x.first).left - t.getRect(_button('Gán').first).right,
          greaterThanOrEqualTo(8));

      await t.tap(x.first);
      await _settle(t, team);
      expect((await team.session(t, 's1')).zaloPending.map((p) => p.name), ['Tèo']);
      expect(find.text('Đã bỏ qua tin của Long Phạm'), findsOneWidget);

      await t.tap(find.text('Hoàn tác'));
      await _settle(t, team);
      expect((await team.session(t, 's1')).zaloPending.map((p) => p.name), ['Long Phạm', 'Tèo']);
      expect(find.text('Long Phạm'), findsOneWidget);
    }, variant: ios);

    testWidgets('thông báo "Hoàn tác" sau khi bỏ qua tin: có nút đóng, tự tắt sau vài giây (không che '
        'mãi dòng cuối, không theo sang màn trước)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      await t.pumpWidget(team.app(_host('s1')));
      await _openFromHost(t, team);
      await t.tap(find.byTooltip('Bỏ qua tin này'));
      await _settle(t, team);
      final snack = find.byType(SnackBar);
      expect(find.text('Đã bỏ qua tin của Long Phạm'), findsOneWidget);
      expect(find.descendant(of: snack, matching: find.text('Hoàn tác')), findsOneWidget);
      expect(find.descendant(of: snack, matching: find.byType(IconButton)), findsOneWidget,
          reason: 'nút đóng');

      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 7));
      await t.pumpAndSettle();
      expect(find.text('Đã bỏ qua tin của Long Phạm'), findsNothing);
    }, variant: ios);
  });

  group('người đính kèm, chạm và bố cục', () {
    testWidgets('nút người đính kèm nằm trong dòng, bên trái ô tích, có số đếm; hộp −/+ chỉ lưu khi '
        'bấm Xong (Huỷ thì thôi), lưu đúng số trong hộp; chạm lệch quanh nút không bỏ tích; chỗ '
        'trống của dòng chưa tích là tích', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await _reveal(t, find.text('Bình'));
      final binh = _companion('Bình');
      expect(binh, findsOneWidget);
      final row = t.getRect(_tile('Bình'));
      final box = t.getRect(_checkbox('Bình'));
      final btn = t.getRect(binh);
      expect(row.contains(btn.center), isTrue, reason: 'trong dòng, không chèn hàng mới');
      expect(btn.right, lessThanOrEqualTo(box.left), reason: 'không đè ô tích');
      expect((btn.center.dy - box.center.dy).abs(), lessThan(1));
      expect(btn.width, greaterThanOrEqualTo(48));
      expect(btn.height, greaterThanOrEqualTo(48));
      expect(find.descendant(of: binh, matching: find.text('1')), findsOneWidget);

      // Người chưa tích: chưa có nút; chạm vào chỗ đó (chỗ trống của dòng) là tích.
      await _reveal(t, find.text('Cường'));
      expect(_companion('Cường'), findsNothing);
      await t.tapAt(Offset(btn.center.dx, t.getCenter(_tile('Cường')).dy));
      await _settle(t, team);
      expect(_ticked(t, 'Cường'), isTrue);
      expect(_companion('Cường'), findsOneWidget);

      // Chạm lệch lên sát mép trên của dòng (ngoài nút 48pt): vẫn là nút, không bỏ tích.
      // (Cả dòng phải nằm trong màn: mép trên khuất dưới thanh tab thì chạm vào thanh tab.)
      await _reveal(t, _tile('Bình'), delta: -200);
      await t.tapAt(Offset(t.getCenter(binh).dx, t.getRect(_tile('Bình')).top + 3));
      await t.pumpAndSettle();
      expect(find.textContaining('Đi cùng Bình.'), findsOneWidget, reason: 'hộp của Bình đã mở');
      final dialog = find.byType(AlertDialog);
      await t.tap(_iconButton('Thêm 1 người đính kèm'));
      await t.pump();
      expect(find.descendant(of: dialog, matching: find.text('2')), findsOneWidget);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(_ticked(t, 'Bình'), isTrue);
      expect(store.sessionView('s1')!.companionsOf('p1'), 1, reason: 'Huỷ thì không lưu');

      // Mạng chậm: Xong là hiện ngay; lưu đúng số trong hộp (3).
      repo.gate = Completer<void>();
      await t.tap(binh);
      await t.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await t.tap(_iconButton('Thêm 1 người đính kèm'));
        await t.pump();
      }
      await t.tap(find.text('Xong'));
      await _frames(t);
      expect(_status(t, 'Bình'), 'Đi · kèm 3 người');
      expect(find.descendant(of: binh, matching: find.text('3')), findsOneWidget);
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 8);
      expect((await team.session(t, 's1')).companions['p1'], 3);

      // 0 người đính kèm: nút "−" trong hộp tắt, các nút đủ lớn.
      await _reveal(t, find.text('An'), delta: -200);
      await t.tap(_companion('An'));
      await t.pumpAndSettle();
      final minus = _iconButton('Bớt 1 người đính kèm');
      expect(t.widget<IconButton>(minus).onPressed, isNull);
      for (final b in [minus, _iconButton('Thêm 1 người đính kèm')]) {
        expect(t.getSize(b).width, greaterThanOrEqualTo(48));
        expect(t.getSize(b).height, greaterThanOrEqualTo(48));
      }
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
    }, variant: ios);

    testWidgets('VoiceOver: mỗi dòng tên là một ô tích (đọc được đã tích hay chưa), nút người đính kèm '
        'được đọc và bấm riêng', (t) async {
      useDevice(t, Device.iphone15);
      final handle = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await _reveal(t, find.text('Cường'));
      expect(t.getSemantics(_tile('Bình')),
          isSemantics(hasCheckedState: true, isChecked: true, hasTapAction: true, isButton: false));
      expect(t.getSemantics(_tile('Cường')),
          isSemantics(hasCheckedState: true, isChecked: false, hasTapAction: true));
      final button = t.getSemantics(_companion('Bình'));
      expect(button,
          isSemantics(isButton: true, hasTapAction: true, tooltip: 'Người đính kèm của Bình'));
      expect(button.id, isNot(t.getSemantics(_tile('Bình')).id), reason: 'nút riêng, không gộp vào dòng');
      handle.dispose();
    }, variant: ios);

    testWidgets('người thường thêm người đính kèm: hộp chỉ cho tới số chỗ còn lại, Xong là ghi vote',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await _open(t, team);
      await _reveal(t, find.text('Bình'));
      await t.tap(_companion('Bình'));
      await t.pumpAndSettle();
      // Giới hạn 8, đang 5 suất (Bình kèm 1): Bình kèm được tối đa 4.
      expect(find.text('Buổi còn chỗ cho tối đa 4 người đính kèm.'), findsOneWidget);
      final plus = _iconButton('Thêm 1 người đính kèm');
      for (var i = 0; i < 3; i++) {
        await t.tap(plus);
        await t.pump();
      }
      expect(t.widget<IconButton>(plus).onPressed, isNull, reason: 'hết chỗ');
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('4')), findsOneWidget);
      await t.tap(find.text('Xong'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect((await team.session(t, 's1')).companions['p1'], 4);
      expect(_status(t, 'Bình'), 'Đi · kèm 4 người');
    }, variant: ios);

    for (final (device, scale) in [
      (Device.se, 1.0),
      (Device.se, 1.35),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.iphone15, 1.35),
    ]) {
      testWidgets('${device.name} chữ x$scale: tích liền nhiều tên (tới quá giới hạn), bỏ tích, thêm '
          'người đính kèm: không dòng nào xê dịch', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team);

        Future<void> tapAndCheck(Finder target, String what, {double delta = 200}) async {
          // Vuốt vừa đủ thấy dòng cần bấm: các thẻ phía trên (đổi chữ theo số
          // người) còn ngay trên đó, chúng cao lên là dòng đang bấm xê dịch.
          delta > 0 ? await _revealAtBottom(t, target) : await _reveal(t, target, delta: delta);
          final before = _rowTops(t);
          await t.tap(target);
          await t.pump();
          expect(_rowTops(t), before, reason: 'ngay sau khi $what');
          await _settle(t, team);
          await t.pumpAndSettle();
          expect(_rowTops(t), before, reason: 'lưu xong $what');
        }

        // 5 suất, giới hạn 8: tích thêm 5 người là vượt 2 suất.
        for (final name in ['Ánh', 'Cường', 'Đức', '🌸 Lan', 'Phạm Hoàng Long']) {
          await tapAndCheck(_checkbox(name), 'tích $name');
          expect(_ticked(t, name), isTrue);
        }
        await tapAndCheck(_checkbox('An'), 'bỏ tích An', delta: -200);
        expect(_ticked(t, 'An'), isFalse);
        await tapAndCheck(find.text('An'), 'tích lại An bằng tên', delta: -200);
        expect(_ticked(t, 'An'), isTrue);

        // Thêm người đính kèm qua hộp: dòng phụ đổi chữ mà không cao lên.
        await _reveal(t, _companion('Cường'));
        final before = _rowTops(t);
        await t.tap(_companion('Cường'));
        await t.pumpAndSettle();
        await t.tap(_iconButton('Thêm 1 người đính kèm'));
        await t.pump();
        await t.tap(find.text('Xong'));
        await t.pump();
        expect(_rowTops(t), before, reason: 'ngay sau khi thêm người đính kèm');
        await _settle(t, team);
        await t.pumpAndSettle();
        expect(_rowTops(t), before);
        expect(_status(t, 'Cường'), 'Đi · kèm 1 người');

        final s1 = await team.session(t, 's1');
        expect(s1.seatsTaken, 11);
        expect(s1.companions['p2'], 1);
        // Các dòng đổi chữ phía trên danh sách tên (không dòng nào xê dịch ở trên).
        await t.scrollUntilVisible(_shownContaining('Vượt giới hạn 3 suất'), -300,
            scrollable: verticalList());
        await t.scrollUntilVisible(_shown('11/8 suất · đủ người'), -300,
            scrollable: verticalList());
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('iPhone SE chữ x1.65: tích người làm buổi đủ người khi thẻ trạng thái còn trên màn: '
        'chữ "· đủ người" hiện ra không làm thẻ cao lên, không dòng nào xê dịch', (t) async {
      useDevice(t, Device.se, textScale: 1.65);
      // Chưa nhập tiền sân (thường gặp lúc đang vote): thẻ tiền sân ngắn, thẻ
      // trạng thái còn ngay trên các tên đầu danh sách.
      final team = await FakeTeam.create(t, extra: _s1({'maxPlayers': 6, 'courtFee': 0}));
      await _open(t, team);
      await _revealAtBottom(t, _checkbox('Ánh'));
      final card = find.ancestor(of: find.text('Đang vote'), matching: find.byType(Card));
      expect(card, findsOneWidget, reason: 'thẻ trạng thái vẫn đang dựng ngay trên danh sách');
      final cardHeight = t.getSize(card).height;
      final before = _rowTops(t);
      await t.tap(_checkbox('Ánh'));
      await t.pump();
      expect(_shown('6/6 suất · đủ người'), findsOneWidget);
      expect(t.getSize(card).height, cardHeight);
      expect(_rowTops(t), before);
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(_rowTops(t), before);
    }, variant: ios);

    for (final (device, scale, name) in [
      (Device.se, 1.0, 'An'),
      (Device.se, 1.35, 'An'),
      (Device.iphone15, 1.0, 'An'),
      (Device.iphone15, 1.35, 'An'),
      // Tên dài, chữ AX3: số tiền hiện ra không được bóp tên xuống thêm dòng.
      (Device.se, 2.35, 'Nguyễn Thị Phương Thảo'),
    ]) {
      testWidgets('${device.name} chữ x$scale: tab Nước, chai đầu tiên của buổi ($name) không làm thẻ '
          'nào xê dịch; bấm "+" hai lần liền ghi đúng 2 chai', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team);
        await t.tap(find.text('Nước'));
        await t.pumpAndSettle();
        expect(_shown('Tổng tiền nước: 0đ'), findsOneWidget, reason: 'luôn hiện, kể cả 0đ');
        final plus = _iconButton('Thêm 1 Nước suối cho $name');
        await _reveal(t, plus);
        final before = _cardTops(t);
        final target = t.getCenter(plus);
        await t.tapAt(target);
        await t.pump(const Duration(milliseconds: 200));
        expect(_cardTops(t), before);
        expect(t.getCenter(plus), target);
        await t.tapAt(target);
        await _settle(t, team);
        await t.pumpAndSettle();
        expect(_cardTops(t), before);
        final pid = name == 'An' ? 'p0' : 'p3';
        expect((await team.session(t, 's1')).drinks[pid], {'d2': 2});
        expect(_shown('-16.000đ'), findsOneWidget);
        await t.scrollUntilVisible(_shown('Tổng tiền nước: 16.000đ'), -300,
            scrollable: verticalList());
      }, variant: ios);
    }

    testWidgets('bỏ tích người đã tạm ngưng: dòng vẫn còn tới khi rời màn, các dòng dưới không nhảy '
        'lên', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          extra: _s1({'votes.p7': true, 'voteTimes.p7': Timestamp.now()}));
      await _open(t, team);
      const name = 'Lê Văn Tám · đã tạm ngưng';
      await _reveal(t, find.text(name));
      expect(_ticked(t, name), isTrue);
      final before = _rowTops(t);
      await t.tap(_checkbox(name));
      await t.pump();
      expect(_ticked(t, name), isFalse);
      expect(_rowTops(t), before);
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(_rowTops(t), before);
      expect((await team.session(t, 's1')).votes['p7'], isFalse);
    }, variant: ios);

    testWidgets('tab Nước: bớt chai cuối của người không còn đi, thẻ vẫn ở đó, các thẻ dưới không nhảy '
        'lên', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          extra: _s1({
            'drinks': {
              'p2': {'d1': 1},
              'p5': {'d1': 1},
            },
            'drinkPrices': {'d1': 12000},
          }));
      await _open(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      final minus = _iconButton('Bớt 1 Revive của Cường');
      await _reveal(t, minus);
      final before = _cardTops(t);
      await t.tap(minus);
      await t.pump();
      expect(_qty(t, 'Thêm 1 Revive cho Cường'), 0, reason: 'thẻ vẫn còn');
      expect(_cardTops(t), before);
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(_cardTops(t), before);
      expect((await team.session(t, 's1')).drinks.containsKey('p2'), isFalse);
    }, variant: ios);

    testWidgets('chữ lớn trên iPhone SE (hết hạn vote, đủ 16/16): thẻ trạng thái, hàng tiền sân, '
        'nút người đính kèm không tràn', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t,
          admin: false,
          extra: _s1({
            'voteDeadline': Timestamp.fromDate(DateTime.now().subtract(const Duration(hours: 1))),
            'maxPlayers': 16,
            'votes': {
              for (final i in [0, 1, 3, 4, 5, 6, 8, 9]) 'p$i': true,
              'p2': false,
            },
            'companions': {'p0': 3, 'p1': 1, 'p3': 2, 'p4': 2},
          }));
      await _open(t, team);
      expect(find.text('Hết hạn vote (sẽ tự chốt)'), findsOneWidget);
      for (final scale in [1.0, 1.12, 1.35, 1.65, 2.0]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        await t.scrollUntilVisible(find.text('Hết hạn vote (sẽ tự chốt)'), -300,
            scrollable: verticalList());
        expect(t.takeException(), isNull, reason: 'cỡ chữ $scale');
        final card = find.ancestor(of: find.text('Hết hạn vote (sẽ tự chốt)'), matching: find.byType(Card));
        final count = _shown('16/16 suất · đủ người');
        expect(t.getRect(count).right, lessThanOrEqualTo(t.getRect(card).right), reason: 'cỡ chữ $scale');

        final edit = _button('Nhập / sửa');
        await t.scrollUntilVisible(edit, 200, scrollable: verticalList());
        final courtCard = find.ancestor(of: edit, matching: find.byType(Card));
        expect(t.getRect(edit).right, lessThanOrEqualTo(t.getRect(courtCard).right),
            reason: 'cỡ chữ $scale');

        final companion = _companion('Bình');
        await t.scrollUntilVisible(companion, 200, scrollable: verticalList());
        expect(t.getRect(companion).right, lessThanOrEqualTo(Device.se.size.width),
            reason: 'cỡ chữ $scale');
        expect(t.takeException(), isNull, reason: 'cỡ chữ $scale');
      }
    }, variant: ios);

    testWidgets('chữ AX3 (x2.35) trên iPhone SE: không tên nào trong các danh sách bị bóp hẹp hơn chữ '
        'dài nhất của nó (Người đi, tin Zalo chờ, Nước, Tổng kết); số chai 2 chữ số không xuống dòng',
        (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t,
          settings: _webhook,
          extra: _s1({
            'zaloPending': [
              _pending('Long Phạm'),
              _pending('Nguyễn Phương', zaloId: 'z-2', vote: null),
            ],
            'guestCount': 2,
            'drinks': {
              'p3': {'d1': 12},
            },
            'drinkPrices': {'d1': 12000},
          }));
      await _open(t, team);
      await _scrollAndCheckTitles(t, 'Người đi');

      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      const names = ['An', 'Bình', 'Bình đính kèm 1', 'Nguyễn Thị Phương Thảo', 'Trần Đức Minh Khôi'];
      await _scrollAndCheckTitles(t, 'Nước', also: names);
      await _reveal(t, find.byTooltip('Thêm 1 Revive cho Nguyễn Thị Phương Thảo'), delta: -200);
      final twelve = t.renderObject<RenderParagraph>(find.descendant(
          of: find.ancestor(
                  of: find.byTooltip('Thêm 1 Revive cho Nguyễn Thị Phương Thảo'),
                  matching: find.byType(Row))
              .first,
          matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == '12')));
      expect(twelve.constraints.maxWidth, greaterThanOrEqualTo(_widestWord(twelve) - 0.5),
          reason: '"12" phải nằm trên một dòng');

      await t.tap(find.text('Tổng kết'));
      await t.pumpAndSettle();
      await _scrollAndCheckTitles(t, 'Tổng kết');
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets('tab Nước: người đính kèm đứng ngay sau người đi cùng; nút −/+ ≥ 44pt và có nhãn',
        (t) async {
      useDevice(t, _tall);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      double y(String name) => t.getTopLeft(find.text(name)).dy;
      expect(y('An'), lessThan(y('Bình')));
      expect(y('Bình'), lessThan(y('Bình đính kèm 1')));
      expect(y('Bình đính kèm 1'), lessThan(y('Nguyễn Thị Phương Thảo')));
      for (final tip in ['Thêm 1 Revive cho Bình đính kèm 1', 'Bớt 1 Revive của Bình đính kèm 1']) {
        expect(find.byTooltip(tip), findsOneWidget);
        expect(t.getSize(_iconButton(tip)).width, greaterThanOrEqualTo(44));
        expect(t.getSize(_iconButton(tip)).height, greaterThanOrEqualTo(44));
      }
    }, variant: ios);

    testWidgets('tab Tổng kết: số tiền bị trừ chữ đậm cỡ ≥ 14 (giới hạn phóng to ở cuối dòng), số dư '
        'còn lại ở dòng phụ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Tổng kết'));
      await t.pumpAndSettle();
      final amounts =
          find.descendant(of: find.byType(ListTile), matching: find.textContaining(RegExp(r'^-\d')));
      expect(amounts, findsWidgets);
      for (final e in amounts.evaluate()) {
        final style = DefaultTextStyle.of(e).style.merge((e.widget as Text).style);
        expect(style.fontSize, greaterThanOrEqualTo(14));
        expect(style.fontWeight, FontWeight.bold);
      }
      final row = find.ancestor(of: amounts.first, matching: find.byType(ListTile));
      expect(_subtitleText(t, row), contains('còn '));
      expect(t.widget<ListTile>(row).trailing, isA<ListTrailing>());
    }, variant: ios);

    testWidgets('đổi tab rồi quay lại: danh sách giữ nguyên chỗ đang cuộn', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      double offset() => t.state<ScrollableState>(verticalList()).position.pixels;

      await t.drag(verticalList(), const Offset(0, -300));
      await t.pumpAndSettle();
      final vote = offset();
      expect(vote, greaterThan(100));

      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      await t.drag(verticalList(), const Offset(0, -250));
      await t.pumpAndSettle();
      final drinks = offset();
      expect(drinks, greaterThan(100));

      await t.tap(find.text('Tổng kết'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Người đi ('));
      await t.pumpAndSettle();
      expect(offset(), vote);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      expect(offset(), drinks);
    }, variant: ios);
  });

  group('hộp thoại có ô nhập', () {
    testWidgets('Số khách: số cũ được chọn sẵn, chỉ nhận chữ số; chạm nền chỉ cất bàn phím (không '
        'đóng); nút Lưu nằm trên bàn phím số; chữ AX2 không bóp mất ô nhập', (t) async {
      useDevice(t, Device.se, textScale: 1.9);
      final team = await FakeTeam.create(t, extra: _s1({'guestCount': 2}));
      await _open(t, team);
      await _reveal(t, find.text('Khách (ngoài danh sách)'));
      await t.tap(find.text('Khách (ngoài danh sách)'));
      await t.pumpAndSettle();
      // Bàn phím số của iPhone: không có phím Xong.
      await setKeyboard(t, 216);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      final field = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
      final editable = _dialogField(t);
      expect(editable.controller.selection, const TextSelection(baseOffset: 0, extentOffset: 1));
      expect(editable.focusNode.hasFocus, isTrue);
      expect(t.testTextInput.isVisible, isTrue);
      expect(t.getSize(field).height, greaterThanOrEqualTo(40));

      await t.tapAt(const Offset(4, 30));
      await t.pumpAndSettle();
      expect(find.text('Số khách'), findsOneWidget, reason: 'chạm nền không đóng hộp');
      expect(editable.focusNode.hasFocus, isFalse, reason: 'chạm nền cất bàn phím');
      expect(t.testTextInput.isVisible, isFalse);

      await t.enterText(field, '3a');
      await t.pump();
      expect(editable.controller.text, '3');
      final save = _button('Lưu');
      expect(t.getRect(save).bottom, lessThanOrEqualTo(Device.se.size.height - 216));
      expect(save.hitTestable(), findsOneWidget);
      await t.tap(save);
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(find.text('Số khách'), findsNothing);
      expect((await team.session(t, 's1')).guestCount, 3);
    }, variant: ios);

    testWidgets('giá nước: giá cũ được chọn sẵn; chạm nền chỉ cất bàn phím; phím Xong chỉ cất bàn '
        'phím (còn ô giá mặc định bên dưới); Lưu mới lưu cả giá buổi lẫn giá mặc định', (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Revive: '));
      await t.pumpAndSettle();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      final field = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
      final editable = _dialogField(t);
      expect(editable.controller.selection, const TextSelection(baseOffset: 0, extentOffset: 5));

      await t.tapAt(const Offset(4, 30));
      await t.pumpAndSettle();
      expect(find.text('Giá Revive buổi này'), findsOneWidget, reason: 'chạm nền không đóng hộp');
      expect(editable.focusNode.hasFocus, isFalse, reason: 'chạm nền cất bàn phím');
      expect(t.testTextInput.isVisible, isFalse);

      await t.enterText(field, '15k');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(find.text('Giá Revive buổi này'), findsOneWidget, reason: 'Xong chưa phải là Lưu');
      expect(editable.focusNode.hasFocus, isFalse);
      expect(t.testTextInput.isVisible, isFalse);
      expect((await team.session(t, 's1')).drinkPrices, isEmpty);

      await t.tap(_button('Lưu'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(find.text('Giá Revive buổi này'), findsNothing);
      final s1 = await team.session(t, 's1');
      expect(s1.drinkPrices['d1'], 15000);
      expect(team.store.drinkTypeById('d1')!.priceOn(s1.date), 15000);
    }, variant: ios);

    testWidgets('giá nước: bấm Xong để cất bàn phím, bỏ tích "giá mặc định" rồi Lưu: chỉ giá của buổi '
        'đổi', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Revive: '));
      await t.pumpAndSettle();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
          '14k');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await setKeyboard(t, 0);
      await t.pumpAndSettle();
      await t.tap(find.text('Lưu làm giá mặc định từ ngày này'));
      await t.pump();
      await t.tap(_button('Lưu'));
      await _settle(t, team);
      await t.pumpAndSettle();
      final s1 = await team.session(t, 's1');
      expect(s1.drinkPrices['d1'], 14000);
      expect(team.store.drinkTypeById('d1')!.priceOn(s1.date), 12000);
    }, variant: ios);

    testWidgets('giá mặc định lưu hỏng: báo lỗi ngoài hộp (đã đóng), giá của buổi vẫn lưu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      repo.failDrinkPrice = _unavailable;
      await t.tap(find.textContaining('Revive: '));
      await t.pumpAndSettle();
      await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
          '15k');
      await t.tap(_button('Lưu'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Không lưu được giá mặc định: $_offline'), findsOneWidget);
      final s1 = await team.session(t, 's1');
      expect(s1.drinkPrices['d1'], 15000);
      expect(store.drinkTypeById('d1')!.priceOn(s1.date), 12000);
    }, variant: ios);

    testWidgets('mất mạng khi lưu giá mặc định: sau 8 giây báo đã lưu trên máy, giá của buổi vẫn lưu',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      repo.hangDirectWrites = true;
      await t.tap(find.textContaining('Revive: '));
      await t.pumpAndSettle();
      await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
          '15k');
      await t.tap(_button('Lưu'));
      await _settle(t, team);
      await t.pumpAndSettle();
      expect((await team.session(t, 's1')).drinkPrices['d1'], 15000);
      expect(find.text('Giá mặc định đã lưu trên máy, sẽ gửi lên khi có mạng'), findsNothing);
      await t.pump(const Duration(seconds: 9));
      expect(find.text('Giá mặc định đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
    }, variant: ios);

    testWidgets('dán kết quả Zalo: bàn phím iPhone SE lên không tràn, dán nhiều dòng vẫn cuộn, '
        'chạm nền cất bàn phím mà không mất chữ', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Dán kết quả từ Zalo'));
      await t.pumpAndSettle();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      await t.enterText(find.byType(TextField), [for (var i = 1; i <= 16; i++) 'Người số $i'].join('\n'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(t.getRect(find.text('Khớp tên')).bottom,
          lessThanOrEqualTo(Device.se.size.height - Device.se.keyboard));

      final editable = _dialogField(t);
      expect(editable.focusNode.hasFocus, isTrue);
      await t.tapAt(const Offset(4, 30));
      await t.pumpAndSettle();
      expect(find.text('Nhập kết quả vote từ Zalo'), findsOneWidget);
      expect(find.textContaining('Người số 16'), findsOneWidget);
      expect(editable.focusNode.hasFocus, isFalse, reason: 'chạm nền cất bàn phím');
      expect(t.testTextInput.isVisible, isFalse);
    }, variant: ios);

    for (final (device, scale) in [(Device.se, 1.0), (Device.se, 2.0), (Device.iphone15, 1.0)]) {
      testWidgets('${device.name} chữ x$scale: phím trên bàn phím của mọi ô nhập ở màn này không đưa '
          'con trỏ vào nút / ô tích (không ô nào có phím Tiếp)', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t,
            settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
        await _open(t, team);

        Future<void> check(String what, Future<void> Function() open, {bool closes = false}) async {
          await open();
          await t.pumpAndSettle();
          final field =
              find.descendant(of: find.byType(AlertDialog), matching: find.byType(EditableText));
          if (!_dialogField(t).focusNode.hasFocus) await t.tap(field);
          await setKeyboard(t, device.keyboard);
          await t.pumpAndSettle();
          final action = _dialogField(t).textInputAction ?? TextInputAction.done;
          expect(action, isNot(TextInputAction.next), reason: what);
          await t.testTextInput.receiveAction(action);
          await _settle(t, team);
          await t.pumpAndSettle();
          expect(_focusOnControl(), isFalse, reason: what);
          await setKeyboard(t, 0);
          await t.pumpAndSettle();
          if (!closes && find.byType(AlertDialog).evaluate().isNotEmpty) {
            await t.tap(find.text('Huỷ'));
            await t.pumpAndSettle();
          }
        }

        await check('Dán kết quả từ Zalo', () => t.tap(find.text('Dán kết quả từ Zalo')));
        await check('Gán', () async {
          await _reveal(t, find.text('Gán'), delta: 150);
          await t.tap(find.text('Gán'));
        });
        await check('Số khách', () async {
          await _reveal(t, find.text('Khách (ngoài danh sách)'));
          await t.tap(find.text('Khách (ngoài danh sách)'));
        }, closes: true);
        await _settle(t, team);
        await t.pumpAndSettle();
        await t.tap(find.text('Nước'));
        await t.pumpAndSettle();
        await check('Giá nước', () => t.tap(find.textContaining('Revive: ')));
      }, variant: ios);
    }
  });

  group('mạng yếu: chỉ báo "đã lưu / đã xoá trên máy" khi lệnh ghi đã thật sự vào máy', () {
    testWidgets('tích tên lúc hàng đợi lưu còn đọc dữ liệu: quá 8 giây chưa vào máy thì báo mạng yếu, '
        'đừng tắt app (chưa báo "Đã lưu trên máy"), vạch Đang lưu vẫn chạy; vào máy rồi mới báo '
        '"Đã lưu trên máy"', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await _reveal(t, find.text('Cường'));
      repo.gate = Completer<void>();
      await t.tap(find.text('Cường'));
      await t.pump();
      expect(_ticked(t, 'Cường'), isTrue, reason: 'hiện ngay');

      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(find.text(savedOnDevice), findsNothing, reason: 'lần tích chưa vào máy');
      expect(find.text(savingSlowly), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect((await team.session(t, 's1')).votes['p2'], isFalse, reason: 'chưa vào máy');

      // Hàng đợi đọc xong, vẫn chưa có mạng: lệnh ghi vào máy, máy chủ chưa nhận.
      repo.sendBatch = _neverAcked;
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team);
      await _frames(t);
      expect(find.text(savedOnDevice), findsOneWidget);
      expect((await team.session(t, 's1')).votes['p2'], isTrue, reason: 'đã vào máy');
      expect(find.byType(LinearProgressIndicator), findsOneWidget, reason: 'máy chủ chưa nhận');
    }, variant: ios);

    testWidgets('chốt danh sách lúc mạng yếu, quá 8 giây đã báo đang lưu rồi lưu hỏng trước khi vào '
        'máy: báo lỗi, không báo "Đã lưu trên máy", không sang Tổng kết', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      repo.gate = Completer<void>();
      await t.tap(find.text('Chốt danh sách'));
      await _frames(t);
      await t.tap(find.text('Chốt'));
      await _frames(t);
      expect(_shown('Đã chốt danh sách'), findsOneWidget, reason: 'hiện ngay');
      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(find.text(savingSlowly), findsOneWidget);
      expect(_tabIndex(t), 0, reason: 'chưa vào máy thì chưa sang Tổng kết');

      repo.failSave = _unavailable;
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team);
      await _frames(t, count: 40);
      expect(find.text('Không lưu được: $_offline'), findsOneWidget);
      expect(find.text(savedOnDevice), findsNothing);
      expect(_tabIndex(t), 0, reason: 'chốt không lưu được thì ở lại tab Người đi');
      expect(_shown('Đang vote'), findsOneWidget, reason: 'màn quay về dữ liệu thật');
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }, variant: ios);

    testWidgets('mất mạng, bấm "+" liền 12 lần mà hàng đợi vào máy mỗi lần một giây (như Android, hay '
        'sóng yếu): lúc báo "Đã lưu trên máy" thì đủ 12 chai đã vào máy, trước đó chỉ báo mạng yếu',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      team.repo.sendBatch = _offlineOnePerSecond;
      for (var i = 0; i < 12; i++) {
        await t.tap(find.byTooltip(_plusAn));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(_qty(t, _plusAn), 12, reason: 'hiện ngay');

      var slowShown = false;
      var onDeviceAtNote = -1;
      for (var step = 0; step < 200 && onDeviceAtNote < 0; step++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
        await t.pump(const Duration(milliseconds: 100));
        if (find.text(savingSlowly).evaluate().isNotEmpty) slowShown = true;
        if (find.text(savedOnDevice).evaluate().isNotEmpty) {
          onDeviceAtNote = (await team.session(t, 's1')).drinkQty('p0', 'd1');
        }
      }
      expect(slowShown, isTrue, reason: '8 giây sau lần bấm đầu mới có một phần vào máy');
      expect(onDeviceAtNote, 12,
          reason: 'báo "$savedOnDevice" lúc mới có $onDeviceAtNote/12 chai vào máy, phần còn lại '
              'chỉ nằm trong bộ nhớ app (tắt app là mất)');
      expect(_qty(t, _plusAn), 12);
      // Hàng đợi chạy nốt (lệnh cuối chờ 1 giây).
      await t.pump(const Duration(seconds: 2));
    }, variant: ios);

    testWidgets('mất mạng, bấm "+" liền 10 lần rồi xoá buổi (hàng đợi vào máy mỗi lần một giây): lúc '
        'báo "Đã xoá trên máy" thì buổi đã xoá thật trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(_host('s1')));
      await _openFromHost(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      team.repo.sendBatch = _offlineOnePerSecond;
      for (var i = 0; i < 10; i++) {
        await t.tap(find.byTooltip(_plusAn));
        await t.pump(const Duration(milliseconds: 100));
      }
      await _deleteViaMenu(t);
      expect(find.byType(SessionDetailScreen), findsNothing, reason: 'đóng màn ngay');

      bool? existsAtNote;
      for (var step = 0; step < 200 && existsAtNote == null; step++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
        await t.pump(const Duration(milliseconds: 100));
        if (find.text(deletedOnDevice).evaluate().isNotEmpty) {
          final doc = await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').get());
          existsAtNote = doc!.exists;
        }
      }
      expect(existsAtNote, isFalse,
          reason: 'báo "$deletedOnDevice" mà buổi còn trên máy (lệnh xoá còn xếp hàng sau các lần '
              'ghi nước)');
    }, variant: ios);

    testWidgets('gán tin Zalo lúc hàng đợi lưu còn đọc dữ liệu: quá 8 giây chưa vào máy thì báo mạng '
        'yếu (chưa báo "trên máy"); vào máy rồi mới báo đã gán trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      repo.gate = Completer<void>();
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await _frames(t, count: 8);
      expect(find.text('Long Phạm'), findsNothing, reason: 'tin rời mục chờ gán ngay');

      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      const done = 'Đã gán "Long Phạm" cho Phạm Hoàng Long';
      expect(find.textContaining(done), findsNothing, reason: 'lần gán chưa vào máy');
      expect(find.text(savingSlowly), findsOneWidget);
      expect((await team.session(t, 's1')).votes['p8'], isNull);

      repo.sendBatch = _neverAcked;
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team);
      await _frames(t);
      expect(find.text('$done trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      final s1 = await team.session(t, 's1');
      expect(s1.votes['p8'], isTrue);
      expect(s1.zaloPending, isEmpty);
    }, variant: ios);

    testWidgets('gán tin Zalo rồi quay ra danh sách buổi lúc hàng đợi lưu còn đọc dữ liệu: quá 8 '
        'giây vẫn báo mạng yếu, đừng tắt app (lúc dễ tắt app nhất); vào máy rồi báo đã gán trên '
        'máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await t.pumpWidget(_app(store, _host('s1')));
      await _openFromHost(t, team);
      repo.gate = Completer<void>();
      await _assignThenLeave(t);

      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(store.hasUnsentEdits('s1'), isTrue, reason: 'lần gán chỉ nằm trong bộ nhớ app');
      expect(find.text(savingSlowly), findsOneWidget);
      expect(find.textContaining('Đã gán'), findsNothing, reason: 'chưa vào máy');

      // Hàng đợi đọc xong, vẫn chưa có mạng: lệnh ghi vào máy, máy chủ chưa nhận.
      repo.sendBatch = _neverAcked;
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team);
      await _frames(t);
      expect(find.text('Đã gán "Long Phạm" cho Phạm Hoàng Long trên máy, sẽ gửi lên khi có mạng'),
          findsOneWidget);
      final s1 = await team.session(t, 's1');
      expect(s1.votes['p8'], isTrue);
      expect(s1.zaloPending, isEmpty);
    }, variant: ios);

    for (final (error, reason) in [
      (_unavailable, _offline),
      (_denied, 'Cần mã bảo mật quản trị để sửa'),
    ]) {
      testWidgets('gán tin Zalo rồi quay ra danh sách buổi, lần gán hỏng (${error.code}): vẫn báo '
          'không gán được, nói rõ tin nào, buổi nào; tin quay lại mục chờ gán', (t) async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t,
            settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
        final (store, repo) = await _ownStore(t, team);
        await t.pumpWidget(_app(store, _host('s1')));
        await _openFromHost(t, team);
        repo.gate = Completer<void>();
        await _assignThenLeave(t);

        repo.failSave = error;
        repo.gate!.complete();
        repo.gate = null;
        await _settle(t, team);
        await _frames(t);
        expect(
            find.text('Không gán được "Long Phạm" cho Phạm Hoàng Long (buổi "Tối thứ 5 sân Cầu '
                'Giấy"): $reason'),
            findsOneWidget);
        expect(store.sessionView('s1')!.zaloPending.map((p) => p.name), ['Long Phạm'],
            reason: 'tin quay lại mục chờ gán');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('gán tin Zalo lúc mạng yếu (đã báo đừng tắt app) thì buổi bị xoá ở máy khác: không '
        'báo nhầm "đã gán", báo buổi đã bị xoá', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      repo.gate = Completer<void>();
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(
          find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await _frames(t, count: 8);
      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(find.text(savingSlowly), findsOneWidget);

      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').delete());
      await _settle(t, team);
      expect(find.text('Buổi chơi đã bị xoá'), findsOneWidget);
      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team);
      await _frames(t);
      expect(find.textContaining('Đã gán'), findsNothing);
      expect(
          find.text('Không gán được "Long Phạm" cho Phạm Hoàng Long: buổi "Tối thứ 5 sân Cầu Giấy" '
              'đã bị xoá'),
          findsOneWidget);
    }, variant: ios);

    testWidgets('gán tin Zalo đúng lúc buổi bị xoá ở máy khác, máy này chưa nhận tin buổi bị xoá '
        '(buổi vẫn hiện): không báo nhầm "đã gán", báo buổi đã bị xoá', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook, extra: _s1({'zaloPending': [_pending('Long Phạm')]}));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      repo.sessionGoneOnServer = true;
      await t.tap(find.text('Gán'));
      await t.pumpAndSettle();
      await t.tap(
          find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await _settle(t, team);
      await _frames(t);
      expect(store.sessionView('s1'), isNotNull, reason: 'máy này chưa nhận tin buổi bị xoá');
      expect(find.textContaining('Đã gán'), findsNothing);
      expect(
          find.text('Không gán được "Long Phạm" cho Phạm Hoàng Long: buổi "Tối thứ 5 sân Cầu Giấy" '
              'đã bị xoá'),
          findsOneWidget);
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  group('người thường vote mà máy chủ từ chối (vừa chốt, hết hạn vote): không bảo đi xin mã '
      'quản trị', () {
    for (final (moment, change, expected) in <(String, Map<String, dynamic>?, Matcher)>[
      (
        'quản lý vừa chốt danh sách',
        {
          'status': 'closed',
          'playerIds': ['p0', 'p1', 'p3', 'p4'],
        },
        equals('Đã chốt danh sách, vote chưa được ghi. Nhờ quản lý sửa giúp nhé'),
      ),
      (
        'quản lý vừa dời hạn vote về trước',
        {'voteDeadline': Timestamp.fromDate(DateTime.now().subtract(const Duration(hours: 1)))},
        matches(RegExp(r'^Đã hết hạn vote \(.+\), vote chưa được ghi\. Nhờ quản lý sửa giúp nhé$')),
      ),
      // Rules xét theo giờ máy chủ: máy này còn thấy buổi mở vote.
      (
        'máy chủ đã quá hạn vote mà máy này chưa thấy',
        null,
        equals('Buổi vừa chốt hoặc đã hết hạn vote, vote chưa được ghi. Nhờ quản lý sửa giúp nhé'),
      ),
    ]) {
      testWidgets('người thường tích tên lúc sóng yếu, $moment trước khi lệnh ghi tới máy chủ '
          '(rules từ chối): báo vote chưa được ghi, nhờ quản lý sửa', (t) async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, admin: false);
        final (store, repo) = await _ownStore(t, team);
        await _open(t, team, store: store);
        await _reveal(t, _checkbox('Ánh'));
        if (change == null) {
          repo.denyNextVote = true;
        } else {
          repo.voteGate = Completer<void>();
        }
        await t.tap(_checkbox('Ánh'));
        await t.pump();
        if (change != null) {
          // Máy quản trị đổi buổi trong lúc lệnh ghi vote còn trên đường.
          await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').update(change));
          await _settle(t, team);
          repo.voteGate!.complete();
          repo.voteGate = null;
        }
        await _settle(t, team);
        expect(_snackText(t), expected);
        expect(_snackText(t), isNot(contains('mã bảo mật')), reason: 'vote không cần mã quản trị');
        expect((await team.session(t, 's1')).votes.containsKey('p6'), isFalse);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('người thường thêm người đính kèm lúc sóng yếu, quản lý vừa chốt trước khi lệnh '
        'ghi tới máy chủ: báo số người đính kèm chưa được ghi, nhờ quản lý sửa', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      await _reveal(t, find.text('Bình'));
      await t.tap(_companion('Bình'));
      await t.pumpAndSettle();
      await t.tap(_iconButton('Thêm 1 người đính kèm'));
      await t.pump();
      repo.voteGate = Completer<void>();
      await t.tap(find.text('Xong'));
      await t.pump();
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').update({
            'status': 'closed',
            'playerIds': ['p0', 'p1', 'p3', 'p4'],
          }));
      await _settle(t, team);
      repo.voteGate!.complete();
      repo.voteGate = null;
      await _settle(t, team);
      expect(_snackText(t),
          'Đã chốt danh sách, số người đính kèm chưa được ghi. Nhờ quản lý sửa giúp nhé');
      expect((await team.session(t, 's1')).companions['p1'], 1);
      expect(t.takeException(), isNull);
    }, variant: ios);
  });

  group('tiền và người đính kèm khi đang có lần lưu chờ', () {
    testWidgets('hộp người đính kèm đang mở thì vote Zalo của chính người đó về (kèm 2): số trong hộp '
        'không đổi dưới ngón tay; bấm "+" thành 2 rồi Xong là lưu đúng 2, không cộng dồn thành 3',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await _reveal(t, _companion('Bình'));
      await t.tap(_companion('Bình'));
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('1')), findsOneWidget);

      // Bình nhắn "3" trên Zalo (kèm 2 người): webhook ghi thẳng vào buổi.
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').update({
            'votes.p1': true,
            'voteTimes.p1': Timestamp.now(),
            'companions.p1': 2,
          }));
      await _settle(t, team);
      expect(team.store.sessionView('s1')!.companionsOf('p1'), 2);
      expect(find.descendant(of: dialog, matching: find.text('1')), findsOneWidget);

      await t.tap(_iconButton('Thêm 1 người đính kèm'));
      await t.pump();
      expect(find.descendant(of: dialog, matching: find.text('2')), findsOneWidget);
      await t.tap(find.text('Xong'));
      await _settle(t, team, rounds: 10);
      await t.pumpAndSettle();
      expect((await team.session(t, 's1')).companions['p1'], 2,
          reason: 'hộp hiện 2 lúc bấm Xong; lưu số khác là Bình bị trừ tiền suất không ai chọn');
      expect(_status(t, 'Bình'), 'Đi · kèm 2 người');
    }, variant: ios);

    testWidgets('hộp người đính kèm đang mở thì người đó nhắn "0" (không đi): Xong không thêm người '
        'đính kèm cho người không đi, báo rõ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await _reveal(t, _companion('Bình'));
      await t.tap(_companion('Bình'));
      await t.pumpAndSettle();
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s1').update({
            'votes.p1': false,
            'voteTimes.p1': Timestamp.now(),
            'companions.p1': FieldValue.delete(),
          }));
      await _settle(t, team);
      await t.tap(_iconButton('Thêm 1 người đính kèm'));
      await t.pump();
      await t.tap(find.text('Xong'));
      await _settle(t, team, rounds: 10);
      await t.pumpAndSettle();
      expect(find.text('Bình vừa báo không đi, số người đính kèm chưa đổi'), findsOneWidget);
      final s1 = await team.session(t, 's1');
      expect(s1.votes['p1'], isFalse);
      expect(s1.companions.containsKey('p1'), isFalse);
    }, variant: ios);

    testWidgets('buổi đã chốt, còn lần lưu chờ (tích thêm Ánh, +1 Revive cho An): chữ "Gửi tổng kết lên '
        'Zalo" cùng số tiền với tab Tổng kết ngay trên nút; lưu xong vẫn vậy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (store, repo) = await _ownStore(t, team);
      final shared = _captureShare(t);
      await _open(t, team, store: store, id: 's0');
      repo.gate = Completer<void>();
      await _reveal(t, find.text('Ánh'));
      await t.tap(find.text('Ánh'));
      await t.pump();
      await t.tap(find.text('Nước'));
      await _frames(t);
      await t.tap(find.byTooltip(_plusAn));
      await t.pump();
      await t.tap(find.text('Tổng kết'));
      await _frames(t);

      /// Dòng của [name] ở tab Tổng kết, viết như tin gửi Zalo.
      Future<String> tabLine(String name) async {
        final row = find.ancestor(of: find.text(name), matching: find.byType(ListTile));
        await t.scrollUntilVisible(row, 200, scrollable: verticalList());
        await _frames(t, count: 4);
        final sub = _subtitleText(t, row);
        final parts = sub.split(' · ');
        final money = parts.length > 1 ? parts.first : '';
        final detail = money.isEmpty
            ? 'không trừ'
            : money.replaceFirst('Sân ', 'sân ').replaceFirst('Nước ', 'nước ');
        return '• $name: $detail → ${parts.last}';
      }

      Future<String> send() async {
        final button = find.text('Gửi tổng kết lên Zalo');
        await t.scrollUntilVisible(button, 200, scrollable: verticalList());
        await _frames(t, count: 4);
        await t.tap(button);
        await _frames(t, count: 4);
        return shared.last;
      }

      final an = await tabLine('An');
      final anh = await tabLine('Ánh');
      expect(an, contains('nước 36.000đ'), reason: 'tab tính theo 3 chai đang hiện');
      expect(anh, startsWith('• Ánh: sân '), reason: 'tab tính tiền sân cho Ánh');
      final text = await send();
      expect(text, contains(an), reason: 'tin gửi nhóm phải cùng số với tab: $text');
      expect(text, contains(anh), reason: 'tin gửi nhóm phải cùng số với tab: $text');

      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 12);
      expect(store.isSavingSession('s0'), isFalse);
      final saved = await send();
      expect(saved, contains(await tabLine('An')));
      expect(saved, contains(an), reason: 'lưu xong số không đổi');
    }, variant: ios);
  });

  group('tin Zalo chờ gán và "Đồng bộ ngay" lúc mạng yếu', () {
    testWidgets('mạng yếu: gán một tin (còn đang lưu), bỏ qua tin khác rồi Hoàn tác: tin hiện lại ngay, '
        'lưu xong hết vẫn còn (lần bỏ qua / lần gán còn xếp hàng không ghi đè)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t,
          settings: _webhook,
          extra: _s1({
            'zaloPending': [_pending('Long Phạm'), _pending('Ngọc Spam', zaloId: 'z-spam')],
          }));
      final (store, repo) = await _ownStore(t, team);
      await _open(t, team, store: store);
      repo.gate = Completer<void>();
      await t.tap(find.text('Gán').first);
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Phạm Hoàng Long')));
      await _frames(t, count: 8);
      expect(find.text('Long Phạm'), findsNothing);

      await t.tap(find.byTooltip('Bỏ qua tin này'));
      await _frames(t, count: 8);
      expect(find.text('Ngọc Spam'), findsNothing);
      await t.tap(find.text('Hoàn tác'));
      await _frames(t, count: 8);
      expect(find.text('Ngọc Spam'), findsOneWidget, reason: 'hoàn tác là tin hiện lại ngay');

      repo.gate!.complete();
      repo.gate = null;
      await _settle(t, team, rounds: 12);
      final s1 = await team.session(t, 's1');
      expect(s1.votes['p8'], isTrue, reason: 'đã gán');
      expect(s1.zaloPending.map((p) => p.name), ['Ngọc Spam'], reason: 'tin đã hoàn tác vẫn còn');
      expect(find.text('Ngọc Spam'), findsOneWidget);
      expect(find.text('Long Phạm'), findsNothing);
    }, variant: ios);

    testWidgets('Đồng bộ ngay lấy được tin rồi mất mạng (máy chủ không nhận lệnh ghi): quá 8 giây thôi '
        'quay, hai nút bot bấm lại được, dòng trạng thái báo chưa lưu xong vote; bấm lần hai khi '
        'lần đầu còn chờ cũng vậy; ghi xong hết thì dòng đó theo kết quả', (t) async {
      final zalo = _FakeZalo();
      await http.runWithClient(() async {
        useDevice(t, Device.iphone15);
        final team = await FakeTeam.create(t, settings: _bot);
        final (store, repo) = await _ownStore(t, team);
        await _open(t, team, store: store);
        final first = Completer<void>();
        final second = Completer<void>();
        repo.settingsHolds.addAll([first, second]);
        bool enabled(String label) => t.widget<ButtonStyleButton>(_button(label)).onPressed != null;

        zalo.syncs.add([_msg('z2', 'Cường', '1')]);
        await t.tap(find.text('Đồng bộ ngay'));
        await _frames(t);
        expect(find.descendant(of: _button('Đồng bộ ngay'), matching: find.byType(ButtonSpinner)),
            findsOneWidget);
        expect(enabled('Gửi vote qua bot'), isFalse);
        await t.pump(const Duration(seconds: 8));
        await _frames(t);
        expect(find.byType(ButtonSpinner), findsNothing, reason: 'quá 8 giây thì thôi quay');
        expect(enabled('Đồng bộ ngay'), isTrue);
        expect(enabled('Gửi vote qua bot'), isTrue);
        expect(_shown(_votesWaiting), findsOneWidget);

        // Bấm lần hai khi lần đầu còn chờ: tin mới cũng chưa lưu được.
        zalo.syncs.add([_msg('z5', 'Đức', '1')]);
        await t.tap(find.text('Đồng bộ ngay'));
        await t.pump(const Duration(seconds: 9));
        await _frames(t);
        expect(find.byType(ButtonSpinner), findsNothing);
        expect(_shown(_votesWaiting), findsOneWidget);

        // Lần đầu ghi xong, lần hai còn chờ: vẫn báo chưa lưu xong.
        first.complete();
        await _settle(t, team, rounds: 10);
        expect(_shown(_votesWaiting), findsOneWidget);
        expect((await team.session(t, 's1')).votes['p2'], isTrue);

        second.complete();
        await _settle(t, team, rounds: 10);
        expect(_shown(_votesWaiting), findsNothing);
        expect(_shownContaining('Đã nhận vote: Đức'), findsOneWidget);
        expect((await team.session(t, 's1')).votes['p5'], isTrue);
        await _leave(t);
      }, zalo.client);
    }, variant: ios);
  });

  group('các dòng tên đứng yên khi dữ liệu Zalo về trong nền', () {
    for (final device in [Device.se, Device.iphone15]) {
      testWidgets('${device.name}: bot tự thêm người nhắn Zalo (tên theo vần nằm giữa danh sách), máy '
          'khác đổi tên một người, trong lúc quản lý đang tích: các dòng đang thấy không xê dịch, '
          'người mới ở cuối; mở lại màn thì xếp theo vần', (t) async {
        useDevice(t, device);
        final team = await FakeTeam.create(t, settings: _webhook);
        await t.pumpWidget(team.app(_host('s1')));
        await _openFromHost(t, team);
        await _revealAtBottom(t, _checkbox('Đức'));
        final before = _rowTops(t);
        final aim = t.getCenter(_checkbox('Đức'));

        // Webhook ghi tin vào hộp thư: máy quản trị tự thêm "Bảo" rồi ghi vote.
        await _inbox(t, team, 'm-bao', 'z-bao', 'Bảo');
        await _settle(t, team, rounds: 10);
        await t.pumpAndSettle();
        expect(team.store.players.any((p) => p.name == 'Bảo'), isTrue, reason: 'đã tự thêm');
        // Máy khác đổi tên Ánh (theo vần sẽ xuống gần cuối).
        await t.runAsync(() => team.teamDoc.collection('players').doc('p6').update({'name': 'Vũ Ánh'}));
        await _settle(t, team);
        await t.pumpAndSettle();
        final after = _rowTops(t);
        final moved = {
          for (final k in before.keys)
            if (after.containsKey(k) && (after[k]! - before[k]!).abs() > 0.5)
              k: (after[k]! - before[k]!).toStringAsFixed(1),
        };
        expect(moved, isEmpty, reason: 'các dòng đang thấy xê dịch (pt): $moved');
        expect(_reachable(t, _checkbox('Đức')), isTrue);
        expect(t.getCenter(_checkbox('Đức')), aim, reason: 'chạm tiếp vẫn trúng Đức');

        // Người mới ở cuối danh sách (sau người cuối theo vần lúc mở màn).
        await _scrollTo(t, find.text('Bảo'));
        expect(t.getTopLeft(find.text('Bảo')).dy,
            greaterThan(t.getTopLeft(find.text('Trần Đức Minh Khôi')).dy));

        // Mở lại màn: xếp theo vần như thường.
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        await _openFromHost(t, team);
        await _reveal(t, find.text('Bảo'));
        double y(String name) => t.getTopLeft(find.text(name, skipOffstage: false)).dy;
        expect(y('An'), lessThan(y('Bảo')));
        expect(y('Bảo'), lessThan(y('Bình')));
      }, variant: ios);
    }

    for (final (device, scale) in [(Device.se, 1.0), (Device.iphone15, 1.35)]) {
      testWidgets('${device.name} chữ x$scale, app tự hỏi Zalo, sóng yếu: dòng trạng thái của bot đổi '
          '("Đang chờ vote…" → "Lỗi kết nối bot…" → "Đã nhận vote…" → "Mạng chậm, chưa lưu xong…") '
          'mà các dòng tên đang thấy không xê dịch', (t) async {
        final zalo = _FakeZalo();
        await http.runWithClient(() async {
          useDevice(t, device, textScale: scale);
          final team = await FakeTeam.create(t, settings: _bot);
          final (store, repo) = await _ownStore(t, team);
          await _open(t, team, store: store);
          expect(_shown('Đang chờ vote từ Zalo...'), findsOneWidget);
          await _revealAtBottom(t, _checkbox('Ánh'));
          final before = _rowTops(t);
          // Lời dặn "đừng tắt app" hiện ở đáy app cả khi màn còn mở nên được che bớt dòng
          // sát đáy; dòng còn thấy thì không xê dịch, không dòng nào chen vào.
          void expectSteady(String when) {
            final now = _rowTops(t);
            expect(now, isNotEmpty, reason: when);
            for (final MapEntry(:key, :value) in now.entries) {
              expect(value, before[key], reason: '$when: dòng "$key" xê dịch hoặc mới chen vào');
            }
            final lowest = now.values.reduce(math.max);
            for (final key in before.keys.where((k) => !now.containsKey(k))) {
              expect(before[key]!, greaterThan(lowest),
                  reason: '$when: "$key" bị che mà không ở đáy');
            }
          }

          // Lần hỏi kế tiếp rớt mạng: dòng lỗi thay "Đang chờ vote…".
          zalo.dropPolls = 1;
          for (var i = 0; i < 20 && _shownContaining('Lỗi kết nối bot').evaluate().isEmpty; i++) {
            await t.pump(const Duration(seconds: 1));
          }
          expect(_shownContaining('Lỗi kết nối bot'), findsOneWidget);
          expectSteady('dòng lỗi kết nối hiện ra');

          // Có sóng lại, vote về (nhiều tên dài): "Đã nhận vote…". Lô kế tiếp
          // (lần hỏi ngay sau đó) chờ sẵn.
          final batch = Completer<List<Map<String, dynamic>>>();
          final next = Completer<List<Map<String, dynamic>>>();
          zalo.polls.addAll([batch.future, next.future]);
          await t.pump(const Duration(seconds: 11));
          batch.complete([
            _msg('z2', 'Cường', '1'),
            _msg('z4', 'Trần Đức Minh Khôi', '1'),
            _msg('z5', 'Đức', '1'),
          ]);
          await _settle(t, team, rounds: 10);
          expect(_shownContaining('Đã nhận vote:'), findsOneWidget);
          expectSteady('dòng "Đã nhận vote…" hiện ra');

          // Tin về rồi mất mạng: lệnh ghi chờ máy chủ quá 8 giây.
          final hold = Completer<void>();
          repo.settingsHolds.add(hold);
          next.complete([_msg('z9', '🌸 Lan', '1')]);
          await _settle(t, team);
          await t.pump(const Duration(seconds: 9));
          expect(_shown(_votesWaiting), findsOneWidget);
          expectSteady('dòng "chưa lưu xong vote" hiện ra');

          hold.complete();
          await _settle(t, team, rounds: 10);
          expect(_shown(_votesWaiting), findsNothing);
          expect((await team.session(t, 's1')).votes['p9'], isTrue);
          expectSteady('lưu xong');
          await _leave(t);
        }, zalo.client);
      }, variant: ios);
    }

    // Khung trạng thái chừa 2 dòng ở chữ thường, 3 dòng ở SE x1.24 / x1.35 và
    // iPhone 15 x1.35, 4 dòng ở SE x2.0; câu tóm tắt của lô này cần 3–5 dòng.
    // Chữ đậm của iOS rộng hơn: iPhone 15 chữ x3.12 câu "⏳ Mạng chậm…" thành 6 dòng
    // (chữ thường 5), đo chỗ chừa bằng chữ thường là lệch một dòng.
    for (final (device, scale, bold) in [
      (Device.se, 1.0, false),
      (Device.se, 1.24, false),
      (Device.se, 1.35, false),
      (Device.iphone15, 1.35, false),
      (Device.se, 2.0, false),
      (Device.iphone15, 3.12, true),
    ]) {
      testWidgets('${device.name} chữ x$scale${bold ? ', chữ đậm' : ''}, app tự hỏi Zalo: lô vote '
          'dài (bot tự thêm người, hai người bị từ chối vì đủ người): dòng trạng thái dùng hết các '
          'dòng đã chừa rồi mới cắt "…" (không cắt ngay trên dòng trống), tên người bị từ chối đọc '
          'được; khung không cao lên, các dòng tên không xê dịch', (t) async {
        final zalo = _FakeZalo();
        final batch = Completer<List<Map<String, dynamic>>>();
        zalo.polls.add(batch.future);
        await http.runWithClient(() async {
          useDevice(t, device, textScale: scale);
          if (bold) {
            t.platformDispatcher.accessibilityFeaturesTestValue =
                FakeAccessibilityFeatures(boldText: true);
            addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
          }
          final team = await FakeTeam.create(t, settings: _bot);
          await _open(t, team);
          // Hàng nút bot nằm ngay dưới dòng trạng thái: khung cao lên là nó và
          // mọi thứ bên dưới (thẻ tiền sân, các dòng tên) tụt xuống.
          final sync = _button('Đồng bộ ngay');
          await _revealAtBottom(t, sync);
          Finder box(Finder text) => find.ancestor(of: text, matching: find.byType(Stack)).first;
          final waiting = _shown('Đang chờ vote từ Zalo...');
          expect(waiting, findsOneWidget);
          final height = t.getSize(box(waiting)).height;
          final syncAt = t.getRect(sync);
          final before = _rowTops(t);

          batch.complete([
            _msg('z2', 'Cường', '1'),
            _msg('z5', 'Đức', '1'),
            _msg('z-new', 'Hoàng Văn Thụ', '1'),
            _msg('z8', 'Phạm Hoàng Long', '1'),
            _msg('z9', '🌸 Lan', '1'),
          ]);
          await _settle(t, team, rounds: 10);
          await t.pumpAndSettle();
          final status = _shownContaining('Đã nhận vote:');
          expect(status, findsOneWidget);
          final full = t.widget<Text>(status).data!;
          expect(full, startsWith('Đủ người, không nhận: Phạm Hoàng Long, 🌸 Lan · '));
          expect(t.getSize(box(status)).height, height, reason: 'khung giữ nguyên chiều cao');

          final p = t.renderObject<RenderParagraph>(
              find.descendant(of: status, matching: find.byType(RichText)));
          if (bold) expect(p.text.style?.fontWeight, FontWeight.bold, reason: 'vẽ bằng chữ đậm');
          final line = p.getFullHeightForCaret(const TextPosition(offset: 0));
          final room = height - p.size.height;
          expect(p.didExceedMaxLines && room >= line - 0.5, isFalse,
              reason: 'câu bị cắt "…" mà bên dưới còn trống ${room.toStringAsFixed(1)}pt đã chừa');
          // Ký tự cuối còn vẽ được (góc dưới phải của đoạn chữ đang hiện).
          final shownTo = p.getPositionForOffset(Offset(p.size.width, p.size.height - 1)).offset;
          expect(shownTo, greaterThanOrEqualTo(full.indexOf('🌸 Lan') + '🌸 Lan'.length),
              reason: 'người bị từ chối vì đủ người bị cắt sau "…"');

          expect(t.getRect(sync), syncAt, reason: 'hàng nút bot xê dịch');
          final after = _rowTops(t);
          final moved = {
            for (final k in before.keys)
              if (after.containsKey(k) && (after[k]! - before[k]!).abs() > 0.5)
                k: (after[k]! - before[k]!).toStringAsFixed(1),
          };
          expect(moved, isEmpty, reason: 'các dòng xê dịch (pt): $moved');
          await _leave(t);
        }, zalo.client);
      }, variant: ios);
    }

    for (final (device, scale) in [
      (Device.se, 1.0),
      (Device.iphone15, 1.0),
      (_proMax, 1.0),
      (Device.iphone15, 1.35),
    ]) {
      testWidgets('${device.name} chữ x$scale: gửi vote qua bot xong, nhãn thành "Gửi lại vote qua bot": '
          'hàng nút bot không xếp lại, thẻ tiền sân và các dòng bên dưới không xê dịch', (t) async {
        final zalo = _FakeZalo();
        await http.runWithClient(() async {
          useDevice(t, device, textScale: scale);
          final team = await FakeTeam.create(t, settings: _webhook);
          await _open(t, team);
          final sync = t.getRect(_button('Đồng bộ ngay'));
          final court = t.getRect(_button('Nhập / sửa'));
          final rows = _rowTops(t);
          await t.tap(find.text('Gửi vote qua bot'));
          await _settle(t, team, rounds: 8);
          await t.pumpAndSettle();
          expect(_shown('Gửi lại vote qua bot'), findsOneWidget);
          expect(t.getRect(_button('Đồng bộ ngay')), sync);
          expect(t.getRect(_button('Nhập / sửa')), court);
          expect(_rowTops(t), rows);
        }, zalo.client);
      }, variant: ios);
    }
  });

  group('bố cục: thông báo, hộp người đính kèm, chữ rất lớn', () {
    for (final scale in [1.0, 1.35]) {
      testWidgets('iPhone 15 chữ x$scale, mất mạng: tích tên cuối danh sách, thông báo "Đã lưu trên máy" '
          'hiện ra mà ô tích dòng cuối vẫn kéo lên được trên thông báo, bấm trúng', (t) async {
        useDevice(t, Device.iphone15, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team);
        final position = t.state<ScrollableState>(verticalList()).position;
        position.jumpTo(position.maxScrollExtent);
        await t.pumpAndSettle();
        team.goOffline();
        await t.tap(find.text('Phạm Hoàng Long'));
        await t.pump();
        await _settle(t, team);
        await t.pump(const Duration(seconds: 9));
        await _frames(t, count: 6);
        expect(find.text(savedOnDevice), findsOneWidget);
        position.jumpTo(position.maxScrollExtent);
        await _frames(t, count: 4);
        // Ô tích của dòng tên thấp nhất trên màn.
        final boxes = find.byType(Checkbox).evaluate().toList()
          ..sort((a, b) => t.getTopLeft(find.byElementPredicate((e) => e == a)).dy.compareTo(
              t.getTopLeft(find.byElementPredicate((e) => e == b)).dy));
        final last = find.byElementPredicate((e) => e == boxes.last);
        expect(t.getCenter(last).dy, lessThan(t.getRect(find.byType(SnackBar)).top),
            reason: 'thông báo che ô tích dòng cuối');
        expect(_reachable(t, last), isTrue);
        team.goOnline();
        await _settle(t, team);
      }, variant: ios);
    }

    testWidgets('iPhone 15, mất mạng: chốt danh sách xong sang Tổng kết kèm thông báo "Đã lưu trên máy": '
        'nút "Gửi tổng kết lên Zalo" ở cuối vẫn kéo lên được trên thông báo, bấm trúng', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      team.goOffline();
      await t.tap(find.text('Chốt danh sách'));
      await _frames(t);
      await t.tap(find.text('Chốt'));
      await _frames(t);
      await _settle(t, team);
      await t.pump(const Duration(seconds: 9));
      await _frames(t);
      expect(_tabIndex(t), 2);
      expect(find.text(savedOnDevice), findsOneWidget);
      final position = t.state<ScrollableState>(verticalList()).position;
      position.jumpTo(position.maxScrollExtent);
      await _frames(t, count: 4);
      final send = _button('Gửi tổng kết lên Zalo');
      expect(t.getRect(send).bottom, lessThanOrEqualTo(t.getRect(find.byType(SnackBar)).top));
      expect(_reachable(t, send), isTrue);
      team.goOnline();
      await _settle(t, team);
    }, variant: ios);

    for (final (device, scale, admin) in [
      (Device.se, 2.0, true),
      (Device.se, 2.0, false),
      (Device.se, 2.35, true),
      (Device.iphone15, 2.76, true),
    ]) {
      testWidgets('${device.name} chữ x$scale, ${admin ? 'quản lý' : 'người thường'}: hộp người đính kèm '
          'của tên dài 4 chữ: hàng −/n/+ thấy trọn ngay khi mở, chạm "+" trúng "+" (không trúng Xong)',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t, admin: admin);
        await _open(t, team);
        const name = 'Nguyễn Thị Phương Thảo';
        await t.scrollUntilVisible(_companion(name), 150, scrollable: verticalList());
        await t.pumpAndSettle();
        await t.tap(_companion(name));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final view = t.getRect(
            find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first);
        for (final tip in ['Bớt 1 người đính kèm', 'Thêm 1 người đính kèm']) {
          final r = t.getRect(_iconButton(tip));
          expect(r.top, greaterThanOrEqualTo(view.top - 0.5), reason: tip);
          expect(r.bottom, lessThanOrEqualTo(view.bottom + 0.5), reason: tip);
        }
        final plus = _iconButton('Thêm 1 người đính kèm');
        expect(_reachable(t, plus), isTrue);
        expect(find.textContaining('Đi cùng $name.'), findsOneWidget, reason: 'tên nói một lần');
        await t.tap(plus);
        await t.pump();
        expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('1')), findsOneWidget);
        await t.tap(find.text('Huỷ'));
        await t.pumpAndSettle();
      }, variant: ios);
    }

    for (final scale in [2.35, 2.76, 3.12]) {
      testWidgets('iPhone SE chữ x$scale: thẻ tiền sân, "450.000đ" nằm trọn một dòng (không bẻ thành '
          '"450.00" / "0đ"); nút "Nhập / sửa" xuống dòng riêng, trong thẻ, bấm được', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        await _open(t, team);
        final fee = find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == 'Tiền sân: 450.000đ');
        await t.scrollUntilVisible(fee, 200, scrollable: verticalList());
        await t.pumpAndSettle();
        final p = t.renderObject<RenderParagraph>(fee);
        final number = TextPainter(
            text: TextSpan(text: '450.000đ', style: (p.text as TextSpan).style),
            textDirection: TextDirection.ltr,
            textScaler: p.textScaler)
          ..layout();
        expect(p.size.width, greaterThanOrEqualTo(number.width - 0.5),
            reason: 'chỗ cho chữ ${p.size.width}pt hẹp hơn con số (${number.width}pt)');
        number.dispose();
        final edit = _button('Nhập / sửa');
        await t.scrollUntilVisible(edit, 100, scrollable: verticalList());
        await t.pumpAndSettle();
        final card = find.ancestor(of: edit, matching: find.byType(Card));
        expect(t.getRect(edit).top, greaterThanOrEqualTo(t.getRect(fee).bottom - 0.5),
            reason: 'nút ở dòng riêng dưới số tiền');
        expect(t.getRect(edit).right, lessThanOrEqualTo(t.getRect(card).right));
        expect(_reachable(t, edit), isTrue);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('iPhone SE chữ thường: thẻ tiền sân giữ bố cục cũ, nút "Nhập / sửa" cùng hàng số tiền',
        (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      final fee = find.text('Tiền sân: 450.000đ');
      final edit = _button('Nhập / sửa');
      expect((t.getCenter(edit).dy - t.getCenter(fee).dy).abs(), lessThan(2));
      expect(t.getRect(edit).left, greaterThanOrEqualTo(t.getRect(fee).right - 0.5));
    }, variant: ios);

    for (final device in [Device.se, Device.iphone15]) {
      testWidgets('${device.name} chữ trợ năng lớn nhất (x3.12): tab Nước, tên người, số tiền và nhãn loại '
          'nước không bị bẻ giữa chữ; chai đầu tiên không làm thẻ nào xê dịch', (t) async {
        useDevice(t, device, textScale: 3.12);
        final team = await FakeTeam.create(t);
        await _open(t, team);
        await t.tap(find.text('Nước'));
        await t.pumpAndSettle();
        final position = t.state<ScrollableState>(verticalList()).position;
        final broken = <String>{};
        while (true) {
          for (final e in find.byType(RichText).evaluate()) {
            if (_hidden(e)) continue;
            final w = e.widget as RichText;
            if (w.maxLines != null || !w.softWrap) continue;
            final p = e.renderObject! as RenderParagraph;
            if (!p.attached || !p.hasSize) continue;
            if (p.getMinIntrinsicWidth(double.infinity) > p.size.width + 0.5) {
              broken.add('"${p.text.toPlainText()}" rộng ${p.size.width.toStringAsFixed(1)}pt');
            }
          }
          if (position.pixels >= position.maxScrollExtent) break;
          position.jumpTo(math.min(position.pixels + 300, position.maxScrollExtent));
          await t.pumpAndSettle();
        }
        expect(t.takeException(), isNull);
        expect(broken, isEmpty, reason: broken.join('\n'));

        const name = 'Nguyễn Thị Phương Thảo';
        final plus = _iconButton('Thêm 1 Revive cho $name');
        await _reveal(t, plus, delta: -300);
        final before = _cardTops(t);
        final target = t.getCenter(plus);
        await t.tapAt(target);
        await _settle(t, team);
        await t.pumpAndSettle();
        expect(_cardTops(t), before);
        expect(t.getCenter(plus), target);
        expect(_shown('-12.000đ'), findsOneWidget);
      }, variant: ios);
    }

    testWidgets('iPhone 15 chữ thường: tab Nước giữ bố cục cũ (số tiền cuối hàng tên, nhãn loại nước cùng '
        'hàng với −/+)', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await _open(t, team);
      await t.tap(find.text('Nước'));
      await t.pumpAndSettle();
      final plus = _iconButton(_plusAn);
      await t.tap(plus);
      await _settle(t, team);
      await t.pumpAndSettle();
      final amount = _shown('-12.000đ');
      expect((t.getCenter(amount).dy - t.getCenter(find.text('An')).dy).abs(), lessThan(2));
      final label = find.text('Revive (12.000đ)').first;
      expect((t.getCenter(label).dy - t.getCenter(plus).dy).abs(), lessThan(2));
    }, variant: ios);

    // Tiền sân 1.250.000đ, có nước, có người nộp quỹ 2 triệu (số dư 7 chữ số).
    for (final (device, scale) in [
      (Device.se, 1.0),
      (Device.se, 2.76),
      (Device.se, 3.12),
      (Device.iphone15, 3.12),
    ]) {
      final stacked = device.size.width < 16 * 14 * scale;
      final where = stacked ? 'xuống dưới tên' : 'ở cuối dòng';
      testWidgets('${device.name} chữ x$scale: tab Tổng kết, số bị trừ $where (chữ đậm ≥ 14, không '
          'phóng quá cỡ cuối dòng); "còn <số dư>" nằm trọn một dòng, không chữ nào bị bẻ giữa từ, '
          'giữa số', (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t, extra: (db, team) async {
          await team.collection('sessions').doc('s1').update({
            'courtFee': 1250000,
            'drinks': {
              'p0': {'d1': 2, 'd2': 1},
              'p3': {'d3': 12},
            },
            'drinkPrices': {'d1': 12000, 'd2': 8000, 'd3': 15000},
          });
          await team.collection('ledger').add({
            'playerId': 'p4',
            'amount': 2000000,
            'type': 'deposit',
            'note': 'Nộp quỹ',
            'date': Timestamp.now(),
            'createdAt': Timestamp.now(),
          });
        });
        await _open(t, team);
        // Thanh tab cuộn ngang ở chữ lớn: chuyển tab bằng bộ điều khiển của nó.
        t.widget<TabBar>(find.byType(TabBar)).controller!.index = 2;
        await t.pumpAndSettle();
        final tab = find.byKey(const PageStorageKey<String>('tab-tong-ket'));
        final list = find.descendant(of: tab, matching: find.byType(Scrollable)).first;
        final position = t.state<ScrollableState>(list).position;
        final screen = Offset.zero & Size(device.size.width, device.size.height);
        final amounts = find.descendant(of: tab, matching: find.byType(ListTrailing));
        final rows = <String>{};
        var bigBalance = false;
        while (true) {
          for (final e in amounts.evaluate()) {
            final amount = find.descendant(
                of: find.byElementPredicate((x) => x == e), matching: find.byType(Text));
            final row = find.ancestor(of: amount, matching: find.byType(ListTile)).first;
            final tile = t.widget<ListTile>(row);
            rows.add((tile.title! as Text).data!);
            final under = find.descendant(of: find.byWidget(tile.subtitle!), matching: amount);
            expect(under.evaluate().isNotEmpty, stacked, reason: 'số bị trừ dưới tên');
            expect(tile.trailing == null, stacked);
            final style = DefaultTextStyle.of(amount.evaluate().single)
                .style
                .merge(t.widget<Text>(amount).style);
            expect(style.fontSize, greaterThanOrEqualTo(14));
            expect(style.fontWeight, FontWeight.bold);
          }
          // Mọi chữ đang thấy: không đoạn nào hẹp hơn từ dài nhất của nó.
          for (final e in find.descendant(of: tab, matching: find.byType(RichText)).evaluate()) {
            if (_hidden(e)) continue;
            final p = e.renderObject! as RenderParagraph;
            if (!(p.localToGlobal(Offset.zero) & p.size).overlaps(screen)) continue;
            final text = p.text.toPlainText();
            expect(p.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(p.size.width + 0.5),
                reason: '"$text" bị bẻ giữa chữ ở bề ngang ${p.size.width}pt');
            if (text.startsWith('còn ')) {
              expect(p.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(p.size.width + 0.5),
                  reason: '"$text" phải nằm trọn một dòng ("còn" không rời số dư)');
              if (text == 'còn 2.218.334đ') bigBalance = true;
            }
          }
          if (position.pixels >= position.maxScrollExtent) break;
          position.jumpTo(math.min(position.pixels + 200, position.maxScrollExtent));
          await t.pumpAndSettle();
        }
        expect(rows, containsAll(['An', 'Nguyễn Thị Phương Thảo', 'Trần Đức Minh Khôi']));
        expect(bigBalance, isTrue, reason: 'đã thấy số dư 7 chữ số');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });
}
