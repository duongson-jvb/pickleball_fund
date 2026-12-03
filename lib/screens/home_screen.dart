import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/team_store.dart';
import '../widgets/common.dart';
import 'dashboard_screen.dart';
import 'expenses/expenses_screen.dart';
import 'players/players_screen.dart';
import 'sessions/sessions_screen.dart';
import 'settings/settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.teamId, required this.onLeaveTeam});
  final String teamId;
  final Future<void> Function() onLeaveTeam;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    if (store.error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off, size: 48),
                const SizedBox(height: 12),
                Text('Lỗi kết nối Firebase:\n${store.error}',
                    textAlign: TextAlign.center),
                const SizedBox(height: 12),
                OutlinedButton(
                    onPressed: widget.onLeaveTeam,
                    child: const Text('Đổi mã nhóm')),
              ],
            ),
          ),
        ),
      );
    }
    if (!store.isReady) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final pages = [
      const DashboardScreen(),
      const SessionsScreen(),
      const PlayersScreen(),
      const ExpensesScreen(),
      SettingsScreen(teamId: widget.teamId, onLeaveTeam: widget.onLeaveTeam),
    ];
    final lowCount = store.lowBalancePlayers.length;
    final destinations = [
      NavigationDestination(
        icon: Badge(
          isLabelVisible: lowCount > 0,
          label: Text('$lowCount'),
          child: const Icon(Icons.dashboard_outlined),
        ),
        selectedIcon: const Icon(Icons.dashboard),
        label: 'Tổng quan',
      ),
      const NavigationDestination(
        icon: Icon(Icons.sports_tennis_outlined),
        selectedIcon: Icon(Icons.sports_tennis),
        label: 'Buổi chơi',
      ),
      const NavigationDestination(
        icon: Icon(Icons.people_outline),
        selectedIcon: Icon(Icons.people),
        label: 'Người chơi',
      ),
      const NavigationDestination(
        icon: Icon(Icons.receipt_long_outlined),
        selectedIcon: Icon(Icons.receipt_long),
        label: 'Chi phí',
      ),
      const NavigationDestination(
        icon: Icon(Icons.settings_outlined),
        selectedIcon: Icon(Icons.settings),
        label: 'Cài đặt',
      ),
    ];

    return Scaffold(
      body: HomeTab(child: IndexedStack(index: _index, children: pages)),
      // Nút nổi của tab đang mở nằm ở Scaffold này (xem [HomeTab]): có thanh
      // báo thì nút được đẩy lên trên thanh báo, bấm được ngay.
      //
      // Luôn đưa Scaffold một nút (cùng khoá; tab không có nút thì là ô rỗng),
      // không bao giờ null: đổi từ có nút sang null thì Scaffold giữ nút cũ mờ
      // dần 0,2 giây mà nút vẫn nhận chạm. Vừa sang Tổng quan / Cài đặt mà chạm
      // (hay vuốt) ở góc dưới là mở nhầm form tạo buổi / thêm chi phí (hay hộp
      // nhập mã) thay cho dòng nằm dưới, vuốt cũng không cuộn được trang.
      floatingActionButton: KeyedSubtree(
        key: const ValueKey('home-tab-fab'),
        child: switch (_index) {
          1 => SessionsScreen.fab(context),
          2 => PlayersScreen.fab(context),
          3 => ExpensesScreen.fab(context),
          _ => const SizedBox.shrink(),
        },
      ),
      bottomNavigationBar: MediaQuery.withClampedTextScaling(
        maxScaleFactor: _tabLabelMaxScale(context, [for (final d in destinations) d.label]),
        child: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: (i) => setState(() => _index = i),
          destinations: destinations,
        ),
      ),
    );
  }
}

/// Cỡ chữ lớn nhất cho nhãn tab mà nhãn dài nhất vẫn nằm trên một dòng.
///
/// Mỗi tab chỉ rộng 1/5 màn hình: chữ phóng to thì "Tổng quan", "Người chơi"
/// xuống 2 dòng và đẩy lệch hàng biểu tượng. Nên nhãn tab chỉ to thêm tối đa
/// 1.1 lần (thanh tab của iOS cũng không phóng to nhãn), và nhỏ hơn nữa khi
/// màn hẹp (iPhone bật Phóng to màn hình chỉ rộng 320pt).
double _tabLabelMaxScale(BuildContext context, List<String> labels) {
  const cap = 1.1;
  final style = Theme.of(context).textTheme.labelMedium;
  // Máy bật Chữ đậm thì nhãn vẽ đậm, rộng hơn.
  final measured = MediaQuery.boldTextOf(context)
      ? style?.merge(const TextStyle(fontWeight: FontWeight.bold))
      : style;
  final padding = MediaQuery.paddingOf(context);
  final tabWidth =
      (MediaQuery.sizeOf(context).width - padding.left - padding.right) / labels.length;
  var widest = 0.0;
  for (final label in labels) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: measured),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    widest = math.max(widest, painter.width);
    painter.dispose();
  }
  // Chừa 2pt cho sai số làm tròn khi vẽ thật. Kết quả < 1 (màn quá hẹp) thì
  // nhãn nhỏ hơn cỡ mặc định một chút, vẫn hơn là xuống 2 dòng; nhưng không
  // nhỏ quá 0.85 lần (cửa sổ web quá hẹp) kẻo không đọc được.
  return widest <= 0 ? cap : ((tabWidth - 2) / widest).clamp(0.85, cap);
}
