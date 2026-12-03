import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/share_service.dart';
import '../services/team_store.dart';
import '../services/zalo_actions.dart';
import '../utils/format.dart';
import '../widgets/admin_gate.dart';
import '../widgets/common.dart';
import 'fund/common_fund_screen.dart';
import 'fund/deposit_screen.dart';
import 'settings/qr_screen.dart';
import 'share/share_screen.dart';

/// Tổng quan: số dư, thao tác nhanh, cảnh báo sắp hết quỹ, giao dịch gần đây.
class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final low = store.lowBalancePlayers;
    final recent = store.ledger.take(15).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(store.settings.name),
        actions: [
          const AdminLockButton(),
          IconButton(
            tooltip: 'Chia sẻ lên Zalo',
            icon: const Icon(Icons.share),
            onPressed: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const ShareScreen())),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (!store.settings.hasAdmin)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                leading: const Icon(Icons.lock_person_outlined),
                title: const Text('Chưa đặt mã bảo mật quản trị'),
                subtitle: const Text(
                    'Hiện chưa ai sửa được dữ liệu. Đặt mã để bạn thành quản trị viên; người khác vẫn xem và vote.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setupAdminPin(context),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            // Hai thẻ cao bằng nhau: chữ lớn thì "Tổng quỹ cá nhân" xuống dòng,
            // thẻ bên cạnh không bị lơ lửng ở giữa.
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _StatCard(
                      title: 'Quỹ chung',
                      value: vnd(store.commonFund),
                      icon: Icons.account_balance,
                      color: Colors.teal,
                      onTap: () => Navigator.push(context,
                          MaterialPageRoute(builder: (_) => const CommonFundScreen())),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _StatCard(
                      title: 'Tổng quỹ cá nhân',
                      value: vnd(store.totalPlayerBalance),
                      icon: Icons.savings,
                      color: Colors.indigo,
                      subtitle: '${store.activePlayers.length} người',
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Thao tác nhanh nằm NGAY dưới hai thẻ số tiền (chiều cao cố định), trên
          // thẻ "Sắp hết quỹ": thu quỹ ở sân là nộp lần lượt từng người, nộp xong
          // một người sắp hết quỹ thì thẻ đó ngắn đi (hay mất hẳn). Nằm dưới thẻ
          // thì "Nộp quỹ" tụt lên, lần bấm kế tiếp ở chỗ cũ trúng nút khác.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () async {
                    // Hỏi mã TRƯỚC khi mở form: không bắt người thường nhập
                    // xong số tiền, người nộp rồi mới báo không có quyền.
                    if (!await requireAdmin(context) || !context.mounted) return;
                    await Navigator.push(context,
                        MaterialPageRoute(builder: (_) => const DepositScreen()));
                  },
                  icon: const Icon(Icons.add_card),
                  label: const Text('Nộp quỹ'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const CommonFundScreen())),
                  icon: const Icon(Icons.account_balance),
                  label: const Text('Quỹ chung'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const QrScreen())),
                  icon: const Icon(Icons.qr_code),
                  label: const Text('QR chuyển khoản'),
                ),
              ],
            ),
          ),
          if (low.isNotEmpty)
            Card(
              color: Colors.orange.shade50,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.warning_amber, color: Colors.orange.shade800),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Sắp hết quỹ (dưới ${vnd(store.settings.lowBalanceThreshold)})',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Chia sẻ danh sách',
                          icon: const Icon(Icons.share),
                          onPressed: () => ShareService.shareText(
                              context, ShareService.lowBalanceReport(store)),
                        ),
                      ],
                    ),
                    if (store.settings.hasZaloBot)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: _RemindButton(store: store),
                      ),
                    // Chữ trợ năng rất lớn trên màn hẹp (vd. bật Phóng to màn
                    // hình): riêng số dư đã dài hơn cả chip, bị cắt mất chữ số.
                    // Nên chữ trong chip không phóng quá cỡ số tiền cuối dòng
                    // danh sách.
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: ListTrailing.maxScale,
                      child: Wrap(
                        spacing: 8,
                        children: [
                          for (final p in low)
                            Chip(
                              avatar: const Icon(Icons.person, size: 16),
                              // Chip chỉ có một dòng: thiếu chỗ thì rút gọn TÊN
                              // ("…"), số dư (điều cần xem nhất) luôn hiện đủ.
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(p.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        // Ô chữ ôm sát phần còn hiện, không hở
                                        // khoảng trước dấu ":".
                                        textWidthBasis: TextWidthBasis.longestLine),
                                  ),
                                  Text(': ${vnd(store.balanceOf(p.id))}'),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Số dư từng người',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ),
          Card(
            child: Column(
              children: [
                for (final p in (store.activePlayers.toList()
                  ..sort((a, b) =>
                      store.balanceOf(a.id).compareTo(store.balanceOf(b.id)))))
                  _BalanceTile(store: store, player: p),
                if (store.activePlayers.isEmpty)
                  const ListTile(title: Text('Chưa có người chơi. Thêm ở tab Người chơi.')),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('Giao dịch gần đây',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ),
          Card(
            child: Column(
              children: [
                if (recent.isEmpty)
                  const ListTile(title: Text('Chưa có giao dịch')),
                for (final e in recent) LedgerTile(entry: e),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
    this.subtitle,
    this.onTap,
  });
  final String title;
  final String value;
  final IconData icon;
  final Color color;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(icon, color: color, size: 20),
                const SizedBox(width: 6),
                Expanded(child: Text(title, style: const TextStyle(fontSize: 12))),
              ]),
              const SizedBox(height: 6),
              // Số tiền luôn nằm trên một dòng, thiếu chỗ thì thu nhỏ: chữ lớn
              // mà xuống dòng giữa số ("15.250.0" / "00đ") là dễ đọc nhầm.
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(value,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                        fontSize: 18, fontWeight: FontWeight.bold, color: color)),
              ),
              if (subtitle != null)
                Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

/// Một dòng sổ quỹ.
class LedgerTile extends StatelessWidget {
  const LedgerTile({super.key, required this.entry, this.showPlayer = true, this.onDelete});
  final LedgerEntry entry;
  final bool showPlayer;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final who = entry.isCommonFund ? 'Quỹ chung' : store.playerName(entry.playerId!);
    final icon = switch (entry.type) {
      LedgerType.deposit || LedgerType.commonIn => Icons.arrow_downward,
      LedgerType.court => Icons.sports_tennis,
      LedgerType.drink => Icons.local_drink,
      LedgerType.expense || LedgerType.commonOut => Icons.shopping_bag,
      LedgerType.adjust => Icons.tune,
    };
    final amount = ListTrailing(MoneyText(entry.amount, signed: true));
    final detail = Text(
      [fmtDate(entry.date), if (entry.note.isNotEmpty) entry.note].join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final delete = onDelete == null
        ? null
        : IconButton(
            // Nhãn cho VoiceOver: không có thì chỉ đọc "nút", không biết nút gì.
            tooltip: 'Xoá giao dịch',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: onDelete,
          );
    final stacked = stackListAmount(context);
    return ListTile(
      dense: true,
      leading: Icon(icon, size: 20),
      title: Text(showPlayer ? '$who · ${entry.type.label}' : entry.type.label),
      subtitle: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [AmountUnderTitle(amount), detail],
            )
          : detail,
      trailing: stacked
          ? delete
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [amount, ?delete],
            ),
    );
  }
}

/// Một dòng "Số dư từng người".
class _BalanceTile extends StatelessWidget {
  const _BalanceTile({required this.store, required this.player});
  final TeamStore store;
  final Player player;

  @override
  Widget build(BuildContext context) {
    final balance = ListTrailing(MoneyText(store.balanceOf(player.id),
        warnBelow: store.settings.lowBalanceThreshold));
    final stacked = stackListAmount(context);
    return ListTile(
      dense: true,
      leading: CircleAvatar(radius: 16, child: Text(initialOf(player.name))),
      title: Text(player.name),
      subtitle: stacked ? AmountUnderTitle(balance) : null,
      trailing: stacked ? null : balance,
    );
  }
}


/// Nút "Giục nạp quỹ": bot gửi danh sách người sắp hết quỹ + ảnh QR lên nhóm Zalo.
class _RemindButton extends StatefulWidget {
  const _RemindButton({required this.store});
  final TeamStore store;

  @override
  State<_RemindButton> createState() => _RemindButtonState();
}

class _RemindButtonState extends State<_RemindButton> {
  bool _busy = false;

  Future<void> _send() async {
    if (!await requireAdmin(context) || !mounted) return;
    setState(() => _busy = true);
    try {
      final msg = await ZaloActions.remindLowBalance(widget.store);
      if (mounted) showSnack(context, msg);
    } catch (e) {
      if (mounted) showSnack(context, 'Không gửi được: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: _busy ? null : _send,
      icon: _busy ? const ButtonSpinner() : const Icon(Icons.notifications_active_outlined),
      label: const Text('Giục nạp quỹ qua Zalo (kèm QR)'),
    );
  }
}
