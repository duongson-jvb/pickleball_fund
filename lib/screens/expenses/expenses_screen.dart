import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/share_service.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/slow_save_bar.dart';
import 'expense_form_screen.dart';

/// Chi phí khác: mua bóng, quần áo...
class ExpensesScreen extends StatelessWidget {
  const ExpensesScreen({super.key});

  /// Nút "Thêm chi phí". Ở tab của màn chính thì màn chính giữ nút (xem
  /// [HomeTab]).
  static Widget fab(BuildContext context) => FloatingActionButton.extended(
        heroTag: 'fab-expenses',
        onPressed: () async {
          if (!await requireAdmin(context) || !context.mounted) return;
          Navigator.push(
              context, MaterialPageRoute(builder: (_) => const ExpenseFormScreen()));
        },
        icon: const Icon(Icons.add),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Thêm chi phí'),
      );

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final list = store.expenses;
    // Chừa chỗ cho nút "Thêm chi phí" (cộng thanh Home nếu có) để nút không che
    // dòng cuối (cả dòng cuối câu hướng dẫn khi chưa có chi phí, chữ rất lớn).
    final bottomGap = 88 + MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(title: const Text('Chi phí khác')),
      floatingActionButton: HomeTab.contains(context) ? null : fab(context),
      body: list.isEmpty
          ? EmptyHint(
              'Chưa có chi phí.\nVD: mua bóng, in áo... Chọn "Tất cả mọi người" để chia '
              'đều, ưu tiên dùng quỹ chung.',
              icon: Icons.receipt_long_outlined,
              bottomGap: bottomGap)
          : ListView.builder(
              padding: EdgeInsets.only(bottom: bottomGap),
              itemCount: list.length,
              itemBuilder: (context, i) => _ExpenseTile(expense: list[i]),
            ),
    );
  }
}

class _ExpenseTile extends StatelessWidget {
  const _ExpenseTile({required this.expense});
  final Expense expense;

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final e = expense;
    // Quỹ chung trả hết thì không ai bị chia: "Tất cả (0 người)" đọc như
    // không ai được tính.
    final paidByFund = e.isForEveryone && e.perPlayer.isEmpty && e.commonUsed > 0;
    final who = !e.isForEveryone
        ? e.playerIds.map(store.playerName).join(', ')
        : paidByFund
            ? 'Tất cả'
            : 'Tất cả (${e.perPlayer.length} người)';
    // Chữ trợ năng rất lớn: số tiền không phóng quá cỡ, kẻo tên chi phí bị
    // ép mỗi dòng một chữ.
    final amount = ListTrailing(
        Text(vnd(e.amount), style: const TextStyle(fontWeight: FontWeight.bold)));
    final detail = Text([
      fmtDate(e.date),
      who,
      if (paidByFund)
        'Quỹ chung trả hết'
      else if (e.commonUsed > 0)
        'Quỹ chung trả ${vnd(e.commonUsed)}',
    ].join(' · '));
    // Như Tổng quan: chữ rất lớn thì số tiền xuống dòng dưới tên. Đứng cuối
    // dòng thì ngày ở dòng phụ bị bẻ đôi ("02/12/20" / "26").
    final stacked = stackListAmount(context);
    return Card(
      child: ListTile(
        leading: const Icon(Icons.shopping_bag_outlined),
        title: Text(e.title),
        subtitle: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [AmountUnderTitle(amount), detail],
              )
            : detail,
        trailing: stacked ? null : amount,
        isThreeLine: true,
        onTap: () => showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          // Mặc định bảng chỉ cao 9/16 màn hình và không cuộn: báo cáo chia cho
          // nhiều người đẩy Sửa / Chia sẻ / Xoá ra ngoài mép, không bấm được.
          isScrollControlled: true,
          useSafeArea: true,
          builder: (_) => _ExpenseSheet(expense: e, store: store, host: context),
        ),
      ),
    );
  }
}

/// Bảng thao tác của một chi phí: báo cáo chia tiền (cuộn được) ở trên, ba
/// thao tác luôn nằm dưới cùng.
class _ExpenseSheet extends StatefulWidget {
  const _ExpenseSheet({required this.expense, required this.store, required this.host});
  final Expense expense;
  final TeamStore store;

  /// Thẻ chi phí trong danh sách: chỗ bảng chia sẻ của iPad trỏ vào.
  final BuildContext host;

  @override
  State<_ExpenseSheet> createState() => _ExpenseSheetState();
}

class _ExpenseSheetState extends State<_ExpenseSheet> {
  bool _deleting = false;

  /// Quá lâu mà lệnh xoá còn chưa vào bộ nhớ máy (mạng yếu).
  bool _slow = false;

  /// Quá 8 giây mà lệnh xoá còn chưa vào máy, chưa có kết quả. Bảng còn mở
  /// thì tự dặn đừng tắt app (dòng dưới "Đang xoá…"); bảng đã đóng (kéo xuống,
  /// chạm ra ngoài) thì dặn tiếp ở dải dưới cùng màn hình ([_note], xem
  /// [SlowSaveBar]). Hiện dải lúc bảng còn mở thì bảng bị đẩy lên dưới ngón
  /// tay, lời dặn hiện hai lần.
  bool _unsaved = false;
  SlowSaves? _slowSaves;
  SlowSave? _note;

  @override
  void dispose() {
    if (_unsaved) _note ??= _slowSaves?.begin();
    super.dispose();
  }

  Future<void> _edit() async {
    // Hỏi mã TRƯỚC khi mở form: không có mã thì đừng để người ta sửa cả form
    // rồi mới bị chặn lúc lưu.
    if (!await requireAdmin(context) || !mounted) return;
    final nav = Navigator.of(context);
    nav.pop();
    nav.push(MaterialPageRoute(builder: (_) => ExpenseFormScreen(expense: widget.expense)));
  }

  void _share() {
    final text = ShareService.expenseReport(widget.store, widget.expense);
    final origin = widget.host.mounted ? widget.host : context;
    Navigator.pop(context);
    ShareService.shareText(origin, text);
  }

  Future<void> _delete() async {
    final e = widget.expense;
    if (!await requireAdmin(context) || !mounted) return;
    if (!await confirm(context, 'Xoá chi phí "${e.title}"?') || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final slowSaves = _slowSaves = SlowSaves.of(context);
    final route = ModalRoute.of(context);
    setState(() => _deleting = true);
    String message;
    try {
      // Xoá chi phí là hoàn tiền cho từng người: đọc các dòng sổ quỹ của nó rồi
      // xoá một lượt (không phải giao dịch). Mất mạng ở sân thì Firestore xoá
      // trên máy trước (dòng biến mất ngay) và tự gửi khi có mạng: chỉ chờ máy
      // chủ có hạn, không để bảng kẹt ở "Đang xoá…"; lỗi thì báo.
      //
      // Sóng yếu thì lệnh xoá còn xếp hàng / đang đọc máy chủ, quá 8 giây mà
      // chưa xoá gì trên máy: chưa được báo "đã xoá trên máy" (tắt app là mất,
      // dòng chi phí vẫn còn trong danh sách). Giữ bảng, báo mạng yếu, chờ tiếp.
      final sent = await waitForQueuedWrite(
        widget.store.repo.queueExpenseDelete(e.id),
        onSlow: () {
          _unsaved = true;
          if (mounted) {
            setState(() => _slow = true);
          } else {
            // Bảng đã đóng: dặn ở dải dưới cùng, tới khi lệnh xoá vào máy.
            _note ??= slowSaves.begin();
          }
        },
      );
      message = sent ? 'Đã xoá chi phí "${e.title}"' : deletedOnDevice;
    } catch (err) {
      message = 'Không xoá được: ${friendlyError(err)}';
    } finally {
      // Có kết quả rồi (vào máy hay hỏng): hết lời dặn, câu báo bên dưới thay.
      _unsaved = false;
      _note?.end();
    }
    // Người dùng có thể đã tự kéo bảng xuống trong lúc chờ: chỉ đóng khi bảng
    // còn ở trên cùng, không thì đóng nhầm màn bên dưới.
    if (mounted && (route?.isCurrent ?? false)) Navigator.pop(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.expense;
    final scheme = Theme.of(context).colorScheme;
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.edit),
          title: const Text('Sửa'),
          enabled: !_deleting,
          onTap: _edit,
        ),
        ListTile(
          leading: const Icon(Icons.share),
          title: const Text('Chia sẻ lên Zalo'),
          enabled: !_deleting,
          onTap: _share,
        ),
        ListTile(
          leading: _deleting ? const ButtonSpinner() : Icon(Icons.delete, color: scheme.error),
          title: Text(_deleting ? 'Đang xoá…' : 'Xoá (hoàn tiền lại cho mọi người)'),
          // Chữ thường (không mờ như dòng đang khoá) để đọc rõ; VoiceOver đọc
          // ngay khi câu này hiện ra.
          subtitle: _slow
              ? Semantics(
                  liveRegion: true,
                  child: Text(savingSlowly, style: TextStyle(color: scheme.onSurfaceVariant)),
                )
              : null,
          enabled: !_deleting,
          onTap: _delete,
        ),
      ],
    );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: LayoutBuilder(
          builder: (context, box) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: ListTile(
                    title: Text(e.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text(ShareService.expenseReport(widget.store, e).trimRight()),
                  ),
                ),
              ),
              const Divider(height: 1),
              // Chữ cực lớn trên máy nhỏ: chính ba thao tác cũng cuộn được
              // thay vì tràn khỏi bảng.
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * 0.6),
                child: SingleChildScrollView(child: actions),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
