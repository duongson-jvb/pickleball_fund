// Kiểm tra bộ dựng test màn hình (test/support/harness.dart) chạy đúng: dữ liệu
// mẫu, TeamStore, quyền quản trị giả, ghi xuống Firestore giả.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/screens/sessions/session_detail_screen.dart';
import 'package:pickleball_fund/widgets/admin_gate.dart';

import 'support/harness.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('dữ liệu mẫu đọc được, màn chi tiết buổi dựng được', (t) async {
    useDevice(t, Device.se);
    final team = await FakeTeam.create(t);
    expect(team.store.players, hasLength(kPlayerNames.length));
    expect(team.store.sessions.map((s) => s.id), containsAll(['s0', 's1', 's2']));
    await t.pumpWidget(team.app(const SessionDetailScreen(sessionId: 's1')));
    await team.settle(t);
    expect(find.textContaining('Người đi'), findsWidgets);
    await t.scrollUntilVisible(find.text('Cường'), 300, scrollable: verticalList());
    expect(find.text('Cường'), findsOneWidget);
  }, variant: ios);

  testWidgets('người thường: requireAdmin hỏi mã, mã đúng thì thành quản trị', (t) async {
    useDevice(t, Device.iphone15);
    final team = await FakeTeam.create(t, admin: false);
    expect(team.store.isAdmin, isFalse);
    bool? result;
    await t.pumpWidget(team.app(Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () async => result = await requireAdmin(context),
            child: const Text('Sửa'),
          ),
        ),
      ),
    )));
    await t.tap(find.text('Sửa'));
    await t.pumpAndSettle();
    expect(find.text('Mã bảo mật quản trị'), findsOneWidget);
    await t.enterText(find.byType(TextField), kAdminPin);
    await t.tap(find.text('Mở khoá'));
    await team.settle(t);
    await t.pumpAndSettle();
    expect(result, isTrue);
    expect(team.store.isAdmin, isTrue);
  }, variant: ios);

  testWidgets('quản trị tích một người: ghi xuống Firestore giả', (t) async {
    useDevice(t, Device.iphone15);
    final team = await FakeTeam.create(t);
    await t.pumpWidget(team.app(const SessionDetailScreen(sessionId: 's1')));
    await team.settle(t);
    await t.scrollUntilVisible(find.text('Cường'), 300, scrollable: verticalList());
    await t.tap(find.text('Cường'));
    await team.settle(t, rounds: 6);
    final s1 = await team.session(t, 's1');
    expect(s1.votes['p2'], isTrue);
  }, variant: ios);
}
