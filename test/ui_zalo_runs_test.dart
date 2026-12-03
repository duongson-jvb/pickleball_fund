// Zalo Bot, "Tìm nhóm" bấm nhiều lần liền lúc mạng yếu: dòng trạng thái báo
// đúng việc lưu vote của TỪNG lần. Kết quả lưu về muộn của lần trước không
// được báo thay cho lần sau, kể cả khi hai lần nhận cùng số tin (dòng trạng
// thái giống hệt nhau). Còn lần nào chưa lưu xong vote thì còn dặn đừng tắt
// app: Zalo không gửi lại tin đã trao, tắt app lúc đó là mất vote. Dòng trạng
// thái không còn dặn (đã rời màn, dòng đang báo việc khác) thì dải dưới cùng
// màn hình dặn thay. Lưu hỏng về muộn thì dòng đổi sang câu ngắn, không cao lên.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pickleball_fund/screens/settings/zalo_bot_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

const _bot = {'zaloBotToken': 'tok-123', 'zaloBotName': 'Bot PB'};

const _listening = 'Đang lắng nghe 25 giây... Hãy vào nhóm Zalo, gõ @Bot PB và gửi.';
const _none = 'Không nhận được tin nào. Kiểm tra bot đã được mời vào nhóm và thử lại.';
String _received(int n) => 'Nhận được $n tin. Chọn nhóm bên dưới.';

const _waiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. App sẽ lưu tiếp khi có '
    'mạng (đừng tắt app).';
const _earlierWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin nhận trước đó. App sẽ '
    'lưu tiếp khi có mạng (đừng tắt app).';
const _bothWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này và các tin nhận trước '
    'đó. App sẽ lưu tiếp khi có mạng (đừng tắt app).';
const _saved = '✅ Đã lưu xong vote trong các tin này.';
const _earlierSaved = '✅ Đã lưu xong vote trong các tin nhận trước đó.';
const _bothSaved = '✅ Đã lưu xong vote trong các tin này và các tin nhận trước đó.';

/// Câu ngắn thay câu ⏳ ngay tại chỗ khi lưu vote hỏng về muộn.
const _failed = '❌ Chưa lưu được vote trong các tin này.';
const _earlierFailed = '❌ Chưa lưu được vote trong các tin nhận trước đó.';
const _bothFailed = '❌ Chưa lưu được vote trong các tin này và các tin nhận trước đó.';

/// Lời dặn ở dải dưới cùng màn hình khi dòng trạng thái không còn dặn.
const _stripText = 'Mạng yếu, đang lưu vote từ Zalo… Đừng tắt app.';

/// Máy chủ không trả lời (friendlyError của lỗi 'unavailable').
const _noServer = 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';

/// Thanh thông báo lỗi cụ thể khi lưu vote hỏng về muộn.
const _ownError = 'Chưa lưu được vote trong các tin vừa nhận: $_noServer';
const _earlierError = 'Chưa lưu được vote trong các tin nhận trước đó: $_noServer';
const _goneError = 'Chưa lưu được vote trong các tin nhận từ Zalo: $_noServer';

/// Các cỡ chữ đo: x1.0 tới AX5 (x3.12).
const _scales = [1.0, 1.1, 1.24, 1.35, 1.5, 1.65, 1.8, 2.0, 2.35, 2.76, 3.12];

final _unavailable = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

/// Một tin nhắn trong nhóm Zalo (kết quả getUpdates), gửi lúc [at].
Map<String, dynamic> _msg(String fromId, String name, String text, DateTime at) => {
      'event_name': 'message.text.received',
      'message': {
        'message_id': 'msg-$fromId-${at.millisecondsSinceEpoch}',
        'from': {'id': fromId, 'display_name': name},
        'chat': {'id': 'g1', 'chat_type': 'GROUP'},
        'text': text,
        'date': at.millisecondsSinceEpoch,
      },
    };

/// Zalo giả: getUpdates chờ 2 giây (long polling) rồi trả [updates]; đặt
/// [unreachable] thì như mất mạng tới Zalo.
class _Zalo {
  final calls = <String>[];
  List<Map<String, dynamic>> updates = const [];
  bool unreachable = false;

  http.Client client() => MockClient((req) async {
        final method = req.url.pathSegments.last;
        calls.add(method);
        if (method == 'getUpdates') {
          await Future<void>.delayed(const Duration(seconds: 2));
          if (unreachable) throw http.ClientException('offline');
          return _ok(updates);
        }
        if (method == 'sendMessage') return _ok({'message_id': 'm${calls.length}'});
        if (method == 'getMe') {
          return _ok({'id': 'b1', 'display_name': 'Bot PB', 'can_join_groups': true});
        }
        return _ok(true);
      });

  static http.Response _ok(Object result) => http.Response(
      jsonEncode({'ok': true, 'result': result}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});
}

/// Firestore thật trên iPhone lúc mạng yếu: lệnh ghi thẳng (nhớ nhóm Zalo, nhớ
/// Zalo id) vào bộ nhớ máy NGAY nhưng chỉ xong khi máy chủ xác nhận, máy chủ
/// xác nhận đúng thứ tự gửi; ghi vote là giao dịch, cần máy chủ.
class _NetRepo extends TeamRepository {
  _NetRepo(super.teamId, {super.firestore}) {
    sendBatch = FakeTeam.fakeSend;
  }

  bool offline = false;
  final _acks = <Completer<void>>[];

  /// Giao dịch ghi vote của người chơi (theo id) chờ tới khi mục này xong:
  /// có mạng lại, hai giao dịch cùng sửa buổi B1 thì giao dịch sau phải đọc
  /// lại, thử lại. Có lỗi trong [txErrors] thì giao dịch đó hỏng.
  final txHolds = <String, Completer<void>>{};
  final txErrors = <String, Object>{};

  /// Giao dịch ghi vote đã bắt đầu (id người chơi).
  final txStarted = <String>[];

  Future<void> _direct(Future<void> Function() write) async {
    final landed = write(); // vào bộ nhớ máy ngay
    if (!offline) return landed;
    final ack = Completer<void>();
    _acks.add(ack);
    await landed;
    await ack.future; // máy chủ xác nhận
  }

  /// Có mạng lại: máy chủ xác nhận các lệnh đang chờ theo đúng thứ tự gửi.
  void online() {
    offline = false;
    for (final a in _acks) {
      if (!a.isCompleted) a.complete();
    }
    _acks.clear();
  }

  @override
  Future<void> updateSettings(Map<String, dynamic> data) =>
      _direct(() => super.updateSettings(data));

  @override
  Future<void> updatePlayer(String id, Map<String, dynamic> data) =>
      _direct(() => super.updatePlayer(id, data));

  @override
  Future<bool> updateVotingSessionFields(String id, Map<String, dynamic> data) async {
    for (final key in data.keys.where((k) => k.startsWith('votes.'))) {
      final pid = key.substring('votes.'.length);
      txStarted.add(pid);
      final hold = txHolds[pid];
      if (hold != null) await hold.future;
      final error = txErrors[pid];
      if (error != null) throw error;
    }
    return super.updateVotingSessionFields(id, data);
  }
}

Future<(_NetRepo, TeamStore)> _over(WidgetTester t, FakeTeam seed) async {
  late _NetRepo repo;
  late TeamStore store;
  await t.runAsync(() async {
    repo = _NetRepo(FakeTeam.teamId, firestore: seed.db);
    store = TeamStore(repo, auth: FakeAuth());
    bool loading() =>
        store.players.isEmpty || store.sessions.isEmpty || store.settings.zaloBotToken.isEmpty;
    for (var i = 0; i < 50 && loading(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return (repo, store);
}

/// Giống lib/main.dart (theme, tiếng Việt, dải dặn đừng tắt app dưới cùng),
/// trên [store] riêng của test.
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

/// Cho Firestore giả chạy xong các lệnh đang chờ rồi vẽ lại.
Future<void> _settle(WidgetTester t, {int rounds = 6}) async {
  for (var r = 0; r < rounds; r++) {
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
  }
  await t.pumpAndSettle();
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

/// Chữ có phải của dòng trạng thái "Tìm nhóm" không (cả chế độ webhook).
bool _isStatus(String d) => [
      _listening,
      _none,
      'Nhận được ',
      '❌ ',
      'Chưa thấy tin nào qua webhook',
      'Đã có ',
    ].any(d.startsWith);

/// Dòng trạng thái đang HIỆN (bỏ bản ẩn giữ chỗ), kể cả khi đã cuộn khuất.
String _status(WidgetTester t) {
  final shown = find
      .byElementPredicate(
          (e) => e.widget is Text && _isStatus((e.widget as Text).data ?? '') && !_hidden(e),
          skipOffstage: false)
      .evaluate()
      .map((e) => (e.widget as Text).data!)
      .toList();
  expect(shown, hasLength(1), reason: 'đúng một dòng trạng thái đang hiện: $shown');
  return shown.single;
}

/// Các chữ của dòng trạng thái: bản ẩn giữ chỗ (các chữ cũ của dòng, khi dòng
/// đổi ngay tại chỗ) và chữ đang hiện.
(List<String>, String) _lineTexts(WidgetTester t) => (
      [
        for (final e in find
            .byElementPredicate(
                (e) => e.widget is Text && _isStatus((e.widget as Text).data ?? '') && _hidden(e),
                skipOffstage: false)
            .evaluate())
          (e.widget as Text).data!,
      ],
      _status(t),
    );

/// Chữ đang hiện ở dải dặn đừng tắt app dưới cùng màn hình; null: không có dải.
String? _strip(WidgetTester t) {
  final strips = t.widgetList<SlowSaveStrip>(find.byType(SlowSaveStrip)).toList();
  expect(strips.length, lessThanOrEqualTo(1));
  return strips.isEmpty ? null : strips.single.text;
}

/// Đo như dòng trạng thái của màn Zalo Bot (chữ thân màn, bề ngang màn trừ lề
/// 16 hai bên) ở iPhone SE và iPhone 15, mọi cỡ chữ x1.0–x3.12, có và không có
/// Chữ đậm: chữ [now] vừa thay ngay tại chỗ không được cao hơn chữ cao nhất
/// trong [before] (các chữ trước của dòng, bản giữ chỗ). Cao hơn là dòng trạng
/// thái cao lên, thẻ nhóm bên dưới bị đẩy xuống dưới ngón tay. Dựng một cây
/// cho mọi cấu hình, thay cây đang có: gọi ở cuối test.
Future<void> _expectNeverTaller(WidgetTester t, List<String> before, String now) async {
  expect(before, isNotEmpty, reason: 'tiền đề: dòng đã đổi ngay tại chỗ (có bản giữ chỗ)');
  final configs = [
    for (final device in [Device.se, Device.iphone15])
      for (final bold in [false, true])
        for (final scale in _scales) (device: device, bold: bold, scale: scale),
  ];
  final texts = [...before, now];
  await t.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(),
    locale: const Locale('vi', 'VN'),
    supportedLocales: const [Locale('vi', 'VN'), Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, c) in configs.indexed)
              Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(c.scale), boldText: c.bold),
                  child: SizedBox(
                    width: c.device.size.width - 32,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (j, text) in texts.indexed) Text(text, key: ValueKey((i, j))),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  ));
  final grown = <String>[];
  for (final (i, c) in configs.indexed) {
    double height(int j) => t.getSize(find.byKey(ValueKey((i, j)), skipOffstage: false)).height;
    final keep = [for (var j = 0; j < before.length; j++) height(j)].reduce(math.max);
    final h = height(before.length);
    if (h > keep + 0.5) {
      grown.add('${c.device.name} x${c.scale}${c.bold ? ' chữ đậm' : ''}: '
          '+${(h - keep).toStringAsFixed(1)}pt');
    }
  }
  expect(grown, isEmpty, reason: 'dòng trạng thái cao lên khi đổi sang "$now"');
}

/// Trang trước màn Zalo Bot (như Cài đặt): nút "Mở" mở màn Zalo Bot.
Widget _launcher() => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.push(
                context, MaterialPageRoute<void>(builder: (_) => const ZaloBotScreen())),
            child: const Text('Mở'),
          ),
        ),
      ),
    );

/// Rời màn Zalo Bot (nút quay lại).
Future<void> _leave(WidgetTester t) async {
  t.state<NavigatorState>(find.byType(Navigator)).pop();
  await t.pumpAndSettle();
  expect(find.byType(ZaloBotScreen), findsNothing, reason: 'tiền đề: đã rời màn');
}

/// Số chỗ VoiceOver đọc được câu dặn "đừng tắt app".
int _warnings(WidgetTester t) =>
    find.semantics.byLabel(RegExp('đừng tắt app')).evaluate().length;

Finder _snack(String text) =>
    find.descendant(of: find.byType(SnackBar), matching: find.text(text));

/// Thẻ nhóm Zalo phát hiện được (nhóm g1).
Finder get _card => find.ancestor(
    of: find.textContaining('Nhóm · tin gần nhất từ', skipOffstage: false),
    matching: find.byType(Card));

/// Như người dùng sắp chạm chọn nhóm: kéo vừa đủ thấy trọn thẻ nhóm (kéo
/// ngay, không hoạt ảnh: dùng được cả lúc nút "Tìm nhóm" đang quay).
Future<Rect> _showCard(WidgetTester t) async {
  await Scrollable.ensureVisible(t.element(_card),
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
  await t.pump();
  return t.getRect(_card);
}

/// Bấm "Tìm nhóm" (kéo tới nút nếu đang khuất), Zalo trả tin sau 2 giây, rồi
/// đợi qua mốc 8 giây lưu vote.
Future<void> _findGroups(WidgetTester t) async {
  final button = find.text('Tìm nhóm');
  if (button.evaluate().isEmpty) {
    // Chữ rất lớn: nút nằm dưới mép màn lúc mới mở.
    await t.scrollUntilVisible(button, 100, scrollable: verticalList());
  }
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pump();
  await t.pump(const Duration(seconds: 3));
  await t.pump(const Duration(seconds: 8));
  await t.pumpAndSettle();
}

/// Mở màn Zalo Bot ở chế độ app tự hỏi Zalo, máy quản trị, mạng yếu (lệnh ghi
/// vào máy, máy chủ chưa xác nhận).
Future<(FakeTeam, _NetRepo)> _open(WidgetTester t, Device device, double scale) async {
  useDevice(t, device, textScale: scale);
  final seed = await FakeTeam.create(t, settings: _bot);
  final (repo, store) = await _over(t, seed);
  await t.pumpWidget(_app(store, const ZaloBotScreen()));
  await _settle(t, rounds: 1);
  final s1 = await seed.session(t, 's1');
  expect(s1.votes['p2'], isFalse, reason: 'dữ liệu mẫu: Cường đang "không đi" B1');
  expect(s1.votes.containsKey('p5'), isFalse, reason: 'dữ liệu mẫu: Đức chưa vote B1');
  repo.offline = true;
  return (seed, repo);
}

void main() {
  setUpAll(loadAppFonts);

  final t0 = DateTime.now();
  final cuong = _msg('z2', 'Cường', 'B1 1', t0);
  final duc = _msg('z5', 'Đức', 'B1 1', t0.add(const Duration(seconds: 20)));
  final anh = _msg('z6', 'Ánh', 'B1 1', t0.add(const Duration(seconds: 21)));

  group('"Tìm nhóm" hai lần liền, cả hai quá 8 giây chưa lưu xong vote', () {
    // iPhone 15 x1.65: câu ⏳ của "các tin nhận trước đó" dài hơn câu của "các
    // tin này" một dòng (đổi qua lại là thẻ nhóm nhảy nếu không giữ chỗ đúng).
    for (final (device, scale) in [
      (Device.iphone15, 1.0),
      (Device.se, 1.35),
      (Device.iphone15, 1.65),
    ]) {
      for (final count in [1, 2]) {
        for (final firstDone in [1, 2]) {
          final lastDone = 3 - firstDone;
          testWidgets(
              '${device.name}, chữ x$scale, lần 1: 1 tin, lần 2: $count tin'
              '${count == 1 ? ' (dòng trạng thái giống hệt lần 1)' : ''}; có mạng lại, lần '
              '$firstDone lưu xong trước: lần $lastDone chưa lưu xong thì vẫn dặn đừng tắt app '
              '(chữ và VoiceOver), không báo "đã lưu xong"; lưu xong cả hai mới báo, ngay tại '
              'chỗ, thẻ nhóm không xê dịch', (t) async {
            final zalo = _Zalo()..updates = [cuong];
            await http.runWithClient(() async {
              final semantics = t.ensureSemantics();
              final (seed, repo) = await _open(t, device, scale);
              await _findGroups(t);
              expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề lần 1');

              zalo.updates = [duc, if (count == 2) anh];
              await _findGroups(t);
              expect(zalo.calls.where((c) => c == 'getUpdates'), hasLength(2));
              expect(_status(t), '${_received(count)}\n$_bothWaiting',
                  reason: 'cả tin lần này lẫn tin lần 1 đều chưa lưu xong');
              expect(_warnings(t), 1, reason: 'tiền đề: VoiceOver đọc câu dặn');
              final card = await _showCard(t);

              // Có mạng lại: máy chủ nhận các lệnh ghi theo thứ tự gửi; giao dịch
              // ghi vote của lần [lastDone] xong sau (phải thử lại vì cùng sửa B1).
              final lastVoter = lastDone == 1 ? 'p2' : 'p5';
              final hold = repo.txHolds[lastVoter] = Completer<void>();
              repo.online();
              await _settle(t);
              final mid = await seed.session(t, 's1');
              expect(repo.txStarted, contains(lastVoter), reason: 'tiền đề: đang ghi lần sau');
              if (firstDone == 1) {
                expect(mid.votes['p2'], isTrue, reason: 'tiền đề: vote của Cường (lần 1) đã lưu');
                expect(mid.votes['p5'], isNull, reason: 'tiền đề: vote của Đức (lần 2) chưa lưu');
                expect(_status(t), '${_received(count)}\n$_waiting',
                    reason: 'vote trong tin lần 2 chưa lưu mà màn báo đã lưu xong');
              } else {
                expect(mid.votes['p5'], isTrue, reason: 'tiền đề: vote của Đức (lần 2) đã lưu');
                expect(mid.votes['p2'], isFalse, reason: 'tiền đề: vote của Cường chưa lưu');
                expect(_status(t), '${_received(count)}\n$_earlierWaiting',
                    reason: 'tin lần này đã lưu xong, tin nhận trước đó thì chưa');
              }
              expect(_warnings(t), 1, reason: 'VoiceOver vẫn phải đọc câu dặn đừng tắt app');
              expect(t.getRect(_card), card, reason: 'thẻ nhóm xê dịch dưới ngón tay');

              hold.complete();
              await _settle(t);
              final done = await seed.session(t, 's1');
              expect(done.votes['p2'], isTrue);
              expect(done.votes['p5'], isTrue);
              if (count == 2) expect(done.votes['p6'], isTrue);
              expect(_status(t), '${_received(count)}\n$_bothSaved');
              expect(_warnings(t), 0, reason: 'VoiceOver không được đọc câu cũ (bản giữ chỗ)');
              expect(t.getRect(_card), card, reason: 'thẻ nhóm xê dịch dưới ngón tay');
              expect(find.byType(SnackBar), findsNothing);
              expect(t.takeException(), isNull);
              semantics.dispose();
            }, zalo.client);
          }, variant: ios);
        }
      }
    }

    testWidgets(
        'iPhone 15, cùng số tin: lần 1 lưu xong, lần 2 rồi hỏng: không có lúc nào báo "đã lưu '
        'xong"; câu dặn đổi ngay tại chỗ sang câu báo hỏng ngắn, lỗi cụ thể ở thanh thông báo',
        (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await _open(t, Device.iphone15, 1);
        await _findGroups(t);
        zalo.updates = [duc];
        await _findGroups(t);
        final card = await _showCard(t);
        final hold = repo.txHolds['p5'] = Completer<void>();
        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isTrue, reason: 'tiền đề');
        expect(_status(t), '${_received(1)}\n$_waiting');

        repo.txErrors['p5'] = _unavailable;
        hold.complete();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p5'], isNull);
        expect(_status(t), '${_received(1)}\n$_failed');
        expect(_snack(_ownError), findsOneWidget, reason: 'lỗi cụ thể báo lúc hỏng');
        expect(t.getRect(_card), card);
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    for (final bothFail in [false, true]) {
      testWidgets(
          'iPhone 15, cùng số tin: lần 1 hỏng lúc lần 2 còn đang lưu: không đè dòng của lần 2 '
          '(còn dặn đừng tắt app), báo lỗi lần 1 bằng thanh thông báo; lần 2 '
          '${bothFail ? 'cũng hỏng' : 'lưu xong'}: dòng trạng thái báo hỏng (câu ngắn) '
          '${bothFail ? 'của cả hai' : 'của lần 1'}; thẻ nhóm không xê dịch', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await _open(t, Device.iphone15, 1);
          await _findGroups(t);
          zalo.updates = [duc];
          await _findGroups(t);
          final card = await _showCard(t);
          final first = repo.txHolds['p2'] = Completer<void>();
          final second = repo.txHolds['p5'] = Completer<void>();
          repo.txErrors['p2'] = _unavailable;
          repo.online();
          await _settle(t);
          expect(repo.txStarted, containsAll(['p2', 'p5']), reason: 'tiền đề');

          first.complete();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: lần 1 hỏng');
          expect(_status(t), '${_received(1)}\n$_waiting',
              reason: 'lỗi của lần 1 đè lên dòng của lần 2 (vote của Đức còn đang lưu)');
          expect(_warnings(t), 1);
          expect(_snack(_earlierError), findsOneWidget);
          expect(t.getRect(_card), card);

          if (bothFail) repo.txErrors['p5'] = _unavailable;
          second.complete();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p5'], bothFail ? isNull : isTrue);
          expect(_status(t), '${_received(1)}\n${bothFail ? _bothFailed : _earlierFailed}');
          if (bothFail) expect(_snack(_ownError), findsOneWidget, reason: 'lỗi của lần 2');
          expect(_warnings(t), 0);
          expect(t.getRect(_card), card, reason: 'thẻ nhóm xê dịch dưới ngón tay');
          expect(t.takeException(), isNull);
          semantics.dispose();
        }, zalo.client);
      }, variant: ios);
    }
  });

  group('lần trước chưa lưu xong vote: lần sau vẫn dặn đừng tắt app', () {
    for (final failLater in [false, true]) {
      testWidgets(
          'iPhone 15: lần sau không nhận được tin nào (xong ngay): dòng "Không nhận được tin '
          'nào" kèm câu dặn của tin nhận trước đó; tin đó '
          '${failLater ? 'lưu hỏng thì báo hỏng (câu ngắn, lỗi cụ thể ở thanh thông báo)' : 'lưu '
              'xong thì báo đã lưu'} ngay tại chỗ', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await _open(t, Device.iphone15, 1);
          await _findGroups(t);
          zalo.updates = const [];
          await _findGroups(t);
          expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: chưa lưu');
          expect(_status(t), '$_none\n$_earlierWaiting');
          expect(_warnings(t), 1);
          final card = await _showCard(t);

          if (failLater) repo.txErrors['p2'] = _unavailable;
          repo.online();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], failLater ? isFalse : isTrue);
          expect(_status(t), '$_none\n${failLater ? _earlierFailed : _earlierSaved}');
          expect(_warnings(t), 0);
          expect(t.getRect(_card), card, reason: 'thẻ nhóm xê dịch dưới ngón tay');
          if (failLater) {
            expect(_snack(_earlierError), findsOneWidget, reason: 'lỗi cụ thể báo lúc hỏng');
          } else {
            expect(find.byType(SnackBar), findsNothing);
          }
          expect(t.takeException(), isNull);
          semantics.dispose();
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets(
        'iPhone 15: dòng trạng thái đã sang việc khác (bấm "Kiểm tra & lưu") thì lỗi lưu vote về '
        'muộn không đè lên kết quả đó, báo bằng thanh thông báo; trong lúc chờ, dải dưới cùng '
        'dặn đừng tắt app thay dòng trạng thái, hỏng rồi thì thôi dặn', (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await _open(t, Device.iphone15, 1);
        await _findGroups(t);
        expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề');
        expect(_strip(t), isNull, reason: 'dòng trạng thái đang dặn: không dặn hai chỗ');

        // Kéo về đầu màn, bấm kiểm tra token: lệnh ghi cài đặt cũng chờ mạng,
        // quá 8 giây thì báo kết nối OK (kèm "đã lưu trên máy").
        await t.drag(verticalList(), const Offset(0, 2000));
        await t.pumpAndSettle();
        await t.tap(find.text('Kiểm tra & lưu'));
        await t.pump();
        await t.pump();
        expect(_strip(t), _stripText, reason: 'dòng trạng thái thôi dặn: dải phải dặn ngay');
        await t.pump(const Duration(seconds: 9));
        await t.pumpAndSettle();
        const ok = '✅ Kết nối OK: Bot PB · được phép vào nhóm';
        expect(find.text(ok), findsOneWidget, reason: 'tiền đề');
        expect(_strip(t), _stripText, reason: 'vote của Cường còn chưa lưu');

        repo.txErrors['p2'] = _unavailable;
        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: hỏng');
        expect(find.text(ok), findsOneWidget, reason: 'lỗi lưu vote đè mất kết quả kiểm tra');
        expect(find.textContaining('Nhận được'), findsNothing);
        expect(_snack(_earlierError), findsOneWidget);
        expect(_strip(t), isNull, reason: 'hết vote chưa lưu mà dải vẫn dặn');
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'iPhone 15: lần sau không gọi được Zalo: báo lỗi kèm câu dặn của tin nhận trước đó',
        (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await _open(t, Device.iphone15, 1);
        await _findGroups(t);
        zalo.unreachable = true;
        await _findGroups(t);
        const error = '❌ Không kết nối được Zalo, kiểm tra mạng rồi thử lại';
        expect(_status(t), '$error\n$_earlierWaiting');

        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isTrue);
        expect(_status(t), '$error\n$_earlierSaved');
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    for (final savedWhileListening in [false, true]) {
      testWidgets(
          'iPhone 15: trong lúc lần sau đang lắng nghe (tới 25 giây), dòng trạng thái vẫn dặn '
          'đừng tắt app; ${savedWhileListening ? 'tin lần trước lưu xong trong lúc nghe thì bỏ '
              'câu dặn (không báo gì thêm, dòng giữ nguyên chiều cao), rồi tin lần này quá 8 '
              'giây chưa lưu xong thì dặn cho tin lần này' : 'quá 8 giây cả tin lần này lẫn '
              'tin lần trước chưa lưu xong thì dặn cho cả hai'}', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await _open(t, Device.iphone15, 1);
          await _findGroups(t);
          zalo.updates = [duc];
          await t.tap(find.text('Tìm nhóm'));
          await t.pump();
          expect(find.text('Đang lắng nghe...'), findsOneWidget, reason: 'tiền đề: đang nghe');
          expect(_status(t), '$_listening\n$_earlierWaiting');
          expect(_warnings(t), 1);

          if (savedWhileListening) {
            final card = await _showCard(t);
            repo.online();
            for (var i = 0; i < 18; i++) {
              await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
              await t.pump();
            }
            expect((await seed.session(t, 's1')).votes['p2'], isTrue, reason: 'tiền đề');
            expect(find.text('Đang lắng nghe...'), findsOneWidget, reason: 'tiền đề: còn nghe');
            expect(_status(t), _listening);
            expect(_warnings(t), 0);
            expect(t.getRect(_card), card, reason: 'thẻ nhóm xê dịch dưới ngón tay');
            repo.offline = true;
          }

          await t.pump(const Duration(seconds: 3));
          await t.pump(const Duration(seconds: 8));
          await t.pumpAndSettle();
          expect(_status(t),
              '${_received(1)}\n${savedWhileListening ? _waiting : _bothWaiting}');
          repo.online();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p5'], isTrue);
          expect(_status(t), '${_received(1)}\n${savedWhileListening ? _saved : _bothSaved}');
          expect(t.takeException(), isNull);
          semantics.dispose();
        }, zalo.client);
      }, variant: ios);
    }
  });

  // Câu ⏳ đổi ngay tại chỗ khi lưu vote hỏng về muộn: câu cũ kèm lỗi (vd. "Không
  // kết nối được máy chủ, kiểm tra mạng rồi thử lại") cao hơn câu ⏳ một dòng ở
  // nhiều cỡ chữ (SE x1.0 +20pt, iPhone 15 x2.0 +40pt, SE x2.35 +47pt), thẻ nhóm
  // người dùng sắp chạm bị đẩy xuống. Mỗi test chạy màn thật ở một cỡ chữ từng
  // bị nhảy, rồi đo chính các chữ của dòng đó ở mọi khổ / cỡ chữ / Chữ đậm.
  group('lưu vote hỏng về muộn: câu ngắn thay câu dặn ngay tại chỗ, dòng trạng thái không cao '
      'lên (thẻ nhóm đứng yên), lỗi cụ thể ở thanh thông báo', () {
    /// Lần 1: tin "B1 1" của Cường, quá 8 giây chưa lưu xong vote.
    Future<(FakeTeam, _NetRepo)> firstRunLate(
        WidgetTester t, _Zalo zalo, Device device, double scale) async {
      zalo.updates = [cuong];
      final (seed, repo) = await _open(t, device, scale);
      await _findGroups(t);
      expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề lần 1');
      return (seed, repo);
    }

    /// Vừa hỏng: dòng là [line] (câu ngắn), thẻ nhóm vẫn ở [card], lỗi cụ thể ở
    /// thanh thông báo [snack] (null: không có thanh thông báo mới), không còn
    /// dặn đừng tắt app ở đâu. Trả về các chữ của dòng để đo ở mọi cỡ chữ.
    (List<String>, String) failedInPlace(WidgetTester t, String line, Rect card, String? snack) {
      expect(t.getRect(_card), card, reason: 'dòng trạng thái cao lên: thẻ nhóm bị đẩy xuống');
      expect(_status(t), line);
      if (snack == null) {
        expect(find.byType(SnackBar), findsNothing);
      } else {
        expect(_snack(snack), findsOneWidget, reason: 'lỗi cụ thể báo bằng thanh thông báo');
      }
      expect(_warnings(t), 0, reason: 'hết vote chưa lưu mà VoiceOver còn đọc câu dặn');
      expect(_strip(t), isNull);
      expect(t.takeException(), isNull);
      return _lineTexts(t);
    }

    testWidgets('iPhone 15 x2.35, một lần "Tìm nhóm" quá 8 giây rồi lưu hỏng', (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (seed, repo) = await firstRunLate(t, zalo, Device.iphone15, 2.35);
        final card = await _showCard(t);
        repo.txErrors['p2'] = _unavailable;
        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: hỏng');
        final (before, now) = failedInPlace(t, '${_received(1)}\n$_failed', card, _ownError);
        semantics.dispose();
        await _expectNeverTaller(t, before, now);
      }, zalo.client);
    }, variant: ios);

    for (final (device, scale) in [(Device.se, 1.0), (Device.iphone15, 2.0), (Device.se, 2.35)]) {
      testWidgets(
          '${device.name} x$scale, lần sau không nhận được tin nào, rồi vote của lần trước lưu '
          'hỏng', (t) async {
        final zalo = _Zalo();
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await firstRunLate(t, zalo, device, scale);
          zalo.updates = const [];
          await _findGroups(t);
          expect(_status(t), '$_none\n$_earlierWaiting', reason: 'tiền đề lần 2');
          final card = await _showCard(t);
          repo.txErrors['p2'] = _unavailable;
          repo.online();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: hỏng');
          final (before, now) =
              failedInPlace(t, '$_none\n$_earlierFailed', card, _earlierError);
          semantics.dispose();
          await _expectNeverTaller(t, before, now);
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets('iPhone SE x1.0, lần sau không gọi được Zalo, rồi vote của lần trước lưu hỏng',
        (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (seed, repo) = await firstRunLate(t, zalo, Device.se, 1);
        zalo.unreachable = true;
        await _findGroups(t);
        const error = '❌ Không kết nối được Zalo, kiểm tra mạng rồi thử lại';
        expect(_status(t), '$error\n$_earlierWaiting', reason: 'tiền đề lần 2');
        final card = await _showCard(t);
        repo.txErrors['p2'] = _unavailable;
        repo.online();
        await _settle(t);
        final (before, now) = failedInPlace(t, '$error\n$_earlierFailed', card, _earlierError);
        semantics.dispose();
        await _expectNeverTaller(t, before, now);
      }, zalo.client);
    }, variant: ios);

    testWidgets('iPhone SE x1.0, vote của lần trước lưu hỏng lúc lần sau đang lắng nghe',
        (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (seed, repo) = await firstRunLate(t, zalo, Device.se, 1);
        zalo.updates = [duc];
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        expect(_status(t), '$_listening\n$_earlierWaiting', reason: 'tiền đề: đang nghe');
        final card = await _showCard(t);
        repo.txErrors['p2'] = _unavailable;
        repo.online();
        for (var i = 0; i < 18; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump();
        }
        expect(find.text('Đang lắng nghe...'), findsOneWidget, reason: 'tiền đề: còn nghe');
        expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: hỏng');
        final (before, now) =
            failedInPlace(t, '$_listening\n$_earlierFailed', card, _earlierError);

        // Nghe xong: tin của Đức lưu xong ngay (có mạng); vote của Cường vẫn chưa
        // được lưu, dòng kết quả vẫn báo.
        await t.pump(const Duration(seconds: 3));
        await t.pump(const Duration(seconds: 8));
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p5'], isTrue);
        expect(_status(t), '${_received(1)}\n$_earlierFailed');
        semantics.dispose();
        await _expectNeverTaller(t, before, now);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'iPhone SE x1.0, lần sau lưu xong trong 8 giây (mạng vừa có lại), vote của lần trước '
        'còn đang thử lại rồi hỏng', (t) async {
      final zalo = _Zalo();
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (seed, repo) = await firstRunLate(t, zalo, Device.se, 1);
        final hold = repo.txHolds['p2'] = Completer<void>();
        repo.online();
        await _settle(t);
        expect(repo.txStarted, contains('p2'), reason: 'tiền đề: đang ghi vote của Cường');
        zalo.updates = [duc];
        await _findGroups(t);
        expect((await seed.session(t, 's1')).votes['p5'], isTrue, reason: 'tiền đề: Đức đã lưu');
        expect(_status(t), '${_received(1)}\n$_earlierWaiting', reason: 'tiền đề lần 2');
        final card = await _showCard(t);
        repo.txErrors['p2'] = _unavailable;
        hold.complete();
        await _settle(t);
        final (before, now) =
            failedInPlace(t, '${_received(1)}\n$_earlierFailed', card, _earlierError);
        semantics.dispose();
        await _expectNeverTaller(t, before, now);
      }, zalo.client);
    }, variant: ios);

    for (final noChat in [false, true]) {
      testWidgets(
          'iPhone SE x1.0, chế độ webhook (máy khác vừa bật), "Tìm nhóm" '
          '${noChat ? 'chưa thấy tin nào' : 'đã có chat'}, rồi vote của lần trước (tự hỏi '
          'Zalo) lưu hỏng', (t) async {
        final zalo = _Zalo();
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await firstRunLate(t, zalo, Device.se, 1);
          await t.runAsync(() => seed.teamDoc.update({
                'zaloWebhookEnabled': true,
                'zaloWebhookUrl': 'https://pb-webhook.vercel.app/demo',
                'zaloWebhookSecret': 'secret-123',
                if (noChat) 'zaloChats': FieldValue.delete(),
              }));
          await _settle(t);
          await t.ensureVisible(find.text('Tìm nhóm'));
          await t.pumpAndSettle();
          await t.tap(find.text('Tìm nhóm'));
          await t.pump();
          expect(_status(t), '$_listening\n$_earlierWaiting', reason: 'tiền đề: đang đợi');
          await t.pump(const Duration(seconds: 25));
          await t.pumpAndSettle();
          final head = noChat
              ? 'Chưa thấy tin nào qua webhook. Kiểm tra Logs trên Vercel và bot đã trong nhóm '
                  'chưa.'
              : 'Đã có 1 chat. Chọn nhóm bên dưới.';
          expect(_status(t), '$head\n$_earlierWaiting', reason: 'tiền đề: kết quả webhook');
          final card = await _showCard(t);
          repo.txErrors['p2'] = _unavailable;
          repo.online();
          await _settle(t);
          final (before, now) =
              failedInPlace(t, '$head\n$_earlierFailed', card, _earlierError);
          semantics.dispose();
          await _expectNeverTaller(t, before, now);
        }, zalo.client);
      }, variant: ios);
    }

    // Lần trước hỏng lúc lần sau đang nghe, rồi lần sau quá 8 giây chưa lưu xong:
    // dòng kết quả chỉ giữ chỗ cho câu "⏳ … các tin này" (câu ⏳ ngắn nhất).
    for (final ownFails in [false, true]) {
      testWidgets(
          'iPhone SE x1.0, lần trước hỏng lúc lần sau đang nghe, lần sau quá 8 giây chưa lưu '
          'xong rồi ${ownFails ? 'cũng hỏng' : 'lưu xong'}', (t) async {
        final zalo = _Zalo();
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await firstRunLate(t, zalo, Device.se, 1);
          zalo.updates = [duc];
          await t.tap(find.text('Tìm nhóm'));
          await t.pump();
          repo.txErrors['p2'] = _unavailable;
          repo.online();
          for (var i = 0; i < 18; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
            await t.pump();
          }
          expect(_status(t), '$_listening\n$_earlierFailed', reason: 'tiền đề: lần 1 hỏng');
          expect(_snack(_earlierError), findsOneWidget);
          // Mất mạng lại trước khi nghe xong: tin của Đức quá 8 giây chưa lưu xong.
          repo.offline = true;
          await t.pump(const Duration(seconds: 3));
          await t.pump(const Duration(seconds: 8));
          await t.pumpAndSettle();
          expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề lần 2');
          final card = await _showCard(t);
          if (ownFails) repo.txErrors['p5'] = _unavailable;
          repo.online();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p5'], ownFails ? isNull : isTrue);
          final (before, now) = failedInPlace(
              t,
              '${_received(1)}\n${ownFails ? _bothFailed : _earlierFailed}',
              card,
              ownFails ? _ownError : null);
          semantics.dispose();
          await _expectNeverTaller(t, before, now);
        }, zalo.client);
      }, variant: ios);
    }

    // Hai lần cùng quá 8 giây chưa lưu xong, xong theo từng thứ tự (! = hỏng).
    for (final (order, last) in [
      (['z2', 'z5!'], _failed),
      (['z5', 'z2!'], _earlierFailed),
      (['z2!', 'z5'], _earlierFailed),
      (['z2!', 'z5!'], _bothFailed),
      (['z5!', 'z2!'], _bothFailed),
      (['z5!', 'z2'], _failed),
    ]) {
      testWidgets(
          'iPhone SE x1.0, hai lần cùng chưa lưu xong, xong theo thứ tự ${order.join(' → ')} '
          '(z2 = lần 1, z5 = lần 2, ! = hỏng): còn dặn khi còn chờ, mỗi lần hỏng báo lỗi cụ '
          'thể ngay, câu cuối "${last.substring(2)}"', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await _open(t, Device.se, 1);
          final holds = {
            'p2': repo.txHolds['p2'] = Completer<void>(),
            'p5': repo.txHolds['p5'] = Completer<void>(),
          };
          await _findGroups(t);
          zalo.updates = [duc];
          await _findGroups(t);
          expect(_status(t), '${_received(1)}\n$_bothWaiting', reason: 'tiền đề');
          final card = await _showCard(t);
          repo.online();
          await _settle(t);
          expect(repo.txStarted, containsAll(['p2', 'p5']), reason: 'tiền đề');
          final pending = {'p2', 'p5'};
          for (final step in order) {
            final pid = step.startsWith('z2') ? 'p2' : 'p5';
            final fails = step.endsWith('!');
            if (fails) repo.txErrors[pid] = _unavailable;
            holds[pid]!.complete();
            await _settle(t);
            pending.remove(pid);
            final line = _status(t);
            expect(line.contains('đừng tắt app'), pending.isNotEmpty,
                reason: '$step: còn vote chưa lưu ($pending) thì phải dặn, hết thì thôi');
            expect(_warnings(t), pending.isEmpty ? 0 : 1, reason: '$step: VoiceOver');
            if (pending.isNotEmpty) expect(line, isNot(contains('✅')), reason: step);
            if (fails) {
              expect(_snack(pid == 'p2' ? _earlierError : _ownError), findsOneWidget,
                  reason: '$step: lỗi cụ thể báo ngay lúc hỏng');
            }
            expect(t.getRect(_card), card, reason: '$step: thẻ nhóm xê dịch dưới ngón tay');
            expect(_strip(t), isNull, reason: '$step: dòng trạng thái đang dặn');
          }
          final done = await seed.session(t, 's1');
          expect(done.votes['p2'], order.contains('z2!') ? isFalse : isTrue);
          expect(done.votes['p5'], order.contains('z5!') ? isNull : isTrue);
          expect(_status(t), '${_received(1)}\n$last');
          final (before, now) = _lineTexts(t);
          expect(t.takeException(), isNull);
          semantics.dispose();
          await _expectNeverTaller(t, before, now);
        }, zalo.client);
      }, variant: ios);
    }
  });

  // Vote lấy từ Zalo chưa lưu xong chỉ nằm trong bộ nhớ app (Zalo không gửi lại
  // tin đã trao): tắt app lúc đó là mất. Dòng trạng thái của "Tìm nhóm" dặn đừng
  // tắt app; dòng đó không còn (rời màn, dòng đang báo việc khác) thì dải dưới
  // cùng màn hình dặn thay, tới khi lưu xong / hỏng. Không bao giờ dặn hai chỗ
  // cùng lúc cho cùng các tin, và dải không bao giờ nằm lại mãi.
  group('vote chưa lưu xong mà dòng trạng thái không còn dặn: dải dưới cùng màn hình dặn thay',
      () {
    /// Màn Zalo Bot mở từ trang trước (nút "Mở"), máy quản trị, mạng yếu.
    Future<(FakeTeam, _NetRepo)> openFromLauncher(WidgetTester t) async {
      useDevice(t, Device.iphone15);
      final seed = await FakeTeam.create(t, settings: _bot);
      final (repo, store) = await _over(t, seed);
      await t.pumpWidget(_app(store, _launcher()));
      await t.tap(find.text('Mở'));
      await t.pumpAndSettle();
      await _settle(t, rounds: 1);
      repo.offline = true;
      return (seed, repo);
    }

    for (final second in [
      [duc],
      <Map<String, dynamic>>[],
    ]) {
      testWidgets(
          'rời màn Zalo Bot lúc vote của Cường còn chưa lưu, mở lại, "Tìm nhóm" '
          '(${second.isEmpty ? '0 tin' : 'Đức, rồi lưu xong trước'}): dải dưới cùng dặn tới '
          'đúng lúc vote của Cường lưu xong; màn mở lại báo kết quả của chính nó', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          final (seed, repo) = await openFromLauncher(t);
          final first = repo.txHolds['p2'] = Completer<void>();
          await _findGroups(t);
          expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề');
          expect(_strip(t), isNull, reason: 'dòng trạng thái đang dặn: không dặn hai chỗ');

          await _leave(t);
          expect(_strip(t), _stripText, reason: 'rời màn: vote của Cường chỉ còn trong bộ nhớ app');
          expect(find.semantics.byLabel(_stripText), findsOneWidget, reason: 'VoiceOver đọc');

          await t.tap(find.text('Mở'));
          await t.pumpAndSettle();
          expect(_strip(t), _stripText, reason: 'mở lại màn: vẫn phải dặn');
          zalo.updates = second;
          await _findGroups(t);
          expect(_status(t), second.isEmpty ? _none : '${_received(1)}\n$_waiting');
          expect(_strip(t), _stripText);

          repo.online();
          await _settle(t);
          final mid = await seed.session(t, 's1');
          expect(mid.votes['p2'], isFalse, reason: 'tiền đề: vote của Cường chưa lưu');
          if (second.isNotEmpty) {
            expect(mid.votes['p5'], isTrue, reason: 'tiền đề: vote của Đức đã lưu');
            expect(_status(t), '${_received(1)}\n$_saved', reason: 'tin lần này đã lưu xong');
          }
          expect(_strip(t), _stripText,
              reason: 'vote của Cường (màn trước) còn chưa lưu mà không còn dặn ở đâu');

          first.complete();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], isTrue);
          expect(_strip(t), isNull, reason: 'đã lưu xong mà dải vẫn dặn');
          expect(find.byType(SnackBar), findsNothing);
          expect(t.takeException(), isNull);
          semantics.dispose();
        }, zalo.client);
      }, variant: ios);
    }

    for (final reopen in [false, true]) {
      testWidgets(
          'rời màn Zalo Bot${reopen ? ' rồi mở lại' : ''}, vote của Cường về sau lưu hỏng: dải '
          'thôi dặn, lỗi báo ở màn đang mở (màn đã đóng không bị đụng tới)', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final (seed, repo) = await openFromLauncher(t);
          await _findGroups(t);
          await _leave(t);
          expect(_strip(t), _stripText, reason: 'tiền đề');
          if (reopen) {
            await t.tap(find.text('Mở'));
            await t.pumpAndSettle();
            expect(_strip(t), _stripText, reason: 'mở lại màn: vẫn phải dặn');
          }

          repo.txErrors['p2'] = _unavailable;
          repo.online();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: hỏng');
          expect(_strip(t), isNull);
          expect(_snack(_goneError), findsOneWidget,
              reason: 'lỗi về khi màn cũ đã đóng: phải báo ở màn đang mở, không thì không ai '
                  'biết vote của Cường chưa được tính');
          expect(find.byType(ZaloBotScreen), reopen ? findsOneWidget : findsNothing);
          expect(t.takeException(), isNull);
        }, zalo.client);
      }, variant: ios);
    }

    testWidgets(
        'rời màn lúc đang nghe, lưu vote hỏng ngay (trước mốc 8 giây): lỗi báo ở màn đang mở, '
        'không có dải', (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await openFromLauncher(t);
        repo.txErrors['p2'] = _unavailable;
        repo.online();
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        await _leave(t);
        await t.pump(const Duration(seconds: 3));
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: hỏng');
        expect(_snack(_goneError), findsOneWidget,
            reason: 'màn đã đóng nên dòng kết quả không còn: lỗi phải báo ở màn đang mở');
        expect(_strip(t), isNull, reason: 'đã có kết quả: không dặn đừng tắt app');
        await t.pump(const Duration(seconds: 8));
        await t.pumpAndSettle();
        expect(_strip(t), isNull);
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'rời màn lúc đang nghe (chưa tới mốc 8 giây), lưu vote chậm: dải dặn từ mốc 8 giây tới '
        'khi lưu xong', (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await openFromLauncher(t);
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        expect(find.text('Đang lắng nghe...'), findsOneWidget, reason: 'tiền đề');
        await _leave(t);
        expect(_strip(t), isNull, reason: 'chưa tới mốc 8 giây: chưa dặn');

        await t.pump(const Duration(seconds: 3));
        await t.pump(const Duration(seconds: 8));
        await t.pumpAndSettle();
        expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: chưa lưu');
        expect(_strip(t), _stripText, reason: 'quá 8 giây chưa lưu xong, màn đã đóng: phải dặn');

        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isTrue);
        expect(_strip(t), isNull);
        expect(find.byType(SnackBar), findsNothing);
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'bấm "Kiểm tra & lưu" lúc vote còn chưa lưu: dải dặn thay dòng trạng thái, lưu xong thì '
        'thôi dặn, không báo gì thêm', (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await _open(t, Device.iphone15, 1);
        await _findGroups(t);
        expect(_strip(t), isNull, reason: 'tiền đề');
        await t.drag(verticalList(), const Offset(0, 2000));
        await t.pumpAndSettle();
        await t.tap(find.text('Kiểm tra & lưu'));
        await t.pump();
        await t.pump();
        expect(_strip(t), _stripText, reason: 'dòng trạng thái thôi dặn: dải phải dặn ngay');
        await t.pump(const Duration(seconds: 9));
        await t.pumpAndSettle();
        const ok = '✅ Kết nối OK: Bot PB · được phép vào nhóm';
        expect(find.text(ok), findsOneWidget, reason: 'tiền đề');
        expect(_strip(t), _stripText);

        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isTrue);
        expect(_strip(t), isNull, reason: 'đã lưu xong mà dải vẫn dặn');
        expect(find.text(ok), findsOneWidget, reason: 'kết quả kiểm tra không bị đè');
        expect(find.textContaining('Chưa lưu được vote'), findsNothing);
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        'dải đang dặn (sau "Kiểm tra & lưu"), bấm "Tìm nhóm" lần nữa: dòng trạng thái dặn lại '
        'cho cả tin trước, dải thôi dặn (không dặn hai chỗ); lưu xong cả hai thì báo đã lưu',
        (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final semantics = t.ensureSemantics();
        final (seed, repo) = await _open(t, Device.iphone15, 1);
        await _findGroups(t);
        await t.drag(verticalList(), const Offset(0, 2000));
        await t.pumpAndSettle();
        await t.tap(find.text('Kiểm tra & lưu'));
        await t.pump(const Duration(seconds: 9));
        await t.pumpAndSettle();
        expect(_strip(t), _stripText, reason: 'tiền đề');

        zalo.updates = [duc];
        await t.tap(find.text('Tìm nhóm'));
        await t.pump();
        await t.pump();
        expect(_status(t), '$_listening\n$_earlierWaiting');
        expect(_strip(t), isNull, reason: 'dòng trạng thái đã dặn lại: không dặn hai chỗ');
        expect(_warnings(t), 1);
        await t.pump(const Duration(seconds: 3));
        await t.pump(const Duration(seconds: 8));
        await t.pumpAndSettle();
        expect(_status(t), '${_received(1)}\n$_bothWaiting');
        expect(_strip(t), isNull);

        repo.online();
        await _settle(t);
        final done = await seed.session(t, 's1');
        expect(done.votes['p2'], isTrue);
        expect(done.votes['p5'], isTrue);
        expect(_status(t), '${_received(1)}\n$_bothSaved');
        expect(_strip(t), isNull);
        expect(t.takeException(), isNull);
        semantics.dispose();
      }, zalo.client);
    }, variant: ios);

    testWidgets(
        '"Gỡ bot" lúc vote còn chưa lưu: dòng trạng thái vẫn dặn (không đổi), không có dải',
        (t) async {
      final zalo = _Zalo()..updates = [cuong];
      await http.runWithClient(() async {
        final (seed, repo) = await _open(t, Device.iphone15, 1);
        await _findGroups(t);
        await t.drag(verticalList(), const Offset(0, 2000));
        await t.pumpAndSettle();
        await t.tap(find.text('Gỡ bot'));
        await t.pumpAndSettle();
        await t.tap(find.text('Gỡ'));
        await t.pump();
        await t.pump(const Duration(seconds: 9));
        await t.pumpAndSettle();
        expect(find.text('Gỡ bot'), findsNothing, reason: 'tiền đề: đã gỡ trên máy');
        expect(_status(t), '${_received(1)}\n$_waiting');
        expect(_strip(t), isNull, reason: 'dòng trạng thái vẫn dặn: không dặn hai chỗ');

        repo.online();
        await _settle(t);
        expect((await seed.session(t, 's1')).votes['p2'], isTrue);
        expect(_status(t), '${_received(1)}\n$_saved');
        expect(_strip(t), isNull);
        expect(t.takeException(), isNull);
      }, zalo.client);
    }, variant: ios);

    for (final late in [false, true]) {
      testWidgets(
          'rời màn khi không còn vote nào chưa lưu (${late ? 'quá 8 giây rồi mới lưu xong' : 'lưu '
              'xong ngay'}): không có dải', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final (seed, repo) = await openFromLauncher(t);
          if (!late) repo.online();
          await _findGroups(t);
          if (late) {
            expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề');
            repo.online();
            await _settle(t);
          }
          expect((await seed.session(t, 's1')).votes['p2'], isTrue, reason: 'tiền đề: đã lưu');
          expect(_status(t), late ? '${_received(1)}\n$_saved' : _received(1));
          await _leave(t);
          expect(_strip(t), isNull);
          await _settle(t);
          expect(_strip(t), isNull);
          expect(t.takeException(), isNull);
        }, zalo.client);
      }, variant: ios);
    }
  });

  group('dải dưới cùng dặn lần thứ hai trong cùng một lần mở màn Zalo Bot', () {
    // Dải đã dặn rồi thôi (dòng của "Tìm nhóm" dặn lại), vote vẫn chưa lưu, rồi
    // lại cần dải: dải phải dặn lại, không thì vote chỉ còn trong bộ nhớ app mà
    // không còn lời dặn nào.
    for (final leave in [false, true]) {
      testWidgets(
          '"Kiểm tra & lưu" (dải dặn), "Tìm nhóm" 0 tin (dòng dặn lại, dải thôi), rồi '
          '${leave ? 'rời màn' : 'bấm "Kiểm tra & lưu" lần nữa'} lúc vote của Cường vẫn chưa '
          'lưu: dải dặn lại (một lời dặn) tới khi lưu xong', (t) async {
        final zalo = _Zalo()..updates = [cuong];
        await http.runWithClient(() async {
          final semantics = t.ensureSemantics();
          useDevice(t, Device.iphone15);
          final seed = await FakeTeam.create(t, settings: _bot);
          final (repo, store) = await _over(t, seed);
          await t.pumpWidget(_app(store, _launcher()));
          await t.tap(find.text('Mở'));
          await t.pumpAndSettle();
          await _settle(t, rounds: 1);
          repo.offline = true;
          final hold = repo.txHolds['p2'] = Completer<void>();
          await _findGroups(t);
          expect(_status(t), '${_received(1)}\n$_waiting', reason: 'tiền đề');

          Future<void> check() async {
            await t.drag(verticalList(), const Offset(0, 2000));
            await t.pumpAndSettle();
            await t.tap(find.text('Kiểm tra & lưu'));
            await t.pump(const Duration(seconds: 9));
            await t.pumpAndSettle();
          }

          await check();
          expect(_strip(t), _stripText, reason: 'tiền đề: dải dặn lần đầu');
          zalo.updates = const [];
          await _findGroups(t);
          expect(_status(t), '$_none\n$_earlierWaiting', reason: 'tiền đề: dòng dặn lại');
          expect(_strip(t), isNull, reason: 'tiền đề: dải thôi dặn (không dặn hai chỗ)');

          if (leave) {
            await _leave(t);
          } else {
            await check();
          }
          expect((await seed.session(t, 's1')).votes['p2'], isFalse, reason: 'tiền đề: chưa lưu');
          expect(_strip(t), _stripText,
              reason: 'vote của Cường chỉ còn trong bộ nhớ app mà không còn lời dặn nào');
          expect(find.semantics.byLabel(RegExp('[Đđ]ừng tắt app')).evaluate(), hasLength(1),
              reason: 'VoiceOver đọc đúng một lời dặn');

          repo.online();
          hold.complete();
          await _settle(t);
          expect((await seed.session(t, 's1')).votes['p2'], isTrue);
          expect(_strip(t), isNull, reason: 'đã lưu xong mà dải vẫn dặn');
          expect(t.takeException(), isNull);
          semantics.dispose();
        }, zalo.client);
      }, variant: ios);
    }
  });
}
