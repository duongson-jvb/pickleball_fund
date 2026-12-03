// Màn Người chơi, Chi tiết người chơi và Chia sẻ lên Zalo trên iPhone: bàn
// phím và hộp thoại, xếp tên, tràn chữ ở cỡ chữ lớn, phản hồi khi lưu / xoá,
// nội dung chia sẻ không lặp, ô chọn buổi, các mục không nhảy chỗ khi chạm.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/dashboard_screen.dart';
import 'package:pickleball_fund/screens/fund/deposit_screen.dart';
import 'package:pickleball_fund/screens/players/player_detail_screen.dart';
import 'package:pickleball_fund/screens/players/players_screen.dart';
import 'package:pickleball_fund/screens/share/share_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/utils/format.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

/// Kho dữ liệu giữ lệnh ghi lại (mạng chậm / mất mạng) hoặc làm nó lỗi, để
/// thử vòng quay trên nút, hộp chờ và câu báo lỗi.
class _SlowRepo extends TeamRepository {
  _SlowRepo(FakeFirebaseFirestore db) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }

  /// Khác null: lệnh ghi chờ tới khi cái này xong.
  Completer<void>? hold;

  /// Khác null: lệnh ghi ném lỗi này.
  Object? fail;

  Future<void> _gate() async {
    if (hold != null) await hold!.future;
    if (fail != null) throw fail!;
  }

  @override
  Future<void> addPlayer(String name, {String phone = '', String note = ''}) async {
    await _gate();
    return super.addPlayer(name, phone: phone, note: note);
  }

  @override
  Future<void> updatePlayer(String id, Map<String, dynamic> data) async {
    await _gate();
    return super.updatePlayer(id, data);
  }

  @override
  Future<void> adjust({required String? playerId, required int amount, String note = ''}) async {
    await _gate();
    return super.adjust(playerId: playerId, amount: amount, note: note);
  }

  /// Số lần đã gọi xoá người chơi.
  int deletes = 0;

  /// Màn chi tiết xoá qua hàng đợi lưu (cả hai mốc: vào máy / máy chủ nhận).
  /// [hold] / [fail] chặn TRƯỚC khi gửi bước nào: mạng yếu, hàng đợi còn đang
  /// đọc máy chủ, chưa có gì trong bộ nhớ máy.
  @override
  SentWrite queuePlayerDelete(String id) {
    deletes++;
    final sent = _gate().then((_) => super.queuePlayerDelete(id));
    final applied = sent.then((w) => w.applied);
    // Như hàng đợi thật: lỗi tới cả hai mốc, nơi chỉ chờ một mốc vẫn không để
    // lỗi ở mốc kia thành lỗi không ai bắt.
    applied.ignore();
    return (applied: applied, acked: sent.then((w) => w.acked));
  }

  @override
  Future<void> deleteLedgerEntry(String id) async {
    await _gate();
    return super.deleteLedgerEntry(id);
  }
}

/// Như [FakeTeam.app] nhưng màn hình dùng kho [_SlowRepo] (cùng Firestore giả).
Future<(_SlowRepo, Widget Function(Widget home))> _slow(WidgetTester t, FakeTeam team) async {
  final repo = _SlowRepo(team.db);
  late TeamStore store;
  await t.runAsync(() async {
    store = TeamStore(repo, auth: team.auth);
    for (var i = 0; i < 100 && !store.isReady; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return (
    repo,
    (Widget home) => TeamScope(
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
        ),
  );
}

Timestamp _ts(DateTime d) => Timestamp.fromDate(d);

String _hm(DateTime d) =>
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

Finder _field(String label) => find.widgetWithText(TextFormField, label);

bool _focused(WidgetTester t, Finder field) => t
    .widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)))
    .focusNode
    .hasFocus;

/// Chạm vùng tối bên trái hộp thoại (thói quen để cất bàn phím).
Future<void> _tapBarrier(WidgetTester t) => t.tapAt(const Offset(4, 300));

Future<void> _menu(WidgetTester t, String item) async {
  await t.tap(find.byType(PopupMenuButton<String>));
  await t.pumpAndSettle();
  await t.tap(find.text(item));
  await t.pumpAndSettle();
}

/// Cỡ chữ thật khi vẽ. Kiểu chữ không ghi cỡ (vd. kiểu chữ đầu / cuối dòng
/// ListTile trong lib/theme.dart lấy từ textTheme chưa gắn cỡ) thì máy vẽ dùng
/// cỡ mặc định [kDefaultFontSize].
double _fontSize(WidgetTester t, Finder text) =>
    t.widget<RichText>(find.descendant(of: text, matching: find.byType(RichText)).first)
        .text
        .style
        ?.fontSize ??
    kDefaultFontSize;

String _preview(WidgetTester t) => t.widget<SelectableText>(find.byType(SelectableText)).data!;

int _count(String text, String needle) => needle.allMatches(text).length;

CheckboxListTile _tile(WidgetTester t, String titleStart) => t.widget<CheckboxListTile>(
    find.ancestor(of: find.textContaining(titleStart), matching: find.byType(CheckboxListTile)));

const _deleting = 'Đang xoá và tính lại các buổi chơi…';

const _deletedOnDevice = 'Đã xoá Cường trên máy, sẽ gửi lên khi có mạng';

/// Mất mạng ở sân: lệnh ghi của hàng đợi vẫn vào bộ nhớ máy (Firestore giả)
/// nhưng máy chủ chưa nhận tới khi [server] xong (complete = có mạng lại,
/// completeError = máy chủ từ chối).
void _goOffline(TeamRepository repo, Completer<void> server) {
  repo.sendBatch = (batch) {
    final applied = batch.commit();
    return (applied: applied, acked: applied.then((_) => server.future));
  };
}

/// Cho hàng đợi lưu chạy hết các bước xoá người chơi (Firestore giả chạy ngoài
/// đồng hồ giả): khoảng 2 giây đồng hồ giả.
Future<void> _landSteps(WidgetTester t, FakeTeam team) async {
  for (var i = 0; i < 4; i++) {
    await team.settle(t);
    await t.pump(const Duration(milliseconds: 500));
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

/// Chữ đang thấy (bỏ qua bản ẩn giữ chỗ) có chứa [part].
Finder _shownContaining(String part) => find.byElementPredicate((e) =>
    e.widget is Text && ((e.widget as Text).data ?? '').contains(part) && !_hidden(e));

/// Chữ [text] đang thấy trong hộp chờ xoá (bỏ qua bản ẩn giữ chỗ).
Finder _shownInDialog(String text) => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byElementPredicate(
        (e) => e.widget is Text && (e.widget as Text).data == text && !_hidden(e)));

Finder _inSnack(String text) =>
    find.descendant(of: find.byType(SnackBar), matching: find.text(text));

/// Chữ [text] ở dải dặn "Đừng tắt app" dưới cùng màn hình.
Finder _inStrip(String text) =>
    find.descendant(of: find.byType(SlowSaveStrip), matching: find.text(text));

const _offline = 'Đã lưu trên máy, sẽ gửi lên khi có mạng';

const _netError = 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';

TextField _inner(WidgetTester t, Finder field) =>
    t.widget<TextField>(find.descendant(of: field, matching: find.byType(TextField)));

/// Mô tả chỗ đang giữ con trỏ (cho câu báo lỗi của test dễ đọc).
String _focusNow() {
  final node = FocusManager.instance.primaryFocus;
  final ctx = node?.context;
  if (node == null || ctx == null) return 'không có';
  final texts = <String>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is Text && w.data != null) texts.add(w.data!);
    e.visitChildElements(visit);
  }

  (ctx as Element).visitChildElements(visit);
  return '${ctx.widget.runtimeType} "${texts.join(' ')}" ở ${node.rect}';
}

/// Chạm vào ô [from] (bàn phím chữ hiện lên), bấm phím Tiếp: con trỏ phải sang
/// ô [to], bàn phím vẫn mở.
Future<void> _expectNext(WidgetTester t, Device d, String from, String to, String where) async {
  await t.ensureVisible(_field(from));
  await t.pumpAndSettle();
  await t.tap(_field(from));
  await t.pump();
  await setKeyboard(t, d.keyboard);
  await t.pumpAndSettle();
  expect(_focused(t, _field(from)), isTrue, reason: '$where: chạm "$from"');
  await t.testTextInput.receiveAction(TextInputAction.next);
  await t.pumpAndSettle();
  expect(_focused(t, _field(to)), isTrue,
      reason: '$where: Tiếp ở "$from" phải sang "$to", con trỏ đang ở ${_focusNow()}');
  expect(t.testTextInput.isVisible, isTrue, reason: '$where: Tiếp không được cụp bàn phím');
  FocusManager.instance.primaryFocus?.unfocus();
  await setKeyboard(t, 0);
  await t.pumpAndSettle();
}

/// Câu báo lỗi [text] nằm trọn trong phần đang thấy của vùng cuộn hộp thoại.
void _expectInDialogView(WidgetTester t, String text, String where) {
  final view = t.getRect(
      find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first);
  final r = t.getRect(find.text(text));
  expect(r.top >= view.top - 0.5 && r.bottom <= view.bottom + 0.5, isTrue,
      reason: '$where: câu báo lỗi $r nằm ngoài phần thấy được của hộp thoại $view');
}

/// Bề rộng tiêu đề mọi dòng danh sách đang dựng: tiêu đề hẹp hơn từ dài nhất
/// của nó là bị bẻ giữa từ (mỗi dòng vài chữ cái).
List<String> _brokenTitles(WidgetTester t) {
  final out = <String>[];
  for (final e in find.byType(ListTile).evaluate()) {
    final title = (e.widget as ListTile).title;
    if (title == null) continue;
    final f = find.descendant(of: find.byWidget(title), matching: find.byType(RichText));
    if (f.evaluate().isEmpty) continue;
    final p = f.evaluate().first.renderObject! as RenderParagraph;
    final word = p.getMinIntrinsicWidth(double.infinity);
    if (word > p.size.width + 0.5) {
      out.add('"${p.text.toPlainText()}" rộng ${p.size.width.toStringAsFixed(1)}, '
          'từ dài nhất ${word.toStringAsFixed(1)}');
    }
  }
  return out;
}

/// Hàng nút Sao chép / Chia sẻ của màn Chia sẻ bắt đầu từ đường kẻ trên nó.
double _barTop(WidgetTester t) => t.getRect(find.byType(Divider).last).top;

/// Cuộn danh sách vừa đủ để thấy trọn ô [field] ngay trên hàng nút (như người
/// dùng kéo tới khi thấy ô thì dừng).
Future<void> _scrollJustInto(WidgetTester t, Finder field) async {
  Rect? rect() {
    final e = field.evaluate();
    if (e.isEmpty) return null;
    final box = e.first.renderObject as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  for (var i = 0; i < 300; i++) {
    final r = rect();
    if (r != null && r.bottom <= _barTop(t)) return;
    final pos = t.state<ScrollableState>(verticalList()).position;
    pos.jumpTo(pos.pixels + 10);
    await t.pump();
  }
  fail('không cuộn tới được ô nhập');
}

/// Như người dùng: vuốt xuống tới cuối danh sách (từng lần kéo tay, chờ dừng hẳn).
Future<void> _swipeToEnd(WidgetTester t) async {
  final list = verticalList();
  final position = t.state<ScrollableState>(list).position;
  for (var i = 0; i < 20 && position.pixels < position.maxScrollExtent; i++) {
    await t.drag(list, const Offset(0, -250));
    await t.pumpAndSettle();
  }
}

/// Vuốt lên từng chút tới khi [target] hiện trọn, gần mép trên danh sách.
/// (Lần kéo 60 điểm cuộn được khoảng 40 điểm: phần đầu là ngưỡng bắt đầu kéo.)
Future<void> _swipeBackTo(WidgetTester t, Finder target) async {
  final list = verticalList();
  final top = t.getRect(list).top;
  for (var i = 0; i < 80; i++) {
    if (target.evaluate().isNotEmpty && t.getRect(target).top >= top + 4) return;
    await t.drag(list, const Offset(0, 60));
    await t.pumpAndSettle();
  }
  fail('không vuốt lên tới được $target');
}

/// Nhóm mẫu có số dư rất lớn / âm sâu (số tiền dài nhất ở cuối dòng).
Future<FakeTeam> _bigBalances(WidgetTester t) => FakeTeam.create(t, extra: (db, teamDoc) async {
      final now = DateTime.now();
      Future<void> add(String playerId, int amount, String type, String note) =>
          teamDoc.collection('ledger').add({
            'playerId': playerId,
            'amount': amount,
            'type': type,
            'note': note,
            'date': _ts(now),
            'createdAt': _ts(now),
          });
      await add('p4', 12500000, 'deposit', 'Nộp cả năm');
      await add('p4', -14250000, 'adjust', 'Trả hộ tiền vợt');
      await add('p8', -1750000, 'adjust', 'Trả hộ');
    });

void main() {
  setUpAll(loadAppFonts);

  group('Danh sách người chơi', () {
    testWidgets('#66 xếp theo vần, bỏ dấu: Đức, Ánh không bị đẩy xuống sau Z; người ngưng ở cuối',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      final names = [
        for (final tile in t.widgetList<ListTile>(find.byType(ListTile))) (tile.title! as Text).data,
      ];
      expect(names, [
        'An',
        'Ánh',
        'Bình',
        'Cường',
        'Đức',
        '🌸 Lan',
        'Nguyễn Thị Phương Thảo',
        'Phạm Hoàng Long',
        'Trần Đức Minh Khôi',
        'Lê Văn Tám', // đã ngưng
      ]);
    }, variant: ios);

    testWidgets('#67 người chỉ có tên: dòng một hàng, tên ngang ảnh đại diện; số dư không bé hơn chữ',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      Finder tileOf(String name) =>
          find.ancestor(of: find.text(name), matching: find.byType(ListTile));
      expect(t.getSize(tileOf('An')).height, 56);
      final avatar = find.descendant(of: tileOf('An'), matching: find.byType(CircleAvatar));
      expect((t.getCenter(find.text('An')).dy - t.getCenter(avatar).dy).abs(), lessThan(2));
      // Người đã ngưng vẫn có dòng phụ ghi rõ.
      expect(find.text('Ngưng hoạt động'), findsOneWidget);
      // Số dư là con số chính của danh sách: không nhỏ hơn 14pt.
      final money = find.descendant(of: tileOf('An'), matching: find.byType(MoneyText));
      expect(_fontSize(t, money), greaterThanOrEqualTo(14));
    }, variant: ios);

    testWidgets('quyết định 7: nút "Thêm" không che dòng cuối khi cuộn hết danh sách', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        for (var i = 0; i < 15; i++) {
          await teamDoc.collection('players').doc('z$i').set({
            'name': 'Vũ Văn $i',
            'active': true,
            'createdAt': _ts(DateTime.now()),
          });
        }
      });
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      await t.drag(verticalList(), const Offset(0, -4000));
      await t.pumpAndSettle();
      final last = find.byType(ListTile).last;
      expect(t.getRect(last).bottom,
          lessThanOrEqualTo(t.getRect(find.byType(FloatingActionButton)).top));
    }, variant: ios);

    // Cỡ chữ này số dư xuống dòng dưới tên (xem test kế tiếp), vẫn không phóng quá cỡ.
    testWidgets(
        'chữ AX3 (SE): số dư không phóng quá cỡ, tên không bị bẻ giữa từ kể cả cạnh số dư 7 chữ '
        'số', (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      // Màn cao để dựng hết mọi dòng một lúc; chỉ bề ngang là của SE.
      t.view.physicalSize = Size(Device.se.size.width, 3000) * 3;
      final team = await _bigBalances(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      expect(t.takeException(), isNull);
      expect(find.byType(ListTile), findsNWidgets(kPlayerNames.length));
      final tiles = find.byType(ListTile);
      expect(find.descendant(of: tiles, matching: find.byType(ListTrailing)),
          findsNWidgets(kPlayerNames.length));
      expect(team.store.balanceOf('p8'), lessThan(-1000000));
      expect(_brokenTitles(t), isEmpty);
    }, variant: ios);

    for (final (d, scale) in [
      (Device.se, 2.0),
      (Device.se, 2.76),
      (Device.iphone15, 2.76),
      (Device.se, 3.12),
    ]) {
      testWidgets(
          '${d.name}, chữ x$scale: như Tổng quan, số dư xuống dòng dưới tên; tên không bị bẻ giữa '
          'chữ, số dư nằm trọn một dòng (cuộn hết danh sách)', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await _bigBalances(t);
        await t.pumpWidget(team.app(const PlayersScreen()));
        await team.settle(t);
        expect(t.takeException(), isNull);
        final list = verticalList();
        final position = t.state<ScrollableState>(list).position;
        final seen = <String>{};
        for (var i = 0; i < 60; i++) {
          for (final e in find.byType(ListTile).evaluate()) {
            final tile = find.byElementPredicate((x) => x == e);
            final name = ((e.widget as ListTile).title! as Text).data!;
            final title = find.descendant(of: tile, matching: find.text(name));
            final para = t.renderObject<RenderParagraph>(title);
            expect(para.size.width + 0.5,
                greaterThanOrEqualTo(para.getMinIntrinsicWidth(double.infinity)),
                reason: 'tên "$name" rộng ${para.size.width.toStringAsFixed(1)}pt: bị bẻ giữa chữ');
            final money = find.descendant(of: tile, matching: find.byType(MoneyText));
            final m = t.renderObject<RenderParagraph>(
                find.descendant(of: money, matching: find.byType(RichText)));
            expect(m.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(m.size.width + 0.5),
                reason: 'số dư của $name gãy dòng');
            expect(t.getRect(money).top, greaterThanOrEqualTo(t.getRect(title).bottom - 0.5),
                reason: 'số dư của $name nằm dưới tên');
            seen.add(name);
          }
          if (position.pixels >= position.maxScrollExtent) break;
          await t.drag(list, const Offset(0, -300));
          await t.pumpAndSettle();
        }
        expect(seen, containsAll(kPlayerNames));
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets('cỡ chữ thường (iPhone SE chữ x1.35): số dư vẫn ở cuối dòng, ngang hàng tên',
        (t) async {
      useDevice(t, Device.se, textScale: 1.35);
      final team = await _bigBalances(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      final tile = find.ancestor(of: find.text('Phạm Hoàng Long'), matching: find.byType(ListTile));
      final name = t.getRect(find.text('Phạm Hoàng Long'));
      final money = t.getRect(find.descendant(of: tile, matching: find.byType(MoneyText)));
      expect(money.left, greaterThan(name.right));
      expect(money.top, lessThan(name.bottom));
    }, variant: ios);
  });

  group('Hộp thoại thêm / sửa người chơi', () {
    testWidgets(
        '#2 #12 sửa (SE): không tự bật bàn phím, công tắc ở trên cùng bấm được khi bàn phím mở, '
        'chạm vùng tối chỉ cất bàn phím', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await t.tap(find.byTooltip('Sửa'));
      await t.pumpAndSettle();
      expect(find.text('Sửa người chơi'), findsOneWidget);
      expect(t.testTextInput.isVisible, isFalse, reason: 'mở để sửa thì không bật sẵn bàn phím');
      expect(t.getTopLeft(find.text('Đang hoạt động')).dy,
          lessThan(t.getTopLeft(_field('Tên *')).dy));

      await t.tap(_field('Ghi chú'));
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      // Bàn phím đang mở vẫn tắt được công tắc (trước đây công tắc bị đè dưới
      // nút Lưu, chạm vào là bấm nhầm Lưu).
      await t.ensureVisible(find.byType(Switch));
      await t.pumpAndSettle();
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(find.text('Sửa người chơi'), findsOneWidget);

      // Chạm vùng tối: cất bàn phím, hộp thoại vẫn còn.
      await t.tap(_field('Ghi chú'));
      await t.pump();
      expect(t.testTextInput.isVisible, isTrue);
      await _tapBarrier(t);
      await t.pumpAndSettle();
      expect(find.text('Sửa người chơi'), findsOneWidget);
      expect(t.testTextInput.isVisible, isFalse);
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets(
        '#69 #12 thêm: tự bật bàn phím ở Tên; Tiếp → SĐT → Ghi chú; Xong ở Ghi chú là lưu; '
        'chạm vùng tối không mất chữ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Thêm'));
      await t.pumpAndSettle();
      expect(find.text('Thêm người chơi'), findsOneWidget);
      expect(t.testTextInput.isVisible, isTrue, reason: 'thêm mới thì gõ tên ngay');
      expect(_focused(t, _field('Tên *')), isTrue);

      // Lưu khi chưa có tên: báo ngay, gõ vào thì hết báo.
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.text('Nhập tên'), findsOneWidget);
      // iOS đọc câu báo lỗi cho VoiceOver sau 1 giây: cho hết giờ chờ đó.
      await t.pump(const Duration(seconds: 1));
      await t.enterText(_field('Tên *'), 'Hà');
      await t.pump();
      expect(find.text('Nhập tên'), findsNothing);

      await _tapBarrier(t);
      await t.pumpAndSettle();
      expect(find.text('Thêm người chơi'), findsOneWidget, reason: 'chạm vùng tối không đóng');
      expect(find.text('Hà'), findsOneWidget);

      TextField inner(String label) =>
          t.widget<TextField>(find.descendant(of: _field(label), matching: find.byType(TextField)));
      expect(inner('Tên *').textCapitalization, TextCapitalization.words);
      expect(inner('Tên *').textInputAction, TextInputAction.next);
      expect(inner('Số điện thoại / Zalo').keyboardType, TextInputType.phone);
      expect(inner('Số điện thoại / Zalo').textInputAction, TextInputAction.next);
      await t.tap(_field('Tên *'));
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_focused(t, _field('Số điện thoại / Zalo')), isTrue);
      await t.enterText(_field('Số điện thoại / Zalo'), '0912345678');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_focused(t, _field('Ghi chú')), isTrue);
      expect(inner('Ghi chú').textCapitalization, TextCapitalization.sentences);
      expect(inner('Ghi chú').textInputAction, TextInputAction.done);
      await t.enterText(_field('Ghi chú'), 'Mới vào nhóm');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Thêm người chơi'), findsNothing);
      expect(find.text('Đã thêm Hà'), findsOneWidget);
      final added = team.store.players.where((p) => p.name == 'Hà').single;
      expect(added.phone, '0912345678');
      expect(added.note, 'Mới vào nhóm');
    }, variant: ios);

    testWidgets('#12 lưu: nút Lưu quay vòng khi đang lưu; lỗi mạng báo ngay trong hộp thoại, giữ chữ',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await t.tap(find.byTooltip('Sửa'));
      await t.pumpAndSettle();
      await t.enterText(_field('Ghi chú'), 'Hay đến muộn');

      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.text('Sửa người chơi'), findsOneWidget);
      expect(find.text('Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'), findsOneWidget);
      expect(find.text('Hay đến muộn'), findsOneWidget);

      repo
        ..fail = null
        ..hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      expect(
          t
              .widget<FilledButton>(
                  find.ancestor(of: find.byType(ButtonSpinner), matching: find.byType(FilledButton)))
              .onPressed,
          isNull);
      expect(t.widget<TextButton>(find.widgetWithText(TextButton, 'Huỷ')).onPressed, isNull);
      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Sửa người chơi'), findsNothing);
      expect(find.text('Đã lưu An'), findsOneWidget);
      expect(team.store.playerById('p0')!.note, 'Hay đến muộn');
    }, variant: ios);

    testWidgets('lưu lúc mất mạng: sau vài giây đóng hộp thoại, báo đã lưu trên máy', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Thêm'));
      await t.pumpAndSettle();
      await t.enterText(_field('Tên *'), 'Hà');
      repo.hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Thêm người chơi'), findsNothing);
      expect(find.text('Đã lưu trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      repo.hold!.complete();
      await team.settle(t);
    }, variant: ios);

    testWidgets(
        'sửa người chơi lúc mạng chậm: đang lưu thì khoá các ô và công tắc; câu báo đúng tên '
        'đã lưu', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await t.tap(find.byTooltip('Sửa'));
      await t.pumpAndSettle();
      repo.hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      for (final label in ['Tên *', 'Số điện thoại / Zalo', 'Ghi chú']) {
        expect(_inner(t, _field(label)).enabled, isFalse, reason: '"$label" phải khoá khi đang lưu');
      }
      expect(t.widget<Switch>(find.byType(Switch)).onChanged, isNull);
      // Người dùng sửa tiếp trong lúc chờ: không được gì, không bị mất âm thầm.
      await t.enterText(_field('Tên *'), 'An Nguyễn');
      await t.tap(find.byType(Switch), warnIfMissed: false);
      await t.pump();
      expect(find.text('An Nguyễn'), findsNothing);
      expect(t.widget<Switch>(find.byType(Switch)).value, isTrue);

      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Sửa người chơi'), findsNothing);
      final p = team.store.playerById('p0')!;
      expect(p.name, 'An');
      expect(p.active, isTrue);
      expect(find.text('Đã lưu An'), findsOneWidget);
    }, variant: ios);

    testWidgets('thêm người chơi lúc mạng chậm: đang lưu thì khoá các ô; câu báo đúng tên đã thêm',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Thêm'));
      await t.pumpAndSettle();
      await t.enterText(_field('Tên *'), 'Hà');
      repo.hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      for (final label in ['Tên *', 'Số điện thoại / Zalo', 'Ghi chú']) {
        expect(_inner(t, _field(label)).enabled, isFalse, reason: '"$label" phải khoá khi đang lưu');
      }
      await t.enterText(_field('Tên *'), 'Hà Nội');
      await t.pump();
      expect(find.text('Hà Nội'), findsNothing);

      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Thêm người chơi'), findsNothing);
      expect(team.store.players.where((p) => p.name == 'Hà'), hasLength(1));
      expect(find.text('Đã thêm Hà'), findsOneWidget);
    }, variant: ios);

    for (final scale in [2.0, 2.35]) {
      testWidgets('lưu lỗi, chữ x$scale (SE): câu báo lỗi tự cuộn vào tầm nhìn trong hộp thoại',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        final (repo, app) = await _slow(t, team);
        repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

        // Sửa: bấm Lưu (không gõ gì) - câu báo nằm cuối, dưới ô Ghi chú.
        await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
        await team.settle(t);
        await t.tap(find.byTooltip('Sửa'));
        await t.pumpAndSettle();
        await t.tap(find.text('Lưu'));
        await t.pumpAndSettle();
        expect(find.text('Sửa người chơi'), findsOneWidget);
        _expectInDialogView(t, _netError, 'sửa x$scale');
        await t.tap(find.text('Huỷ'));
        await t.pumpAndSettle();

        // Thêm: đang gõ tên (bàn phím mở) thì bấm Lưu, chạm nút là cất bàn phím.
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(app(const PlayersScreen()));
        await team.settle(t);
        await t.tap(find.text('Thêm'));
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        await t.enterText(_field('Tên *'), 'Hà');
        await t.tap(find.text('Lưu'));
        await setKeyboard(t, 0);
        await t.pumpAndSettle();
        expect(find.text('Thêm người chơi'), findsOneWidget);
        _expectInDialogView(t, _netError, 'thêm x$scale');
      }, variant: ios);
    }

    for (final (d, scale) in [
      (Device.se, 1.0),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.iphone15, 2.0),
    ]) {
      testWidgets('phím Tiếp (${d.name}, chữ x$scale, bàn phím mở): Tên → SĐT → Ghi chú, không '
          'nhảy vào hàng nút', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p3')));
        await team.settle(t);
        await t.tap(find.byTooltip('Sửa'));
        await t.pumpAndSettle();
        await _expectNext(t, d, 'Tên *', 'Số điện thoại / Zalo', 'sửa');
        await _expectNext(t, d, 'Số điện thoại / Zalo', 'Ghi chú', 'sửa');
        await t.tap(find.text('Huỷ'));
        await t.pumpAndSettle();

        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(team.app(const PlayersScreen()));
        await team.settle(t);
        await t.tap(find.text('Thêm'));
        await t.pumpAndSettle();
        await _expectNext(t, d, 'Tên *', 'Số điện thoại / Zalo', 'thêm');
        await _expectNext(t, d, 'Số điện thoại / Zalo', 'Ghi chú', 'thêm');
      }, variant: ios);
    }

    testWidgets('quyết định 4: người thường bấm "Thêm" thì hỏi mã trước khi hiện form', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Thêm'));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.text('Thêm người chơi'), findsNothing);
    }, variant: ios);
  });

  group('Chi tiết người chơi', () {
    testWidgets(
        '#11 #61 điều chỉnh số dư: chạm vùng tối không đóng; Số tiền → Lý do bằng phím Tiếp; '
        'Xong ở Lý do là lưu và báo', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await _menu(t, 'Điều chỉnh số dư');
      expect(find.text('Điều chỉnh số dư'), findsOneWidget);
      final amount = find.byType(AmountField);
      expect(_focused(t, amount), isTrue);
      await t.enterText(amount, '50k');
      await _tapBarrier(t);
      await t.pumpAndSettle();
      expect(find.text('Điều chỉnh số dư'), findsOneWidget, reason: 'chạm vùng tối chỉ cất bàn phím');
      expect(t.testTextInput.isVisible, isFalse);
      expect(find.text('50k'), findsOneWidget);

      // Phím trên bàn phím là "Tiếp" (không phải "Xong" như mặc định).
      expect(t.widget<TextField>(find.descendant(of: amount, matching: find.byType(TextField)))
          .textInputAction, TextInputAction.next);
      await t.tap(amount);
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pump();
      expect(_focused(t, _field('Lý do')), isTrue);
      final reason =
          t.widget<TextField>(find.descendant(of: _field('Lý do'), matching: find.byType(TextField)));
      expect(reason.textCapitalization, TextCapitalization.sentences);
      expect(reason.textInputAction, TextInputAction.done);
      await t.enterText(_field('Lý do'), 'Bù tiền nước tuần trước');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.text('Điều chỉnh số dư'), findsNothing);
      expect(find.text('Đã cộng 50.000đ vào số dư của An'), findsOneWidget);
      final adj = team.store.ledgerOf('p0').where((e) => e.type == LedgerType.adjust).single;
      expect(adj.amount, 50000);
      expect(adj.note, 'Bù tiền nước tuần trước');
    }, variant: ios);

    testWidgets('#11 lưu điều chỉnh: quay vòng khi đang lưu; lỗi báo trong hộp thoại, giữ số đã gõ',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await _menu(t, 'Điều chỉnh số dư');
      await t.enterText(find.byType(AmountField), '20000');
      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.text('Điều chỉnh số dư'), findsOneWidget);
      expect(find.text('Cần mã bảo mật quản trị để sửa'), findsOneWidget);
      expect(find.text('20000'), findsOneWidget);

      repo
        ..fail = null
        ..hold = Completer<void>();
      await t.tap(find.text('Trừ (−)'));
      await t.pump();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Điều chỉnh số dư'), findsNothing);
      expect(find.text('Đã trừ 20.000đ khỏi số dư của An'), findsOneWidget);
      expect(
          team.store.ledgerOf('p0').where((e) => e.type == LedgerType.adjust).single.amount, -20000);
    }, variant: ios);

    testWidgets(
        'điều chỉnh lúc mạng chậm: đang lưu thì khoá Cộng / Trừ và các ô; câu báo đúng dấu đã '
        'ghi vào sổ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await _menu(t, 'Điều chỉnh số dư');
      final amount = find.byType(AmountField);
      await t.enterText(amount, '20000');
      repo.hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      // Thấy nhầm dấu, bấm Trừ trong lúc chờ: không đổi được nữa (số Cộng đã
      // gửi đi rồi).
      final segments = find.byType(SegmentedButton<bool>);
      expect(t.widget<SegmentedButton<bool>>(segments).onSelectionChanged, isNull);
      await t.tap(find.text('Trừ (−)'), warnIfMissed: false);
      await t.pump();
      expect(t.widget<SegmentedButton<bool>>(segments).selected, {false});
      // Ô số tiền và lý do cũng khoá.
      await t.tap(amount, warnIfMissed: false);
      await t.pump();
      expect(_focused(t, amount), isFalse, reason: 'ô số tiền không nhận con trỏ khi đang lưu');
      await t.enterText(amount, '90000');
      await t.pump();
      expect(find.text('90000'), findsNothing);
      expect(_inner(t, _field('Lý do')).enabled, isFalse);

      repo.hold!.complete();
      await t.pump();
      await team.settle(t);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Điều chỉnh số dư'), findsNothing);
      expect(team.store.ledgerOf('p0').where((e) => e.type == LedgerType.adjust).single.amount, 20000);
      expect(find.text('Đã cộng 20.000đ vào số dư của An'), findsOneWidget);
    }, variant: ios);

    testWidgets('điều chỉnh lúc mất mạng: sau vài giây đóng hộp thoại, báo đã lưu trên máy',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await _menu(t, 'Điều chỉnh số dư');
      await t.enterText(find.byType(AmountField), '20000');
      repo.hold = Completer<void>();
      await t.tap(find.text('Lưu'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget);
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Điều chỉnh số dư'), findsNothing);
      expect(find.text(_offline), findsOneWidget);
      repo.hold!.complete();
      await team.settle(t);
    }, variant: ios);

    for (final scale in [2.0, 2.35]) {
      testWidgets('điều chỉnh lưu lỗi, chữ x$scale (SE): câu báo lỗi tự cuộn vào tầm nhìn',
          (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        final (repo, app) = await _slow(t, team);
        await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
        await team.settle(t);
        await t.tap(find.byType(PopupMenuButton<String>));
        await t.pumpAndSettle();
        await t.tap(find.text('Điều chỉnh số dư'));
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        await t.enterText(find.byType(AmountField), '20000');
        repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        await t.tap(find.text('Lưu'));
        await setKeyboard(t, 0);
        await t.pumpAndSettle();
        expect(find.text('Điều chỉnh số dư'), findsOneWidget);
        _expectInDialogView(t, _netError, 'điều chỉnh x$scale');
        expect(find.text('20000'), findsOneWidget, reason: 'giữ số đã gõ để thử lại');
      }, variant: ios);
    }

    for (final (d, scale) in [
      (Device.se, 1.0),
      (Device.se, 2.0),
      (Device.iphone15, 1.0),
      (Device.iphone15, 2.0),
    ]) {
      testWidgets('điều chỉnh (${d.name}, chữ x$scale, bàn phím mở): phím Tiếp ở Số tiền sang Lý '
          'do, không nhảy vào nút Huỷ', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p3')));
        await team.settle(t);
        await _menu(t, 'Điều chỉnh số dư');
        await _expectNext(t, d, 'Số tiền', 'Lý do', 'điều chỉnh');
      }, variant: ios);
    }

    testWidgets(
        'bàn phím thật gửi xuống iPhone: Số tiền là bàn phím số có dấu (có phím Tiếp, có '
        'chữ để gõ 50k), Lý do là bàn phím chữ có phím Xong', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await _menu(t, 'Điều chỉnh số dư');
      expect(_focused(t, find.byType(AmountField)), isTrue);
      // iOS chọn bàn phím theo cấu hình này: số + signed là bàn phím "số và dấu
      // câu" (có phím Return, có ABC); chỉ decimal là bàn phím số thập phân,
      // không có phím Return.
      // Bản Flutter mới gửi thêm khoá khác (vd. 'password'): chỉ so các khoá chọn bàn phím.
      var args = t.testTextInput.setClientArgs!;
      expect(
          args['inputType'],
          allOf(containsPair('name', 'TextInputType.number'), containsPair('signed', true),
              containsPair('decimal', true)));
      expect(args['inputAction'], 'TextInputAction.next');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pumpAndSettle();
      expect(_focused(t, _field('Lý do')), isTrue);
      args = t.testTextInput.setClientArgs!;
      expect((args['inputType'] as Map)['name'], 'TextInputType.text');
      expect(args['inputAction'], 'TextInputAction.done');
      expect(args['textCapitalization'], 'TextCapitalization.sentences');
    }, variant: ios);

    testWidgets(
        'chữ AX3 / AX5 (SE): tên đầy đủ trong thẻ số dư không bị cắt "…", kể cả tên năm '
        'chữ', (t) async {
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        await teamDoc.collection('players').doc('p4').update({'name': 'Nguyễn Hoàng Bảo Ngọc Anh'});
      });
      for (final scale in [2.35, 3.12]) {
        useDevice(t, Device.se, textScale: scale);
        for (final id in ['p3', 'p4']) {
          await t.pumpWidget(const SizedBox());
          await t.pumpWidget(team.app(PlayerDetailScreen(playerId: id)));
          await team.settle(t);
          expect(t.takeException(), isNull);
          final name = team.store.playerById(id)!.name;
          final inCard = find.descendant(of: find.byType(Card).first, matching: find.text(name));
          final p = t.renderObject<RenderParagraph>(inCard);
          expect(p.didExceedMaxLines, isFalse, reason: '"$name" x$scale bị cắt');
          expect(p.size.height, greaterThanOrEqualTo(p.getMaxIntrinsicHeight(p.size.width) - 0.5),
              reason: '"$name" x$scale: phải hiện đủ mọi dòng');
        }
      }
    }, variant: ios);

    testWidgets(
        'xoá giao dịch tự nhập ở lịch sử: hỏi lại rồi xoá, số dư giảm; chạm thùng rác không mở '
        'dòng; dòng tiền sân / nước tự sinh không có thùng rác', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final now = DateTime.now();
        await teamDoc.collection('ledger').doc('manual1').set({
          'playerId': 'p0',
          'amount': 39000,
          'type': 'adjust',
          'note': 'Bù tiền nước',
          'date': _ts(now),
          'createdAt': _ts(now),
        });
      });
      final (_, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      final before = team.store.balanceOf('p0');
      final tiles = t.widgetList<LedgerTile>(find.byType(LedgerTile)).toList();
      expect(tiles.map((e) => e.entry.type),
          containsAll([LedgerType.court, LedgerType.drink, LedgerType.adjust]));
      for (final tile in tiles) {
        expect(tile.onDelete != null, tile.entry.refId == null,
            reason: '${tile.entry.type.label} ${tile.entry.amount}');
      }
      final row = find.ancestor(of: find.text('Điều chỉnh'), matching: find.byType(LedgerTile));
      await t.tap(find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
      await t.pumpAndSettle();
      expect(find.text('Xoá giao dịch này?'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget,
          reason: 'chỉ hộp hỏi lại, không mở thêm hộp xem giao dịch phía sau');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(team.store.ledgerOf('p0').any((e) => e.id == 'manual1'), isFalse);
      expect(team.store.balanceOf('p0'), before - 39000);
      expect(find.byType(SnackBar), findsNothing, reason: 'xoá xong thì dòng biến mất là đủ');
    }, variant: ios);

    testWidgets('xoá giao dịch: người thường bấm thùng rác thì hỏi mã quản trị trước', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      final row = find.ancestor(of: find.text('Nộp quỹ'), matching: find.byType(LedgerTile));
      await t.tap(find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.text('Xoá giao dịch này?'), findsNothing);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(team.store.ledgerOf('p0').where((e) => e.type == LedgerType.deposit), hasLength(1));
    }, variant: ios);

    testWidgets(
        'VoiceOver: nút thùng rác ở dòng lịch sử đọc "Xoá giao dịch" (không chỉ "nút"), vẫn là '
        'nút riêng, không gộp vào dòng', (t) async {
      useDevice(t, Device.iphone15);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      final row = find.ancestor(of: find.text('Nộp quỹ'), matching: find.byType(LedgerTile));
      final delete = find.descendant(of: row, matching: find.byIcon(Icons.delete_outline));
      final node = t.getSemantics(delete);
      expect(node, isSemantics(isButton: true, hasTapAction: true, tooltip: 'Xoá giao dịch'));
      final title = find.descendant(of: row, matching: find.text('Nộp quỹ'));
      expect(node.id, isNot(t.getSemantics(title).id), reason: 'nút xoá không bị gộp vào dòng');
      semantics.dispose();
    }, variant: ios);

    testWidgets('xoá giao dịch lúc mất mạng: sau vài giây báo đã xoá trên máy; lỗi thì báo rõ',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      Future<void> delete() async {
        final row = find.ancestor(of: find.text('Nộp quỹ'), matching: find.byType(LedgerTile));
        await t.tap(find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
        await t.pumpAndSettle();
        await t.tap(find.text('Xoá'));
        await t.pump();
      }

      // Bị từ chối (ví dụ máy khác vừa khoá quyền): báo lỗi, dòng vẫn còn.
      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      await delete();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Chưa xoá được: Cần mã bảo mật quản trị để sửa'), findsOneWidget);
      expect(team.store.ledgerOf('p0').where((e) => e.type == LedgerType.deposit), hasLength(1));

      // Mất mạng: không chờ mãi, báo đã xoá trên máy.
      repo
        ..fail = null
        ..hold = Completer<void>();
      await delete();
      await t.pump(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Đã xoá trên máy, sẽ gửi lên khi có mạng'), findsOneWidget);
      repo.hold!.complete();
      await team.settle(t);
      expect(team.store.ledgerOf('p0').where((e) => e.type == LedgerType.deposit), isEmpty);
    }, variant: ios);

    testWidgets(
        '#2 #60 hộp sửa người chơi / điều chỉnh số dư (SE, bàn phím chữ): không tràn, ô đang gõ '
        'không nằm dưới hàng nút, kể cả chữ lớn', (t) async {
      final team = await FakeTeam.create(t);
      for (final scale in [1.0, 1.35, 2.0]) {
        useDevice(t, Device.se, textScale: scale);
        await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p3')));
        await team.settle(t);

        await t.tap(find.byTooltip('Sửa'));
        await t.pumpAndSettle();
        // Chữ lớn thì hộp thoại cao hơn màn hình: cuộn tới ô rồi mới chạm.
        await t.ensureVisible(_field('Ghi chú'));
        await t.pumpAndSettle();
        await t.tap(_field('Ghi chú'));
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'sửa người chơi, chữ x$scale');
        expect(t.getRect(_field('Ghi chú')).bottom,
            lessThanOrEqualTo(t.getRect(find.widgetWithText(FilledButton, 'Lưu')).top),
            reason: 'sửa người chơi, chữ x$scale');
        await t.tap(find.text('Huỷ'));
        await setKeyboard(t, 0);
        await t.pumpAndSettle();

        await _menu(t, 'Điều chỉnh số dư');
        await t.ensureVisible(_field('Lý do'));
        await t.pumpAndSettle();
        await t.tap(_field('Lý do'));
        await setKeyboard(t, Device.se.keyboard);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'điều chỉnh số dư, chữ x$scale');
        expect(t.getRect(_field('Lý do')).bottom,
            lessThanOrEqualTo(t.getRect(find.widgetWithText(FilledButton, 'Lưu')).top),
            reason: 'điều chỉnh số dư, chữ x$scale');
        await t.tap(find.text('Huỷ'));
        await setKeyboard(t, 0);
        await t.pumpAndSettle();
      }
    }, variant: ios);

    testWidgets('#63 xoá người chơi: hộp chờ không tắt được; xong thì về danh sách và báo', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      repo.hold = Completer<void>();
      await _menu(t, 'Xoá người chơi');
      expect(find.text('Xoá Cường?'), findsOneWidget);
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text(_deleting), findsOneWidget);
      // Chạm vùng tối, nút quay lại không tắt được; menu xoá không mở lại được.
      await _tapBarrier(t);
      await t.pump(const Duration(milliseconds: 300));
      await t.binding.handlePopRoute();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text(_deleting), findsOneWidget);
      await t.tap(find.byType(PopupMenuButton<String>), warnIfMissed: false);
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Xoá người chơi'), findsNothing);

      repo.hold!.complete();
      await team.settle(t, rounds: 6);
      await t.pump(const Duration(milliseconds: 600));
      expect(find.text(_deleting), findsNothing);
      expect(find.byType(PlayerDetailScreen), findsNothing);
      expect(find.byType(PlayersScreen), findsOneWidget);
      expect(find.text('Đã xoá Cường và tính lại tiền các buổi liên quan'), findsOneWidget);
      expect(team.store.playerById('p2'), isNull);
    }, variant: ios);

    testWidgets('#63 xoá lâu: hiện "Ẩn đi" để không bị kẹt; ẩn rồi vẫn xoá tiếp và báo khi xong',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      repo.hold = Completer<void>();
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Ẩn đi'), findsNothing);
      await t.pump(const Duration(seconds: 7));
      expect(find.text('Ẩn đi'), findsOneWidget);
      await t.tap(find.text('Ẩn đi'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(find.text(_deleting), findsNothing);
      expect(find.byType(PlayerDetailScreen), findsNothing);
      expect(find.byType(PlayersScreen), findsOneWidget);

      repo.hold!.complete();
      await team.settle(t, rounds: 6);
      await t.pump(const Duration(milliseconds: 600));
      expect(find.byType(PlayersScreen), findsOneWidget, reason: 'không quay lui thêm trang nào');
      expect(find.text('Đã xoá Cường và tính lại tiền các buổi liên quan'), findsOneWidget);
      expect(team.store.playerById('p2'), isNull);
    }, variant: ios);

    testWidgets('#63 ẩn hộp chờ rồi bấm xoá lại người đó: báo đang xoá, không xoá lần hai',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      repo.hold = Completer<void>();
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(seconds: 7));
      await t.tap(find.text('Ẩn đi'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      // Chưa xoá xong nên tên vẫn còn trong danh sách: mở lại, bấm xoá lần nữa.
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Đang xoá Cường, chờ xong đã'), findsOneWidget);
      expect(find.text(_deleting), findsNothing);
      expect(repo.deletes, 1);
      // Câu "Đang xoá…" là thanh báo thường: lời dặn đừng tắt app của lần xoá
      // đầu (quá 8 giây, chưa vào máy) vẫn còn ở dải dưới cùng.
      expect(_inStrip(savingSlowly), findsOneWidget);

      repo.hold!.complete();
      await team.settle(t, rounds: 6);
      // Câu "Đang xoá…" đã hiện trọn (không còn lời dặn nào xếp trước nó): câu
      // kết quả thay nó qua vài khung hình.
      await t.pumpAndSettle();
      expect(repo.deletes, 1);
      expect(_inStrip(savingSlowly), findsNothing);
      expect(team.store.playerById('p2'), isNull);
      expect(find.text('Đã xoá Cường và tính lại tiền các buổi liên quan'), findsOneWidget);
      expect(find.text('Người chơi đã bị xoá'), findsOneWidget);
    }, variant: ios);

    testWidgets('#63 xoá lỗi: báo lỗi, ở lại trang chi tiết', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final (repo, app) = await _slow(t, team);
      await t.pumpWidget(app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      repo.fail = FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(find.text(_deleting), findsNothing);
      expect(find.byType(PlayerDetailScreen), findsOneWidget);
      expect(find.text('Xoá Cường chưa xong: Không kết nối được máy chủ, kiểm tra mạng rồi thử lại'),
          findsOneWidget);
    }, variant: ios);

    testWidgets(
        'xoá người chơi lúc mất mạng (iPhone 15): các bước xoá vào máy ngay, máy chủ chưa nhận; '
        'quá 8 giây thì đóng hộp chờ, về danh sách, báo đã xoá trên máy (không dặn đừng tắt app); '
        'có mạng lại thì không báo gì thêm', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      team.goOffline();
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      // Firestore giả chạy các bước ngoài đồng hồ giả: chừng 2 giây là vào máy hết.
      await _landSteps(t, team);
      late bool gone;
      await t.runAsync(() async {
        gone = !(await team.teamDoc.collection('players').doc('p2').get()).exists;
      });
      expect(gone, isTrue, reason: 'tiền đề: người chơi đã xoá trên máy');
      expect((await team.session(t, 's0')).mentions('p2'), isFalse,
          reason: 'tiền đề: buổi đã chốt đã tính lại trên máy');
      expect((await team.session(t, 's1')).mentions('p2'), isFalse);
      expect(find.text(_deleting), findsOneWidget, reason: 'chờ máy chủ nhận tối đa 8 giây');
      await t.pump(const Duration(seconds: 5));
      expect(find.text('Ẩn đi'), findsOneWidget, reason: 'tiền đề: quá 6 giây, hộp chờ giải thích');
      expect(_shownContaining('Đừng tắt'), findsNothing,
          reason: 'các bước đã nằm trong máy: tắt app cũng không mất, không được dặn đừng tắt');

      await t.pump(const Duration(seconds: 2));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(find.text(_deleting), findsNothing,
          reason: 'trước đây hộp chờ quay mãi, bảo đừng tắt app tới khi có mạng');
      expect(find.byType(PlayerDetailScreen), findsNothing);
      expect(find.byType(PlayersScreen), findsOneWidget);
      expect(_inSnack(_deletedOnDevice), findsOneWidget);
      expect(find.textContaining('Đừng tắt'), findsNothing,
          reason: 'đã nằm trong máy: tắt app cũng không mất');
      expect(find.text('Cường'), findsNothing, reason: 'danh sách đã bỏ người vừa xoá');

      // Có mạng lại: máy chủ nhận hết, không báo gì thêm.
      team.goOnline();
      await team.settle(t, rounds: 6);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(t.takeException(), isNull);
    }, variant: ios);

    for (final scale in [1.0, 2.35]) {
      testWidgets(
          'xoá người chơi lúc sóng yếu (iPhone SE, chữ x$scale): quá 8 giây mà các bước xoá chưa vào '
          'máy thì hộp chờ báo mạng yếu, đừng tắt app, nút "Ẩn đi" không xê dịch; ẩn đi rồi danh sách '
          'vẫn dặn; vào máy rồi mới báo đã xoá trên máy', (t) async {
        useDevice(t, Device.se, textScale: scale);
        final team = await FakeTeam.create(t);
        final (repo, app) = await _slow(t, team);
        final server = Completer<void>();
        _goOffline(repo, server);
        await t.pumpWidget(app(const PlayersScreen()));
        await team.settle(t);
        await t.tap(find.text('Cường'));
        await t.pumpAndSettle();
        // Hàng đợi còn đang đọc máy chủ: chưa bước nào vào bộ nhớ máy.
        repo.hold = Completer<void>();
        await _menu(t, 'Xoá người chơi');
        await t.tap(find.text('Xoá'));
        await t.pump();
        await t.pump(const Duration(seconds: 7));
        final hide = t.getRect(find.text('Ẩn đi'));
        expect(_shownInDialog(savingSlowly), findsNothing, reason: 'chưa quá 8 giây');
        await t.pump(const Duration(seconds: 2));
        expect(_shownInDialog(savingSlowly), findsOneWidget,
            reason: 'chưa vào máy: tắt app lúc này là mất lần xoá');
        expect(t.getRect(find.text('Ẩn đi')), hide,
            reason: 'câu báo hiện ra sau thì nút "Ẩn đi" nhảy dưới ngón tay');
        expect(find.textContaining('trên máy'), findsNothing, reason: 'chưa vào máy');

        await t.tap(find.text('Ẩn đi'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        expect(find.byType(PlayersScreen), findsOneWidget);
        expect(find.byType(PlayerDetailScreen), findsNothing);
        expect(_inStrip(savingSlowly), findsOneWidget,
            reason: 'ẩn hộp chờ rồi vẫn phải dặn đừng tắt app');
        await t.pump(const Duration(seconds: 30));
        await t.pumpAndSettle();
        expect(_inStrip(savingSlowly), findsOneWidget,
            reason: 'còn chưa vào máy thì lời dặn còn đó');

        // Các bước xoá vào máy (máy chủ vẫn chưa nhận).
        repo.hold!.complete();
        await _landSteps(t, team);
        await t.pump(const Duration(milliseconds: 600));
        expect(_inSnack(_deletedOnDevice), findsOneWidget);
        expect(find.text(savingSlowly), findsNothing);
        expect(team.store.playerById('p2'), isNull);

        // Có mạng lại: không báo gì thêm.
        server.complete();
        await team.settle(t, rounds: 6);
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'xoá người chơi lúc mất mạng rồi máy chủ từ chối về sau (iPhone 15): đã báo xoá trên máy '
        'thì vẫn báo "chưa xong" kèm lý do; người chơi hiện lại thì xoá lại được ngay', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayersScreen()));
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      final server = Completer<void>();
      _goOffline(team.repo, server);
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await _landSteps(t, team);
      await t.pump(const Duration(seconds: 7));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(_inSnack(_deletedOnDevice), findsOneWidget, reason: 'tiền đề');
      expect(find.byType(PlayersScreen), findsOneWidget);

      // Máy chủ từ chối (vd. mã quản trị vừa đổi ở máy khác).
      server.completeError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
      await team.settle(t);
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(_inSnack('Xoá Cường chưa xong: Cần mã bảo mật quản trị để sửa'), findsOneWidget,
          reason: 'đã báo "đã xoá trên máy" thì lúc bị từ chối phải nói rõ là chưa xoá được');
      expect(t.takeException(), isA<FirebaseException>(),
          reason: 'lỗi về muộn vẫn tới bộ báo lỗi chung');

      // Firestore thật hoàn tác lệnh bị từ chối: người chơi hiện lại trên máy.
      await t.runAsync(() => team.teamDoc.collection('players').doc('p2').set(
          {'name': 'Cường', 'active': true, 'createdAt': Timestamp.now()}));
      team.repo.sendBatch = FakeTeam.fakeSend;
      await team.settle(t);
      await t.tap(find.text('Cường'));
      await t.pumpAndSettle();
      await _menu(t, 'Xoá người chơi');
      await t.tap(find.text('Xoá'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Đang xoá Cường, chờ xong đã'), findsNothing,
          reason: 'lần xoá trước đã hỏng: phải cho xoá lại');
      await _landSteps(t, team);
      await t.pump(const Duration(milliseconds: 600));
      expect(_inSnack('Đã xoá Cường và tính lại tiền các buổi liên quan'), findsOneWidget);
      expect(team.store.playerById('p2'), isNull);
    }, variant: ios);

    testWidgets('#62 tên đầy đủ hiện trong thẻ số dư (thanh tiêu đề cắt mất phần cuối)', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p3')));
      await team.settle(t);
      const name = 'Nguyễn Thị Phương Thảo';
      final inCard = find.descendant(of: find.byType(Card).first, matching: find.text(name));
      expect(inCard, findsOneWidget);
      expect(t.renderObject<RenderParagraph>(inCard).didExceedMaxLines, isFalse);
      final inBar = find.descendant(of: find.byType(AppBar), matching: find.text(name));
      expect(t.renderObject<RenderParagraph>(inBar).didExceedMaxLines, isTrue,
          reason: 'đây là lý do phải hiện thêm tên trong thẻ');
    }, variant: ios);

    testWidgets('#64 chữ cỡ AX3: thẻ số dư không tràn, số dư 7 chữ số không bị bẻ đôi', (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final now = DateTime.now();
        await teamDoc.collection('ledger').add({
          'playerId': 'p4',
          'amount': 12500000,
          'type': 'deposit',
          'note': 'Nộp cả năm',
          'date': _ts(now.subtract(const Duration(days: 3))),
          'createdAt': _ts(now),
        });
        await teamDoc.collection('ledger').add({
          'playerId': 'p4',
          'amount': -14250000,
          'type': 'adjust',
          'note': 'Trả hộ tiền vợt',
          'date': _ts(now.subtract(const Duration(days: 2))),
          'createdAt': _ts(now),
        });
      });
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p4')));
      await team.settle(t);
      expect(t.takeException(), isNull);
      final bal = team.store.balanceOf('p4');
      expect(bal, lessThan(-1000000));
      final balance = find.descendant(of: find.byType(Card).first, matching: find.text(vnd(bal)));
      expect(t.renderObject<RenderBox>(balance).size.height, lessThan(30 * 2.35 * 2),
          reason: 'một dòng, không bẻ đôi con số');
      // Hai ô Đã nộp / Đã chi (mỗi ô nửa thẻ) cũng thu nhỏ số chứ không bẻ đôi.
      final entries = team.store.ledgerOf('p4');
      final paid = entries.where((e) => e.amount > 0).fold(0, (a, e) => a + e.amount);
      final spent = entries.where((e) => e.amount < 0).fold(0, (a, e) => a - e.amount);
      expect(paid, greaterThanOrEqualTo(12500000));
      expect(spent, greaterThanOrEqualTo(14250000));
      for (final v in [paid, spent]) {
        final total = find.descendant(of: find.byType(Card).first, matching: find.text(vnd(v)));
        expect(t.renderObject<RenderBox>(total).size.height,
            lessThan(_fontSize(t, total) * 2.35 * 2),
            reason: 'ô tổng ${vnd(v)}: một dòng');
        expect(t.getRect(total).right, lessThanOrEqualTo(Device.se.size.width));
      }
    }, variant: ios);

    testWidgets('#65 lịch sử: chạm một dòng để đọc trọn ghi chú dài; số tiền không bé hơn chữ',
        (t) async {
      useDevice(t, Device.iphone15);
      const longNote = 'Trả lại tiền nước buổi 12/11 vì bị tính nhầm hai chai Revive '
          'và một chai Bò húc của người đi cùng';
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final now = DateTime.now();
        await teamDoc.collection('ledger').add({
          'playerId': 'p0',
          'amount': 39000,
          'type': 'adjust',
          'note': longNote,
          'date': _ts(now),
          'createdAt': _ts(now),
        });
      });
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      final row = find.ancestor(of: find.text('Điều chỉnh'), matching: find.byType(LedgerTile));
      final money = find.descendant(of: row, matching: find.byType(MoneyText));
      expect(_fontSize(t, money), greaterThanOrEqualTo(_fontSize(t, find.text('Điều chỉnh'))));
      expect(find.text(longNote), findsNothing, reason: 'trong dòng chỉ hiện một dòng ghi chú');
      await t.tap(find.text('Điều chỉnh'));
      await t.pumpAndSettle();
      expect(find.text(longNote), findsOneWidget);
      await t.tap(find.text('Đóng'));
      await t.pumpAndSettle();
      expect(find.text(longNote), findsNothing);
    }, variant: ios);

    testWidgets('critic-3 người thường bấm "Nộp quỹ": hỏi mã quản trị TRƯỚC khi mở form', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, admin: false);
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
      expect(find.byType(DepositScreen), findsNothing);
      await t.tap(find.text('Huỷ'));
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsNothing);

      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), kAdminPin);
      await t.tap(find.text('Mở khoá'));
      await team.settle(t);
      await t.pumpAndSettle();
      expect(find.byType(DepositScreen), findsOneWidget);
    }, variant: ios);

    testWidgets('critic-7 nút "Nộp quỹ" không che dòng cuối của lịch sử (iPhone 15, có thanh Home)',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final now = DateTime.now();
        for (var i = 0; i < 14; i++) {
          await teamDoc.collection('ledger').add({
            'playerId': 'p0',
            'amount': 10000 + i,
            'type': 'adjust',
            'note': 'Lần $i',
            'date': _ts(now.subtract(Duration(days: 30 + i))),
            'createdAt': _ts(now),
          });
        }
      });
      await t.pumpWidget(team.app(const PlayerDetailScreen(playerId: 'p0')));
      await team.settle(t);
      await t.drag(verticalList(), const Offset(0, -4000));
      await t.pumpAndSettle();
      final last = find.byType(LedgerTile).last;
      expect(t.getRect(last).bottom,
          lessThanOrEqualTo(t.getRect(find.byType(FloatingActionButton)).top));
    }, variant: ios);
  });

  group('Chia sẻ lên Zalo', () {
    testWidgets('buổi đã chốt còn lần sửa chưa lưu xong (mạng yếu): bản xem trước tính tiền theo '
        'số đang hiện ở màn chi tiết', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final store = team.store;
      late Completer<void> gate;
      await t.runAsync(() async {
        gate = Completer<void>();
        // Lần ghi đầu (một lần sửa buổi đang vote) chưa xong: lần sửa s0 xếp sau.
        final send = team.repo.sendBatch;
        var first = true;
        team.repo.sendBatch = (batch) {
          if (!first) return send(batch);
          first = false;
          final applied = gate.future.then((_) => send(batch).applied);
          return (applied: applied, acked: applied);
        };
        unawaited(store.editSession('s1', (l) => l.withAdminAnswer('p9', true, DateTime.now())));
        unawaited(store.editSession(
            's0',
            (l) => l.copyWith(drinks: {
                  ...l.drinks,
                  'p0': {...?l.drinks['p0'], 'd1': l.drinkQty('p0', 'd1') + 1},
                })));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      final view = store.sessionView('s0')!;
      final live = store.sessions.firstWhere((s) => s.id == 's0');
      final drink = store.settlementOf(view).drinkPerPlayer['p0']!;
      expect(drink, isNot(live.settlement.drinkPerPlayer['p0']), reason: 'lần sửa đổi tiền nước');
      await t.pumpWidget(team.app(ShareScreen(session: live)));
      await team.settle(t);
      expect(_preview(t), contains('nước ${vnd(drink)} → còn ${vnd(store.balanceAfter(view, 'p0'))}'));
      await t.runAsync(() async {
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await team.settle(t);
    }, variant: ios);

    testWidgets(
        '#34 mặc định (mở từ Tổng quan): không lặp danh sách cần nạp, quỹ chung, số tài khoản; '
        'mục đã có trong báo cáo số dư bị khoá', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      var text = _preview(t);
      expect(_count(text, 'CẦN NẠP THÊM'), 1);
      expect(_count(text, 'TCB 1903'), 1);
      expect(_count(text, 'Quỹ chung'), 1);
      for (final title in ['Danh sách sắp hết quỹ', 'Quỹ chung (']) {
        final tile = _tile(t, title);
        expect(tile.onChanged, isNull, reason: title);
        expect(tile.value, isTrue, reason: title);
      }
      // Vì sao hai mục bị khoá: ghi ngay ở mục "Số dư tất cả".
      expect(
          find.descendant(
              of: find.ancestor(
                  of: find.text('Số dư tất cả người chơi'), matching: find.byType(CheckboxListTile)),
              matching: find.text('Gồm cả danh sách sắp hết quỹ và quỹ chung')),
          findsOneWidget);
      expect(_tile(t, 'Thông tin chuyển khoản').onChanged, isNull,
          reason: 'số tài khoản đã nằm dưới danh sách cần nạp');

      // Bỏ "Số dư tất cả": hai mục kia mở khoá, hiện riêng, vẫn không lặp.
      await t.tap(find.text('Số dư tất cả người chơi'));
      await t.pump();
      text = _preview(t);
      expect(_tile(t, 'Quỹ chung (').onChanged, isNotNull);
      expect(_count(text, 'CẦN NẠP THÊM'), 1);
      expect(_count(text, 'TCB 1903'), 1);
      expect(_count(text, 'Quỹ chung'), 1);

      // Bỏ luôn danh sách cần nạp: thông tin chuyển khoản tự thêm, một lần.
      await t.tap(find.textContaining('Danh sách sắp hết quỹ'));
      await t.pump();
      text = _preview(t);
      expect(_count(text, 'CẦN NẠP THÊM'), 0);
      expect(_count(text, 'TCB 1903'), 1);
      expect(_tile(t, 'Thông tin chuyển khoản').onChanged, isNotNull);
    }, variant: ios);

    for (final scale in [1.0, 2.0]) {
      testWidgets(
          'chạm một mục (SE, chữ x$scale): không mục nào nhảy chỗ; chạm ô chọn buổi đang mờ là '
          'tích "Tổng kết buổi chơi"', (t) async {
        useDevice(t, Device.se, textScale: scale);
        // Màn cao để mọi mục cùng dựng (chỉ bề ngang là của SE).
        t.view.physicalSize = Size(Device.se.size.width, 3000) * 3;
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const ShareScreen()));
        await team.settle(t);
        final rows = find.byType(CheckboxListTile);
        expect(rows, findsNWidgets(6));
        List<Rect> rects() => [for (var i = 0; i < 6; i++) t.getRect(rows.at(i))];
        final start = rects();
        Future<void> tapAndCheck(Finder target, String what) async {
          await t.tap(target);
          await t.pumpAndSettle();
          expect(rects(), start, reason: 'chạm "$what" làm các mục nhảy chỗ');
        }

        await tapAndCheck(find.text('Số dư tất cả người chơi'), 'Số dư tất cả (bỏ)');
        expect(_tile(t, 'Danh sách sắp hết quỹ').onChanged, isNotNull);
        await tapAndCheck(find.textContaining('Danh sách sắp hết quỹ'), 'Sắp hết quỹ (bỏ)');
        expect(_tile(t, 'Thông tin chuyển khoản').onChanged, isNotNull,
            reason: 'không gửi danh sách cần nạp thì mục chuyển khoản mở khoá');
        final pick = find.byType(DropdownButton<String>);
        expect(t.widget<DropdownButton<String>>(pick).onChanged, isNull, reason: 'chưa tích thì mờ');
        await tapAndCheck(pick, 'ô chọn buổi đang mờ');
        expect(_tile(t, 'Tổng kết buổi chơi').value, isTrue);
        expect(t.widget<DropdownButton<String>>(pick).onChanged, isNotNull);
        expect(_preview(t), contains('TRỪ QUỸ TỪNG NGƯỜI'));
        await tapAndCheck(find.text('Tổng kết buổi chơi'), 'Tổng kết (bỏ)');
        await tapAndCheck(find.text('Số dư tất cả người chơi'), 'Số dư tất cả (tích)');
      }, variant: ios);
    }

    // (Chữ x2.0 trở lên thì riêng các mục đã cao hơn màn hình: bỏ tích không kéo được danh
    // sách về, không cần thử.)
    for (final (d, scale) in [(Device.se, 1.0), (Device.iphone15, 1.0), (Device.iphone15, 1.35)]) {
      testWidgets(
          'mở từ buổi đã chốt (${d.name}, chữ x$scale), vuốt xuống đọc hết bản xem trước rồi vuốt '
          'lên: bỏ tích "Tổng kết buổi chơi" thì bản xem trước ngắn lại mà không mục nào trượt '
          'dưới ngón tay; chạm tiếp mục chuyển khoản ngay chỗ cũ vẫn trúng', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        final s0 = team.store.sessions.firstWhere((s) => s.id == 's0');
        await t.pumpWidget(team.app(ShareScreen(session: s0)));
        await team.settle(t);
        await _swipeToEnd(t);
        final row = find.ancestor(
            of: find.text('Tổng kết buổi chơi'), matching: find.byType(CheckboxListTile));
        await _swipeBackTo(t, row);
        final position = t.state<ScrollableState>(verticalList()).position;
        expect(position.pixels, greaterThan(0), reason: 'danh sách đang cuộn giữa chừng');
        final bank = find.ancestor(
            of: find.text('Thông tin chuyển khoản'), matching: find.byType(CheckboxListTile));
        final rowAt = t.getRect(row);
        final bankAt = t.getRect(bank);
        expect(bankAt.bottom, lessThanOrEqualTo(_barTop(t)), reason: 'mục chuyển khoản đang thấy');
        final longPreview = _preview(t);

        await t.tap(find.text('Tổng kết buổi chơi'));
        await t.pump();
        for (var i = 0; i < 12; i++) {
          expect(t.getRect(row).top, closeTo(rowAt.top, 0.5),
              reason: 'khung hình $i sau khi chạm: mục vừa chạm trượt khỏi ngón tay');
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.pumpAndSettle();
        expect(_tile(t, 'Tổng kết buổi chơi').value, isFalse);
        expect(_preview(t).length, lessThan(longPreview.length), reason: 'bản xem trước ngắn lại');
        expect(t.getRect(row).top, closeTo(rowAt.top, 0.5));
        expect(t.getRect(bank).top, closeTo(bankAt.top, 0.5));

        // Chạm nhanh mục kế tiếp ngay chỗ nó vừa nằm: trúng đúng mục chuyển khoản.
        await t.tapAt(bankAt.center);
        await t.pumpAndSettle();
        expect(_tile(t, 'Thông tin chuyển khoản').value, isFalse, reason: 'bỏ tích đúng mục');
        expect(_tile(t, 'Tổng kết buổi chơi').value, isFalse);
        expect(t.getRect(row).top, closeTo(rowAt.top, 0.5));
        expect(t.getRect(bank).top, closeTo(bankAt.top, 0.5));
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    testWidgets(
        'bỏ tích lúc đang cuộn sâu (iPhone SE): chỗ trống giữ chỗ ở cuối mất khi vuốt lên lại; '
        'cuối danh sách là bản xem trước, không thừa khoảng trắng', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final s0 = team.store.sessions.firstWhere((s) => s.id == 's0');
      await t.pumpWidget(team.app(ShareScreen(session: s0)));
      await team.settle(t);
      await _swipeToEnd(t);
      await _swipeBackTo(t,
          find.ancestor(
              of: find.text('Tổng kết buổi chơi'), matching: find.byType(CheckboxListTile)));
      await t.tap(find.text('Tổng kết buổi chơi'));
      await t.pumpAndSettle();
      final keep = find.byType(KeepScrollExtent);
      final content = find.descendant(of: keep, matching: find.byType(KeyedSubtree)).first;
      expect(t.getSize(keep).height, greaterThan(t.getSize(content).height + 1),
          reason: 'lúc vừa bỏ tích: giữ chỗ trống ở cuối để danh sách không bị kéo về');

      // Vuốt lên một đoạn, vẫn ở giữa danh sách (chưa chạm đầu): tới phần có nội
      // dung là bỏ chỗ trống.
      final position = t.state<ScrollableState>(verticalList()).position;
      await t.drag(verticalList(), const Offset(0, 150));
      await t.pumpAndSettle();
      expect(position.pixels, greaterThan(0), reason: 'chưa vuốt chạm đầu danh sách');
      expect(t.getSize(keep).height, closeTo(t.getSize(content).height, 0.5),
          reason: 'đã vuốt lên tới phần có nội dung: bỏ chỗ trống');
      await _swipeToEnd(t);
      if (position.maxScrollExtent > 0) {
        // Cuối danh sách chỉ còn lề: dưới danh sách 16, thẻ 4, chữ trong thẻ 12 (+ dòng chữ).
        final gap =
            t.getRect(verticalList()).bottom - t.getRect(find.byType(SelectableText)).bottom;
        expect(gap, lessThanOrEqualTo(40), reason: 'còn ${gap}pt trắng dưới bản xem trước');
      }
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets('bỏ tích khi đang ở đầu danh sách (iPhone SE): không giữ chỗ trống nào', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      final longPreview = _preview(t);
      await t.tap(find.text('Số dư tất cả người chơi'));
      await t.pumpAndSettle();
      expect(_preview(t).length, lessThan(longPreview.length));
      final keep = find.byType(KeepScrollExtent);
      final content = find.descendant(of: keep, matching: find.byType(KeyedSubtree)).first;
      expect(t.getSize(keep).height, closeTo(t.getSize(content).height, 0.5));
    }, variant: ios);

    testWidgets(
        'ô chọn buổi (SE): đang gõ lời nhắn mà chạm ô chọn thì cất bàn phím; chọn lại đúng buổi '
        'đang chọn hay chạm ra ngoài đều đóng danh sách, bàn phím không bật lại', (t) async {
      useDevice(t, Device.se);
      final team = await FakeTeam.create(t);
      final s1 = team.store.sessions.firstWhere((s) => s.id == 's1');
      await t.pumpWidget(team.app(ShareScreen(session: s1)));
      await team.settle(t);
      final msg = find.widgetWithText(TextField, 'Lời nhắn thêm (tuỳ chọn)');
      // Ô lời nhắn đang giữ con trỏ (cuộn khuất rồi vẫn được giữ lại).
      bool typing() =>
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>() !=
          null;
      await _scrollJustInto(t, msg);
      await t.tap(msg);
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(typing(), isTrue);
      // Đưa ô chọn buổi vào tầm nhìn mà không chạm gì (bàn phím vẫn mở).
      t.state<ScrollableState>(verticalList()).position.jumpTo(0);
      await t.pumpAndSettle();
      final pick = find.byType(DropdownButton<String>);
      final items = find.byType(DropdownMenuItem<String>);
      await t.tap(pick);
      await t.pump();
      expect(typing(), isFalse, reason: 'chạm ô chọn là cất bàn phím');
      await setKeyboard(t, 0);
      await t.pumpAndSettle();
      expect(items.evaluate().length, greaterThan(1), reason: 'danh sách buổi đang mở');

      await t.tap(find.textContaining('[B1]').last);
      await t.pumpAndSettle();
      expect(items, findsOneWidget, reason: 'chọn lại đúng buổi đang chọn cũng đóng danh sách');
      expect(typing(), isFalse);
      expect(t.testTextInput.isVisible, isFalse);

      await t.tap(pick);
      await t.pumpAndSettle();
      expect(items.evaluate().length, greaterThan(1));
      await t.tapAt(Offset(5, Device.se.size.height - 40));
      await t.pumpAndSettle();
      expect(items, findsOneWidget, reason: 'chạm ra ngoài đóng danh sách');
      expect(t.widget<DropdownButton<String>>(pick).value, 's1');
      expect(t.testTextInput.isVisible, isFalse);
    }, variant: ios);

    testWidgets('#34 nhóm chưa nhập thông tin chuyển khoản: mục đó bị khoá và ghi rõ', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, settings: {'bankInfo': ''});
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      final tile = _tile(t, 'Thông tin chuyển khoản');
      expect(tile.onChanged, isNull);
      expect(tile.value, isFalse);
      expect(find.textContaining('Chưa có, nhập ở Cài đặt'), findsOneWidget);
    }, variant: ios);

    testWidgets('#35 nút Sao chép / Chia sẻ luôn thấy trên SE, kể cả lúc gõ lời nhắn', (t) async {
      useDevice(t, Device.se);
      t.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
      addTearDown(() => t.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      final share = find.widgetWithText(FilledButton, 'Chia sẻ');
      final copy = find.widgetWithText(OutlinedButton, 'Sao chép');
      expect(t.getRect(share).bottom, lessThanOrEqualTo(Device.se.size.height));
      expect(t.getRect(copy).bottom, lessThanOrEqualTo(Device.se.size.height));

      final msg = find.widgetWithText(TextField, 'Lời nhắn thêm (tuỳ chọn)');
      final field = t.widget<TextField>(msg);
      expect(field.textCapitalization, TextCapitalization.sentences);
      expect(field.minLines, 1);
      expect(field.maxLines, 4);
      await t.ensureVisible(msg);
      await t.pumpAndSettle();
      await t.tap(msg);
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isTrue);
      expect(t.takeException(), isNull);
      expect(t.getRect(share).bottom,
          lessThanOrEqualTo(Device.se.size.height - Device.se.keyboard),
          reason: 'thanh nút nằm ngay trên bàn phím');
      await t.enterText(msg, 'Tối nay nghỉ nhé');
      await t.pump();
      expect(_preview(t), startsWith('Tối nay nghỉ nhé'));
      await t.tap(copy);
      await t.pump();
      expect(find.text('Đã sao chép, dán vào Zalo'), findsOneWidget);
    }, variant: ios);

    for (final (d, scale) in [(Device.se, 1.0), (Device.iphone15, 1.0), (Device.se, 2.0)]) {
      testWidgets(
          'Sao chép (${d.name}, chữ x$scale): báo "Đã sao chép" nổi trên hàng nút, bấm Chia sẻ '
          'được ngay', (t) async {
        useDevice(t, d, textScale: scale);
        t.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
        addTearDown(() => t.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null));
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const ShareScreen()));
        await team.settle(t);
        final share = find.widgetWithText(FilledButton, 'Chia sẻ');
        final copy = find.widgetWithText(OutlinedButton, 'Sao chép');

        void expectBarFree(String when) {
          final snack = t.getRect(
              find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
          expect(snack.bottom, lessThanOrEqualTo(_barTop(t)),
              reason: '$when: thông báo $snack đè lên hàng nút (từ ${_barTop(t)})');
          // Chạm giữa nút Chia sẻ trúng nút, không trúng thông báo.
          final hit = t.hitTestOnBinding(t.getCenter(share)).path.map((e) => e.target);
          expect(hit, contains(t.renderObject(share)), reason: '$when: chạm Chia sẻ trúng thông báo');
        }

        // Đang gõ lời nhắn (bàn phím mở) thì bấm Sao chép: chạm nút là cất bàn phím.
        final msg = find.widgetWithText(TextField, 'Lời nhắn thêm (tuỳ chọn)');
        await _scrollJustInto(t, msg);
        await t.tap(msg);
        await setKeyboard(t, d.keyboard);
        await t.pumpAndSettle();
        await t.enterText(msg, 'Tối nay nghỉ nhé');
        await t.pump();
        await t.tap(copy);
        await setKeyboard(t, 0);
        await t.pumpAndSettle();
        expect(find.text('Đã sao chép, dán vào Zalo'), findsOneWidget);
        expectBarFree('sau khi gõ lời nhắn');
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();

        // Bấm lại lúc không có bàn phím.
        await t.tap(copy);
        await t.pumpAndSettle();
        expect(find.text('Đã sao chép, dán vào Zalo'), findsOneWidget);
        expectBarFree('bấm lần hai');
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
      }, variant: ios);
    }

    /// Câu báo dài (hai dòng) của một việc khác, để hiện lâu: nội dung không quan
    /// trọng, chỉ cần thanh báo cao ít nhất bằng câu báo dài của app.
    const longSnack = 'Câu báo dài của một việc khác, còn hiện ở đáy màn hình tới khi người '
        'dùng cất đi hay có câu báo mới thay.';

    for (final d in [Device.se, Device.iphone15]) {
      testWidgets(
          '${d.name}: thanh báo dài của việc khác hiện lâu lúc đang ở Chia sẻ thì nằm trên hàng '
          'nút, bấm Sao chép / Chia sẻ vẫn trúng nút; sao chép rồi quay ra ngay thì câu "Đã sao '
          'chép" về chỗ thường, không lơ lửng giữa màn', (t) async {
        useDevice(t, d);
        t.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
        addTearDown(() => t.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null));
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(Builder(
          builder: (context) => Scaffold(
            appBar: AppBar(title: const Text('Tổng quan')),
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.push(
                    context, MaterialPageRoute<void>(builder: (_) => const ShareScreen())),
                child: const Text('Mở Chia sẻ'),
              ),
            ),
          ),
        )));
        await t.tap(find.text('Mở Chia sẻ'));
        await t.pumpAndSettle();
        await team.settle(t);
        final share = find.widgetWithText(FilledButton, 'Chia sẻ');
        final copy = find.widgetWithText(OutlinedButton, 'Sao chép');
        Rect snackRect() => t.getRect(
            find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);

        ScaffoldMessenger.of(t.element(find.byType(ShareScreen))).showSnackBar(
            const SnackBar(content: Text(longSnack), duration: Duration(days: 1)));
        await t.pumpAndSettle();
        expect(find.text(longSnack), findsOneWidget);
        expect(snackRect().bottom, lessThanOrEqualTo(_barTop(t)),
            reason: 'thanh báo đè lên hàng nút');
        for (final button in [share, copy]) {
          final hit = t.hitTestOnBinding(t.getCenter(button)).path.map((e) => e.target);
          expect(hit, contains(t.renderObject(button)), reason: 'chạm nút trúng thanh báo');
        }

        await t.tap(copy);
        await t.pumpAndSettle();
        expect(find.text('Đã sao chép, dán vào Zalo'), findsOneWidget);
        expect(snackRect().bottom, lessThanOrEqualTo(_barTop(t)));
        Navigator.pop(t.element(find.byType(ShareScreen)));
        await t.pumpAndSettle();
        expect(find.byType(ShareScreen), findsNothing);
        expect(find.text('Đã sao chép, dán vào Zalo'), findsOneWidget);
        expect(snackRect().bottom, d.size.height,
            reason: 'thanh báo mang theo lề của hàng nút sang màn khác');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }

    for (final (d, scale) in [(Device.se, 1.0), (Device.iphone15, 1.0), (Device.se, 2.0)]) {
      testWidgets(
          'gõ lời nhắn (${d.name}, chữ x$scale): thấy luôn tiêu đề "Xem trước" và dòng đầu '
          'bản xem trước, không bị hàng nút / bàn phím che', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        await t.pumpWidget(team.app(const ShareScreen()));
        await team.settle(t);
        final msg = find.widgetWithText(TextField, 'Lời nhắn thêm (tuỳ chọn)');
        // Như người dùng: cuộn vừa tới khi thấy ô rồi chạm vào ô ngay chỗ đó.
        await _scrollJustInto(t, msg);
        await t.tap(msg);
        await setKeyboard(t, d.keyboard);
        await t.pumpAndSettle();
        await t.enterText(msg, 'Tối nay nghỉ nhé');
        await t.pumpAndSettle();
        expect(_preview(t), startsWith('Tối nay nghỉ nhé'));
        final barTop = _barTop(t);
        expect(barTop, lessThanOrEqualTo(d.size.height - d.keyboard), reason: 'hàng nút trên bàn phím');
        final field = t.getRect(msg);
        expect(field.top, greaterThanOrEqualTo(t.getRect(verticalList()).top));
        expect(field.bottom, lessThanOrEqualTo(barTop));
        expect(t.getRect(find.text('Xem trước')).bottom, lessThanOrEqualTo(barTop));
        final preview = find.byType(SelectableText);
        final line = t
            .state<EditableTextState>(
                find.descendant(of: preview, matching: find.byType(EditableText)))
            .renderEditable
            .preferredLineHeight;
        expect(t.getRect(preview).top + line, lessThanOrEqualTo(barTop),
            reason: 'dòng đầu bản xem trước (lời nhắn vừa gõ) bị hàng nút che');
      }, variant: ios);
    }

    testWidgets('chữ AX3 (SE): tiêu đề các mục không bị bẻ giữa từ', (t) async {
      useDevice(t, Device.se, textScale: 2.35);
      t.view.physicalSize = Size(Device.se.size.width, 3000) * 3;
      final team = await _bigBalances(t);
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      await t.tap(find.text('Tổng kết buổi chơi'));
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.byType(CheckboxListTile), findsNWidgets(6));
      expect(_brokenTitles(t), isEmpty);
    }, variant: ios);

    testWidgets('#35 chữ lớn trên SE (AX3 tới AX5): thanh nút và các mục không tràn', (t) async {
      useDevice(t, Device.se, textScale: 2.0);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      await t.tap(find.text('Tổng kết buổi chơi'));
      await t.pump();
      // AX5 (chữ lớn nhất của iOS, ≈ 53/17): hai nút chia đôi bề ngang, chữ
      // trong nút xuống dòng chứ không đẩy nút ra ngoài màn hình.
      for (final scale in [2.0, 3.12]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'cỡ chữ ×$scale');
        final share = t.getRect(find.widgetWithText(FilledButton, 'Chia sẻ'));
        final copy = t.getRect(find.widgetWithText(OutlinedButton, 'Sao chép'));
        expect(share.bottom, lessThanOrEqualTo(Device.se.size.height));
        expect(copy.left, greaterThanOrEqualTo(0));
        expect(share.right, lessThanOrEqualTo(Device.se.size.width));
      }
    }, variant: ios);

    testWidgets(
        '#109 tích "Tổng kết buổi chơi": chọn sẵn buổi đã chốt gần nhất, không phải buổi sắp tới '
        'đang vote', (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      await t.pumpWidget(team.app(const ShareScreen()));
      await team.settle(t);
      await t.tap(find.text('Tổng kết buổi chơi'));
      await t.pump();
      expect(t.widget<DropdownButton<String>>(find.byType(DropdownButton<String>)).value, 's0');
      final text = _preview(t);
      expect(text, contains('TRỪ QUỸ TỪNG NGƯỜI'));
      expect(text, isNot(contains('DỰ KIẾN')));
    }, variant: ios);

    testWidgets('#110 mở từ một buổi cũ ngoài 20 buổi gần nhất: ô chọn vẫn hiện đúng buổi đó',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        final now = DateTime.now();
        for (var i = 0; i < 25; i++) {
          final d = _ts(now.subtract(Duration(days: 10 + i)));
          await teamDoc
              .collection('sessions')
              .doc('x$i')
              .set({'title': 'Buổi $i', 'status': 'closed', 'date': d, 'createdAt': d});
        }
        final old = _ts(DateTime(now.year - 1, 3, 6, 19, 30));
        await teamDoc.collection('sessions').doc('old').set(
            {'location': 'Sân Mỹ Đình', 'status': 'closed', 'date': old, 'createdAt': old});
      });
      final old = team.store.sessions.firstWhere((s) => s.id == 'old');
      expect(team.store.sessions.take(20).any((s) => s.id == 'old'), isFalse);
      await t.pumpWidget(team.app(ShareScreen(session: old)));
      await team.settle(t);
      expect(t.takeException(), isNull);
      final label = '${fmtWeekday(old.date)} 19:30 · Sân Mỹ Đình';
      expect(find.text(label), findsOneWidget);
      expect(_preview(t), contains('📍 Sân Mỹ Đình'));
      // Mở ô chọn: buổi đó có trong danh sách để chọn lại.
      await t.tap(find.byType(DropdownButton<String>));
      await t.pumpAndSettle();
      expect(find.text(label), findsNWidgets(2), reason: 'trên nút và trong danh sách mở ra');
      expect(t.takeException(), isNull);
    }, variant: ios);

    testWidgets('#110 buổi đang chọn bị xoá ở máy khác: quay về buổi đã chốt gần nhất, không lỗi',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t);
      final s2 = team.store.sessions.firstWhere((s) => s.id == 's2');
      await t.pumpWidget(team.app(ShareScreen(session: s2)));
      await team.settle(t);
      expect(t.widget<DropdownButton<String>>(find.byType(DropdownButton<String>)).value, 's2');
      await t.runAsync(() => team.teamDoc.collection('sessions').doc('s2').delete());
      await team.settle(t);
      expect(t.takeException(), isNull);
      expect(t.widget<DropdownButton<String>>(find.byType(DropdownButton<String>)).value, 's0');
      expect(_preview(t), contains('CHIỀU T7 TUẦN TRƯỚC'));
    }, variant: ios);

    testWidgets('critic-6 nhãn buổi: mã [B1] khi đang vote, thứ, giờ, tiêu đề hoặc địa điểm',
        (t) async {
      useDevice(t, Device.iphone15);
      final team = await FakeTeam.create(t, extra: (db, teamDoc) async {
        // Buổi không đặt tiêu đề: nhãn lấy địa điểm.
        final d = DateTime.now().subtract(const Duration(days: 12));
        final at = _ts(DateTime(d.year, d.month, d.day, 6, 5));
        await teamDoc.collection('sessions').doc('s3').set(
            {'location': 'Sân Hoàng Mai', 'status': 'closed', 'date': at, 'createdAt': at});
      });
      Session byId(String id) => team.store.sessions.firstWhere((s) => s.id == id);
      final s1 = byId('s1');
      await t.pumpWidget(team.app(ShareScreen(session: s1)));
      await team.settle(t);
      expect(find.text('[B1] ${fmtWeekday(s1.date)} ${_hm(s1.date)} · Tối thứ 5 sân Cầu Giấy'),
          findsOneWidget);
      await t.tap(find.byType(DropdownButton<String>));
      await t.pumpAndSettle();
      final s2 = byId('s2'), s0 = byId('s0'), s3 = byId('s3');
      expect(find.text('[B2] ${fmtWeekday(s2.date)} ${_hm(s2.date)} · Chủ nhật'), findsWidgets);
      // Buổi đã chốt không ghi mã: mã đó đã nhường cho buổi đang mở.
      expect(find.text('${fmtWeekday(s0.date)} ${_hm(s0.date)} · Chiều t7 tuần trước'),
          findsWidgets);
      expect(find.text('${fmtWeekday(s3.date)} 06:05 · Sân Hoàng Mai'), findsWidgets);
    }, variant: ios);
  });
}
