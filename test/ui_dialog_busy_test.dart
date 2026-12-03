// Hộp "Nộp vào quỹ chung" trên iPhone lúc mạng yếu ở sân: hộp lưu ngay trong
// hộp (nút quay, chờ máy chủ tối đa 8 giây), nên trong lúc lưu các ô phải khoá.
// Chạm lại ô không mở bàn phím, không sửa được số (lần lưu đã lấy số lúc bấm
// Nộp); hộp đóng thì số đã ghi vào sổ đúng là số đang hiện trong ô.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/screens/fund/common_fund_screen.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/widgets/common.dart';

import 'support/harness.dart';

/// Như Firestore thật lúc mạng yếu: lệnh nộp quỹ chung vào bộ nhớ máy ngay
/// (danh sách thấy liền), máy chủ chưa nhận tới khi [ack] xong.
class _SlowAckRepo extends TeamRepository {
  _SlowAckRepo(FakeFirebaseFirestore db) : super(FakeTeam.teamId, firestore: db) {
    sendBatch = FakeTeam.fakeSend;
  }

  Completer<void>? ack;

  @override
  Future<void> addCommonFund({required int amount, String note = '', DateTime? date}) async {
    await super.addCommonFund(amount: amount, note: note, date: date);
    final a = ack;
    if (a != null) await a.future;
  }
}

/// TeamStore thứ hai trên cùng Firestore giả, ghi qua [_SlowAckRepo].
Future<(TeamStore, _SlowAckRepo)> _slowStore(WidgetTester t, FakeTeam team) async {
  final repo = _SlowAckRepo(team.db);
  late TeamStore store;
  await t.runAsync(() async {
    store = TeamStore(repo, auth: team.auth);
    for (var i = 0; i < 100 && !store.isReady; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  addTearDown(store.dispose);
  return (store, repo);
}

/// Như FakeTeam.app (giống lib/main.dart) nhưng màn hình đọc / ghi qua [store].
Widget _app(FakeTeam team, TeamStore store, Widget home) =>
    TeamScope(store: store, child: (team.app(home) as TeamScope).child);

const _amount = 'Số tiền';
const _note = 'Ghi chú (nguồn tiền...)';

Finder _field(String label) => find.widgetWithText(TextField, label);

EditableText _editable(WidgetTester t, String label) =>
    t.widget<EditableText>(find.descendant(of: _field(label), matching: find.byType(EditableText)));

bool _focused(WidgetTester t, String label) => _editable(t, label).focusNode.hasFocus;

/// Các khoản nộp vào quỹ chung đang có trong Firestore giả (bộ nhớ máy).
Future<List<int>> _commonIn(WidgetTester t, FakeTeam team) async {
  late List<int> out;
  await t.runAsync(() async {
    final snap =
        await team.teamDoc.collection('ledger').where('type', isEqualTo: 'commonIn').get();
    out = [for (final d in snap.docs) (d.data()['amount'] as num).toInt()]..sort();
  });
  return out;
}

Future<void> _openDialog(WidgetTester t) async {
  // Dòng lịch sử cũng có chữ "Nộp quỹ chung": bấm đúng nút nổi.
  await t.tap(find.byType(FloatingActionButton));
  await t.pumpAndSettle();
  expect(find.text('Nộp vào quỹ chung'), findsOneWidget);
}

void main() {
  setUpAll(loadAppFonts);

  group('Quỹ chung: hộp "Nộp vào quỹ chung" đang lưu', () {
    for (final (device, scale) in [(Device.se, 1.0), (Device.iphone15, 1.35)]) {
      testWidgets(
          '${device.name} chữ x$scale, mạng yếu: đang lưu (nút quay) thì chạm lại ô Số tiền / '
          'Ghi chú không mở bàn phím, không sửa được; hộp đóng với đúng số đã ghi vào sổ',
          (t) async {
        useDevice(t, device, textScale: scale);
        final team = await FakeTeam.create(t);
        final (store, repo) = await _slowStore(t, team);
        await t.pumpWidget(_app(team, store, const CommonFundScreen()));
        await team.settle(t);
        await _openDialog(t);
        await setKeyboard(t, device.keyboard);
        await t.pumpAndSettle();
        await t.enterText(_field(_amount), '50k');
        await t.pump();
        await t.enterText(_field(_note), 'Tài trợ giải');
        await t.pump();
        final sizes = [t.getSize(_field(_amount)), t.getSize(_field(_note))];

        repo.ack = Completer<void>();
        // Chạm Nộp là chạm ra ngoài ô: bàn phím cụp.
        await t.tap(find.widgetWithText(FilledButton, 'Nộp'));
        await t.pump();
        await setKeyboard(t, 0);
        await t.pump(const Duration(milliseconds: 300));
        expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'tiền đề: đang lưu');
        expect(t.testTextInput.isVisible, isFalse, reason: 'tiền đề: bàn phím đã cất');

        // Thấy gõ nhầm, chạm lại từng ô để sửa trong lúc vòng quay còn chạy.
        for (final label in [_amount, _note]) {
          await t.tap(_field(label), warnIfMissed: false);
          await t.pump();
          expect(_focused(t, label), isFalse,
              reason: '"$label" nhận con trỏ trong lúc lưu: sửa xong hộp vẫn báo đã nộp số cũ');
          expect(t.testTextInput.isVisible, isFalse, reason: '"$label": bàn phím bật lại');
          expect(t.widget<TextField>(_field(label)).enabled, isFalse,
              reason: '"$label" mờ đi như ô của các hộp người chơi khi đang lưu');
        }
        expect([t.getSize(_field(_amount)), t.getSize(_field(_note))], sizes,
            reason: 'khoá ô không được làm ô cao / thấp đi (hàng nút nhảy)');
        expect(_editable(t, _amount).controller.text, '50k');

        repo.ack!.complete();
        await team.settle(t);
        await t.pumpAndSettle();
        expect(find.text('Nộp vào quỹ chung'), findsNothing);
        expect(find.text('Đã nộp quỹ chung'), findsOneWidget);
        expect(await _commonIn(t, team), [50000, 300000],
            reason: 'số trong ô lúc hộp đóng (50k) đúng là số đã nộp');
      }, variant: ios);
    }

    testWidgets(
        'VoiceOver (iPhone SE): đang gõ Ghi chú rồi bấm Nộp bằng thao tác trợ năng (không chạm '
        'màn): cất bàn phím, ô thôi nhận chữ trong lúc lưu; lưu lỗi thì mở khoá để sửa',
        (t) async {
      useDevice(t, Device.se);
      final semantics = t.ensureSemantics();
      final team = await FakeTeam.create(t);
      final (store, repo) = await _slowStore(t, team);
      await t.pumpWidget(_app(team, store, const CommonFundScreen()));
      await team.settle(t);
      await _openDialog(t);
      await t.enterText(_field(_amount), '200k');
      await t.pump();
      await t.enterText(_field(_note), 'Tài trợ');
      await t.pump();
      await setKeyboard(t, Device.se.keyboard);
      await t.pumpAndSettle();
      expect(_focused(t, _note), isTrue, reason: 'tiền đề: đang gõ Ghi chú');

      repo.ack = Completer<void>();
      // Nhấn đúp khi VoiceOver đang chọn nút: không có lần chạm nào ra ngoài ô.
      t.semantics.tap(find.semantics.byLabel('Nộp'));
      await t.pump();
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'tiền đề: đang lưu');
      expect(_focused(t, _note), isFalse,
          reason: 'ô vẫn nhận chữ trong lúc lưu: gõ thêm là mất mà không báo');
      expect(t.testTextInput.isVisible, isFalse, reason: 'bàn phím phải cất');

      // Máy chủ từ chối: báo trong hộp, ô mở lại, chạm vào là gõ tiếp được.
      repo.ack!.completeError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'));
      await setKeyboard(t, 0);
      await t.pumpAndSettle();
      expect(find.textContaining('Không lưu được'), findsOneWidget);
      expect(t.widget<TextField>(_field(_amount)).enabled, isTrue);
      await t.tap(_field(_amount));
      await t.pump();
      expect(_focused(t, _amount), isTrue, reason: 'lưu lỗi: sửa lại được ngay');
      expect(t.testTextInput.isVisible, isTrue);
      semantics.dispose();
    }, variant: ios);
  });
}
