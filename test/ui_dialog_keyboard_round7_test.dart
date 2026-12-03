// Hộp thoại có ô nhập trên iPhone (Thêm loại nước, Đổi giá, Đổi tên, Nộp vào
// quỹ chung, Thông tin chuyển khoản, lịch / đồng hồ khi gõ ngày giờ bằng bàn
// phím): hộp đi theo bàn phím ngay trong từng khung hình.
//
// Trước đây hộp tự co theo bàn phím bằng hiệu ứng 100ms của Flutter. Bàn phím
// đang mở mà dải "Mạng yếu… Đừng tắt app." hiện ra hay mất đi (một lần lưu
// khác chậm rồi vào máy), phần màn hình dành cho các màn ngắn đi / dài ra đúng
// bằng dải ngay trong khung hình đó: cả hộp nhảy 18–128pt rồi trượt về trong
// 100ms, chạm Huỷ / Thêm lúc đó trượt khỏi nút. Bàn phím trượt lên thì hàng
// nút chui dưới bàn phím vài khung hình (chữ lớn trên iPhone SE).
//
// Lúc đã yên (bàn phím mở hay cất) hộp nằm đúng chỗ cũ: giữa phần màn hình
// phía trên bàn phím, trừ lề của hộp, như Flutter vẫn xếp.
import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/screens/expenses/expenses_screen.dart';
import 'package:pickleball_fund/screens/fund/common_fund_screen.dart';
import 'package:pickleball_fund/screens/sessions/session_form_screen.dart';
import 'package:pickleball_fund/screens/settings/drink_types_screen.dart';
import 'package:pickleball_fund/screens/settings/qr_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/widgets/common.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

import 'support/harness.dart';

// ------------------------------------------------------------------ bộ dựng

/// Một hộp có ô nhập: mở từ màn nào, bằng thao tác gì, các nút cuối hộp.
class _Box {
  const _Box(this.name, this.screen, this.open, this.dialog, this.buttons, {this.inset = 24});
  final String name;
  final Widget Function() screen;

  /// Từ màn [screen] (bàn phím cất) mở hộp ra.
  final Future<void> Function(WidgetTester t) open;

  /// Loại widget của hộp: AlertDialog, lịch, đồng hồ.
  final Type dialog;

  /// Các nút cuối hộp: (loại nút, chữ).
  final List<(Type, String)> buttons;

  /// Lề trên / dưới Flutter chừa quanh hộp (đồng hồ lúc gõ giờ: 0).
  final double inset;
}

Future<void> _tapAndSettle(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _tapFab(WidgetTester t, String label) =>
    _tapAndSettle(t, find.widgetWithText(FloatingActionButton, label));

const _typeInDate = 'Chuyển sang chế độ nhập';
const _typeInTime = 'Chuyển sang chế độ nhập văn bản';

/// Form Tạo buổi: cất bàn phím của ô đầu rồi mở lịch / đồng hồ bằng [tile].
Future<void> _openFromSessionForm(WidgetTester t, Finder tile) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  await _tapAndSettle(t, tile);
}

final _boxes = <_Box>[
  _Box('Thêm loại nước', () => const DrinkTypesScreen(), (t) => _tapFab(t, 'Thêm loại nước'),
      AlertDialog, [(TextButton, 'Huỷ'), (FilledButton, 'Thêm')]),
  _Box('Đổi giá', () => const DrinkTypeDetailScreen(typeId: 'd1'), (t) => _tapFab(t, 'Đổi giá'),
      AlertDialog, [(TextButton, 'Huỷ'), (FilledButton, 'Lưu')]),
  _Box('Đổi tên', () => const DrinkTypeDetailScreen(typeId: 'd1'),
      (t) => _tapAndSettle(t, find.byTooltip('Đổi tên')),
      AlertDialog, [(TextButton, 'Huỷ'), (FilledButton, 'Lưu')]),
  _Box('Nộp vào quỹ chung', () => const CommonFundScreen(), (t) => _tapFab(t, 'Nộp quỹ chung'),
      AlertDialog, [(TextButton, 'Huỷ'), (FilledButton, 'Nộp')]),
  _Box('Thông tin chuyển khoản', () => const QrScreen(), (t) => _tapAndSettle(t, find.text('Sửa')),
      AlertDialog, [(TextButton, 'Huỷ'), (FilledButton, 'Lưu')]),
  // Lịch chọn ngày (ô ngày dùng chung của app), gõ ngày bằng bàn phím: mở từ
  // ô "Áp dụng từ ngày" của hộp Đổi giá.
  _Box('Đổi giá › Áp dụng từ ngày › gõ ngày', () => const DrinkTypeDetailScreen(typeId: 'd1'),
      (t) async {
    await _tapFab(t, 'Đổi giá');
    await _tapAndSettle(t, find.text('Áp dụng từ ngày'));
    await _tapAndSettle(t, find.byTooltip(_typeInDate));
  }, DatePickerDialog, [(TextButton, 'Huỷ'), (TextButton, 'OK')]),
  _Box('Tạo buổi › giờ chơi › gõ giờ', () => const SessionFormScreen(), (t) async {
    await _openFromSessionForm(t, find.byIcon(Icons.schedule));
    await _tapAndSettle(t, find.byTooltip(_typeInTime));
  }, TimePickerDialog, [(TextButton, 'Huỷ'), (TextButton, 'OK')], inset: 0),
  _Box('Tạo buổi › Hạn vote › gõ ngày', () => const SessionFormScreen(), (t) async {
    await _openFromSessionForm(t, find.text('Hạn vote'));
    await _tapAndSettle(t, find.byTooltip(_typeInDate));
  }, DatePickerDialog, [(TextButton, 'Huỷ'), (TextButton, 'OK')]),
  // Chọn xong ngày của hạn vote thì tới đồng hồ chọn giờ.
  _Box('Tạo buổi › Hạn vote › gõ giờ', () => const SessionFormScreen(), (t) async {
    await _openFromSessionForm(t, find.text('Hạn vote'));
    // Chữ rất lớn: lịch không đủ chỗ thì ẩn cả nút OK, gõ ngày thì vẫn có.
    await _tapAndSettle(t, find.byTooltip(_typeInDate));
    await _tapAndSettle(t, find.widgetWithText(TextButton, 'OK'));
    await _tapAndSettle(t, find.byTooltip(_typeInTime));
  }, TimePickerDialog, [(TextButton, 'Huỷ'), (TextButton, 'OK')], inset: 0),
];

Finder _fields(_Box b) =>
    find.descendant(of: find.byType(b.dialog), matching: find.byType(TextField));

List<Finder> _buttons(_Box b) => [
      for (final (type, label) in b.buttons)
        find.descendant(of: find.byType(b.dialog), matching: find.widgetWithText(type, label)),
    ];

/// Các phần cần đo của hộp đang mở. Mỗi phần tìm một lần rồi đo thẳng hộp vẽ
/// của nó (tìm lại trên cả cây mỗi khung hình thì rất chậm); phần nào bị dựng
/// lại thành phần mới (đồng hồ dựng lại ô giờ) thì mới tìm lại.
class _Parts {
  _Parts(this.finders) : _elements = [for (final f in finders) f.evaluate().single];
  final List<Finder> finders;
  final List<Element> _elements;

  Finder get first => finders.first;

  List<Rect> rects() => [for (var i = 0; i < finders.length; i++) _rect(i)];

  Rect _rect(int i) {
    if (!_elements[i].mounted) _elements[i] = finders[i].evaluate().single;
    final box = _elements[i].renderObject! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }
}

/// Các ô nhập và các nút cuối của hộp đang mở.
_Parts _parts(_Box b) {
  final fields = _fields(b);
  return _Parts([
    for (var i = 0; i < fields.evaluate().length; i++) fields.at(i),
    ..._buttons(b),
  ]);
}

/// Chỗ lệch lớn nhất (pt) của các cạnh giữa hai lần đo.
double _shift(List<Rect> a, List<Rect> b) {
  var worst = 0.0;
  for (var i = 0; i < a.length; i++) {
    for (final d in [
      a[i].left - b[i].left,
      a[i].top - b[i].top,
      a[i].right - b[i].right,
      a[i].bottom - b[i].bottom,
    ]) {
      worst = math.max(worst, d.abs());
    }
  }
  return worst;
}

String _r(Rect r) => '${r.top.toStringAsFixed(1)}..${r.bottom.toStringAsFixed(1)}';

/// Hai cỡ bàn phím chữ của mỗi máy (có / không có thanh gợi ý).
List<double> _keyboards(Device d) => d == Device.se ? [260, 216] : [336, 291];

/// Bàn phím cao [k] pt, báo như iOS: padding dưới đáy = max(0, thanh Home −
/// bàn phím) (dart:ui tính padding như vậy), viewPadding giữ nguyên.
void _keyboardAt(WidgetTester t, Device d, double k) {
  final dpr = t.view.devicePixelRatio;
  t.view.viewInsets = FakeViewPadding(bottom: k * dpr);
  t.view.padding = FakeViewPadding(top: d.top * dpr, bottom: math.max(0, d.bottom - k) * dpr);
}

/// Bàn phím trượt từ [from] tới [to] pt qua 15 khung hình 16ms (nhanh dần rồi
/// chậm dần, như iPhone); sau mỗi khung hình gọi [frame] với chiều cao lúc đó.
Future<void> _slide(
    WidgetTester t, Device d, double from, double to, void Function(double k) frame) async {
  for (var i = 1; i <= 15; i++) {
    final x = i / 15;
    final e = x < 0.5 ? 2 * x * x : 1 - (2 - 2 * x) * (2 - 2 * x) / 2;
    final k = from + (to - from) * e;
    _keyboardAt(t, d, k);
    await t.pump(const Duration(milliseconds: 16));
    frame(k);
  }
}

/// Lời dặn dài nhất có thể (dải ba dòng, cao nhất).
const _longNote = 'Chi phí "Mua bóng, nước và khăn lạnh cho cả nhóm chiều thứ bảy": mạng yếu, '
    'đang lưu vào máy… Đừng tắt app.';

/// Đo hộp qua 10 khung hình ngay sau lúc dải vừa hiện / mất, rồi lúc đã yên:
/// mỗi khung hình không nhích quá 0,5pt và không rời chỗ cũ [rest].
Future<void> _watch(WidgetTester t, _Parts parts, List<Rect> rest, String tag,
    List<String> problems) async {
  var prev = rest;
  var worstStep = 0.0, worstAway = 0.0;
  final away = <String>[];
  for (var i = 1; i <= 10; i++) {
    await t.pump(const Duration(milliseconds: 16));
    final now = parts.rects();
    worstStep = math.max(worstStep, _shift(now, prev));
    worstAway = math.max(worstAway, _shift(now, rest));
    away.add(_shift(now, rest).toStringAsFixed(1));
    prev = now;
  }
  await t.pumpAndSettle();
  final settled = _shift(parts.rects(), rest);
  if (worstStep >= 0.5 || worstAway >= 0.5 || settled >= 0.5) {
    problems.add('$tag: hộp rời chỗ cũ theo từng khung hình ${away.join(', ')}pt (bước lớn nhất '
        '${worstStep.toStringAsFixed(1)}pt), yên rồi lệch ${settled.toStringAsFixed(1)}pt');
  }
}

/// Hộp đã yên lúc bàn phím cao [k] pt đang mở: nằm giữa phần màn hình phía
/// trên bàn phím trừ lề của hộp (Flutter tự xếp như vậy), hộp cao hơn phần đó
/// thì chiếm trọn phần đó.
void _checkSettled(WidgetTester t, Device d, _Box b, double k, String tag, List<String> problems) {
  final surface = t.getRect(
      find.descendant(of: find.byType(b.dialog), matching: find.byType(Material)).first);
  final top = d.top + b.inset;
  final bottom = d.size.height - k - b.inset;
  if (surface.height < bottom - top - 0.5) {
    final off = surface.center.dy - (top + bottom) / 2;
    if (off.abs() > 0.5) {
      problems.add('$tag: hộp đã yên ${_r(surface)} lệch ${off.toStringAsFixed(1)}pt khỏi giữa '
          'phần trên bàn phím $top..$bottom');
    }
  } else if ((surface.top - top).abs() > 0.5 || (surface.bottom - bottom).abs() > 0.5) {
    problems.add('$tag: hộp đã yên ${_r(surface)}, phần trên bàn phím $top..$bottom');
  }
}

/// Màn gốc mở được màn chi phí và màn loại nước (như đi qua lại ở sân).
Widget _launcher() => Builder(
      builder: (context) {
        Widget open(String label, Widget Function() screen) => TextButton(
              onPressed: () =>
                  Navigator.push(context, MaterialPageRoute(builder: (_) => screen())),
              child: Text(label),
            );
        return Scaffold(
          body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              open('Mở chi phí', () => const ExpensesScreen()),
              open('Mở loại nước', () => const DrinkTypesScreen()),
            ]),
          ),
        );
      },
    );

/// Lưu thông tin chuyển khoản chờ máy chủ tới khi [hold] xong (completeError:
/// máy chủ từ chối).
class _HeldRepo extends TeamRepository {
  _HeldRepo(FakeFirebaseFirestore db) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }

  Completer<void>? hold;

  @override
  Future<void> updateSettings(Map<String, dynamic> data) async {
    final h = hold;
    if (h != null) await h.future;
    return super.updateSettings(data);
  }
}

/// TeamStore thật trên dữ liệu mẫu của [team], lưu qua [repo].
Future<TeamStore> _storeFor(WidgetTester t, FakeTeam team, TeamRepository repo) async {
  late TeamStore store;
  await t.runAsync(() async {
    store = TeamStore(repo, auth: team.auth);
    for (var i = 0; i < 100 && store.settings.bankInfo.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return store;
}

void main() {
  setUpAll(loadAppFonts);

  // ===================================================== dải hiện / mất lúc gõ
  group('Bàn phím đang mở, dải dặn đừng tắt app hiện rồi mất: hộp đứng yên', () {
    for (final b in _boxes) {
      for (final d in [Device.iphone15, Device.se]) {
        for (final scale in [1.0, 1.35, 2.0]) {
          testWidgets(
              '${d.name}, chữ x$scale, hộp "${b.name}": ô đang gõ và hàng nút không nhảy (dưới '
              '0,5pt mỗi khung hình), yên rồi vẫn đúng chỗ cũ', (t) async {
            useDevice(t, d, textScale: scale);
            final team = await FakeTeam.create(t);
            final home = b.screen();
            await t.pumpWidget(team.app(home));
            await team.settle(t);
            await t.pumpAndSettle();
            await b.open(t);
            final parts = _parts(b);
            await t.tap(parts.first);
            await t.pump();
            final saves = SlowSaves.of(t.element(find.byWidget(home)));
            final problems = <String>[];
            for (final k in _keyboards(d)) {
              _keyboardAt(t, d, k);
              await t.pumpAndSettle();
              _checkSettled(t, d, b, k, 'bàn phím ${k.round()}pt', problems);
              for (final text in [savingSlowly, _longNote]) {
                final tag = 'bàn phím ${k.round()}pt, dải ${text == _longNote ? 'ba' : 'một'} dòng';
                final rest = parts.rects();
                final note = saves.begin(text);
                await _watch(t, parts, rest, '$tag hiện', problems);
                final strip = t.getRect(find.byType(SlowSaveStrip));
                if (strip.top < d.size.height - k - 0.5) {
                  problems.add('$tag: tiền đề: dải ${_r(strip)} không nằm sau bàn phím');
                }
                note.end();
                await _watch(t, parts, rest, '$tag mất', problems);
                expect(find.byType(SlowSaveStrip), findsNothing);
              }
            }
            expect(problems, isEmpty);
            expect(t.takeException(), isNull);
          }, variant: ios);
        }
      }
    }
  });

  // ================================================== bàn phím trượt lên / xuống
  group('Bàn phím trượt lên rồi cất: hàng nút luôn nằm trên bàn phím, chỉ đi theo bàn phím', () {
    for (final b in _boxes) {
      for (final d in [Device.iphone15, Device.se]) {
        for (final scale in [1.0, 1.35, 2.0]) {
          testWidgets(
              '${d.name}, chữ x$scale, hộp "${b.name}", có và không có dải dặn: không khung hình '
              'nào hàng nút chui dưới bàn phím hay đi ngược chiều bàn phím', (t) async {
            useDevice(t, d, textScale: scale);
            final team = await FakeTeam.create(t);
            final home = b.screen();
            await t.pumpWidget(team.app(home));
            await team.settle(t);
            await t.pumpAndSettle();
            final problems = <String>[];
            for (final strip in [false, true]) {
              final mode = strip ? 'có dải dặn' : 'không có dải';
              final note = strip ? SlowSaves.of(t.element(find.byWidget(home))).begin() : null;
              await t.pumpAndSettle();
              await b.open(t);
              final buttons = _Parts(_buttons(b));
              await t.tap(_fields(b).first);
              await t.pump();
              final rest = buttons.rects();
              var prev = rest;
              final path = <String>[];
              void frame(double k, {required bool rising}) {
                final now = buttons.rects();
                final keyboardTop = d.size.height - k;
                for (var i = 0; i < now.length; i++) {
                  final step = now[i].bottom - prev[i].bottom;
                  final label = b.buttons[i].$2;
                  if (now[i].bottom > keyboardTop + 0.5) {
                    problems.add('$mode, bàn phím ${k.toStringAsFixed(0)}pt: nút "$label" '
                        '${_r(now[i])} chui dưới bàn phím (từ ${keyboardTop.toStringAsFixed(0)})');
                  }
                  if (rising ? step >= 0.5 : step <= -0.5) {
                    problems.add('$mode, bàn phím ${rising ? 'lên' : 'xuống'} '
                        '${k.toStringAsFixed(0)}pt: nút "$label" đi ngược chiều '
                        '${step.toStringAsFixed(1)}pt');
                  }
                }
                path.add(now.last.bottom.toStringAsFixed(0));
                prev = now;
              }

              await _slide(t, d, 0, d.keyboard, (k) => frame(k, rising: true));
              await t.pumpAndSettle();
              _checkSettled(t, d, b, d.keyboard, mode, problems);
              prev = buttons.rects();
              FocusManager.instance.primaryFocus?.unfocus();
              await _slide(t, d, d.keyboard, 0, (k) => frame(k, rising: false));
              await t.pumpAndSettle();
              final back = _shift(buttons.rects(), rest);
              if (back >= 0.5) {
                problems.add('$mode: cất bàn phím rồi hàng nút lệch chỗ cũ '
                    '${back.toStringAsFixed(1)}pt (${path.join(', ')})');
              }
              t.state<NavigatorState>(find.byType(Navigator).first).popUntil((r) => r.isFirst);
              await t.pumpAndSettle();
              note?.end();
              await t.pumpAndSettle();
            }
            expect(problems, isEmpty);
            expect(t.takeException(), isNull);
          }, variant: ios);
        }
      }
    }
  });

  // ================================================================ thật ở sân
  group('Xoá chi phí lúc sóng yếu trong lúc đang gõ tên loại nước mới', () {
    for (final d in [Device.iphone15, Device.se]) {
      for (final stripFirst in [false, true]) {
        testWidgets(
            stripFirst
                ? '${d.name}: lời dặn của lần xoá đã ở dải, mở Thêm loại nước gõ tên; lệnh xoá '
                    'vào máy (dải mất) giữa lúc gõ: hộp, ô đang gõ và hàng nút đứng yên'
                : '${d.name}: xoá chi phí lúc sóng yếu, đóng bảng ngay, sang Thêm loại nước gõ '
                    'tên; quá 8 giây (dải hiện) rồi lệnh xoá vào máy (dải mất) giữa lúc gõ: hộp, '
                    'ô đang gõ và hàng nút đứng yên', (t) async {
          useDevice(t, d);
          final team = await FakeTeam.create(t);
          await t.runAsync(() => team.repo.saveAndSettleExpense(Expense(
              id: 'e1',
              title: 'Mua bóng',
              amount: 900000,
              date: DateTime.now(),
              createdAt: DateTime.now())));
          await team.settle(t);
          await t.pumpWidget(team.app(_launcher()));
          await team.settle(t);
          await t.tap(find.text('Mở chi phí'));
          await t.pumpAndSettle();
          await t.tap(find.text('Mua bóng'));
          await t.pumpAndSettle();
          await t.tap(find.text('Xoá (hoàn tiền lại cho mọi người)'));
          await t.pumpAndSettle();
          // Sóng yếu: lệnh xoá chưa vào được bộ nhớ máy tới khi cổng mở.
          final gate = Completer<void>();
          team.repo.sendBatch = (batch) {
            final applied = gate.future.then((_) => batch.commit());
            return (applied: applied, acked: applied);
          };
          await t.tap(find.widgetWithText(FilledButton, 'Xoá'));
          await t.pump();
          await team.settle(t);
          if (stripFirst) {
            // Quá 8 giây lúc bảng còn mở (bảng tự dặn), đóng bảng thì dặn ở dải.
            await t.pump(const Duration(seconds: 9));
            await t.pump(const Duration(milliseconds: 300));
          }
          // Chạm vùng tối phía trên bảng: bảng đóng, việc xoá vẫn chạy tiếp.
          await t.tapAt(const Offset(200, 30));
          await t.pumpAndSettle();
          await t.tap(find.byType(BackButton));
          await t.pumpAndSettle();
          expect(find.byType(SlowSaveStrip), stripFirst ? findsOneWidget : findsNothing,
              reason: 'tiền đề: dải dặn ${stripFirst ? 'đã hiện' : 'chưa hiện (chưa tới 8 giây)'}');
          await t.tap(find.text('Mở loại nước'));
          await t.pumpAndSettle();
          final b = _boxes.first;
          await b.open(t);
          final parts = _parts(b);
          await t.tap(parts.first);
          _keyboardAt(t, d, d.keyboard);
          await t.pumpAndSettle();
          await t.enterText(parts.first, 'Trà đá');
          await t.pumpAndSettle();
          final rest = parts.rects();
          final problems = <String>[];
          var prev = rest;
          void measure(String when) {
            final now = parts.rects();
            final step = _shift(now, prev), away = _shift(now, rest);
            if (step >= 0.5 || away >= 0.5) {
              problems.add('$when: hộp nhích ${step.toStringAsFixed(1)}pt trong một khung hình, '
                  'lệch chỗ cũ ${away.toStringAsFixed(1)}pt');
            }
            prev = now;
          }

          if (!stripFirst) {
            // Đang gõ thì lần xoá quá 8 giây chưa vào máy: dải hiện.
            var shown = 0;
            for (var i = 0; i < 600 && shown < 10; i++) {
              await t.pump(const Duration(milliseconds: 16));
              if (find.byType(SlowSaveStrip).evaluate().isNotEmpty) shown++;
              measure('dải hiện');
            }
            expect(shown, 10, reason: 'tiền đề: quá 8 giây thì dải dặn hiện');
          }
          // Lệnh xoá vào máy: dải mất ngay giữa lúc gõ.
          gate.complete();
          var gone = 0;
          for (var i = 0; i < 100 && gone < 10; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
            await t.pump(const Duration(milliseconds: 16));
            if (find.byType(SlowSaveStrip).evaluate().isEmpty) gone++;
            measure('dải mất');
          }
          expect(gone, 10, reason: 'tiền đề: lệnh xoá vào máy thì dải mất');
          await team.settle(t);
          await t.pumpAndSettle();
          measure('đã yên');
          expect(problems, isEmpty);
          // Người dùng vẫn đang gõ tiếp được: chữ còn nguyên, con trỏ còn trong ô.
          final editable = t.state<EditableTextState>(
              find.descendant(of: parts.first, matching: find.byType(EditableText)));
          expect(editable.textEditingValue.text, 'Trà đá');
          expect(editable.widget.focusNode.hasFocus, isTrue);
          expect(t.takeException(), isNull);
        }, variant: ios);
      }
    }
  });

  // ============================================ câu lỗi của hộp chuyển khoản
  group('Thông tin chuyển khoản: dán nhiều dòng, bấm Lưu ngay, máy chủ từ chối', () {
    // Hộp cao lên ngay khi bàn phím cất: lần cuộn tới con trỏ (tính lúc bàn
    // phím còn mở) chạy nốt, vượt quá cuối rồi bật ngược theo đà. Câu lỗi hiện
    // ra lúc đó phải còn thấy trọn, không bị đà kéo khuất dưới hàng nút.
    for (final (d, scale) in [
      (Device.se, 1.0),
      (Device.se, 1.941),
      (Device.se, 2.353),
      (Device.iphone15, 2.353),
      (Device.iphone15, 2.765),
    ]) {
      testWidgets(
          '${d.name}, chữ x$scale: bàn phím cất ngay trong một khung hình (bàn phím rời, '
          'Android), câu lỗi vẫn hiện trọn trên hàng nút, chữ đã dán còn nguyên', (t) async {
        useDevice(t, d, textScale: scale);
        final team = await FakeTeam.create(t);
        final repo = _HeldRepo(team.db);
        final store = await _storeFor(t, team, repo);
        await t.pumpWidget(
            TeamScope(store: store, child: (team.app(const QrScreen()) as TeamScope).child));
        await team.settle(t);
        await _tapAndSettle(t, find.text('Sửa'));
        final dialog = find.byType(AlertDialog);
        final field = find.descendant(of: dialog, matching: find.byType(TextField));
        await t.tap(field);
        await _slide(t, d, 0, d.keyboard, (_) {});
        await t.pumpAndSettle();
        const pasted = 'Vietcombank\n0123456789\nNGUYEN VAN B\nChi nhánh Hà Nội\n'
            'Nội dung: Tên + Quỹ PB\nCảm ơn';
        await t.enterText(field, pasted);
        repo.hold = Completer<void>();
        await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
        await t.pump();
        _keyboardAt(t, d, 0);
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));
        repo.hold!.completeError(
            FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
        await t.pumpAndSettle();
        final line = find.descendant(of: dialog, matching: find.textContaining('Không lưu được'));
        expect(line, findsOneWidget);
        final view = t.getRect(find
            .descendant(
                of: dialog,
                matching: find.byWidgetPredicate(
                    (w) => w is Scrollable && w.axisDirection == AxisDirection.down))
            .first);
        final r = t.getRect(line);
        expect(r.top >= view.top - 0.5 && r.bottom <= view.bottom + 0.5, isTrue,
            reason: 'câu lỗi ${_r(r)} phải nằm trọn trong phần cuộn ${_r(view)} của hộp, không '
                'khuất dưới hàng nút');
        expect(t.widget<TextField>(field).controller!.text, pasted, reason: 'giữ chữ đã dán');
        expect(t.takeException(), isNull);
      }, variant: ios);
    }
  });
}
