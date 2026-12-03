import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';
import '../dashboard_screen.dart';

/// Quỹ chung: nộp tiền vào quỹ chung và xem lịch sử sử dụng.
class CommonFundScreen extends StatelessWidget {
  const CommonFundScreen({super.key});

  Future<void> _addFunds(BuildContext context) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    final store = TeamScope.of(context);
    final sent = await showDialog<bool>(
      context: context,
      // Bàn phím số hay được cất bằng cách chạm ra vùng tối: chạm đó chỉ cất
      // bàn phím, không được đóng hộp làm mất số tiền vừa gõ (thoát bằng Huỷ).
      barrierDismissible: false,
      // Hộp đi theo bàn phím ngay trong từng khung hình (xem [FollowKeyboard]):
      // đang gõ mà dải "Đừng tắt app" hiện / mất (một lần lưu khác chậm rồi vào
      // máy) thì hộp không nhảy dưới ngón tay; bàn phím bật lên không che nút Nộp.
      builder: (_) => FollowKeyboard(child: _AddCommonFundDialog(store: store)),
    );
    if (sent == null || !context.mounted) return;
    showSnack(context, sent ? 'Đã nộp quỹ chung' : 'Đã lưu trên máy, sẽ gửi lên khi có mạng');
  }

  Future<void> _deleteEntry(BuildContext context, TeamStore store, LedgerEntry e) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    if (!await confirm(context, 'Xoá giao dịch này?') || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // Dòng biến mất ngay (Firestore xoá trên máy trước); chỉ chờ máy chủ có
      // hạn để còn báo khi mất mạng hay bị từ chối.
      final sent = await waitForWrite(store.repo.deleteLedgerEntry(e.id));
      _tell(messenger, sent ? 'Đã xoá giao dịch' : 'Đã xoá trên máy, sẽ gửi lên khi có mạng');
    } catch (err) {
      _tell(messenger, 'Không xoá được: ${friendlyError(err)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final entries = store.commonFundLedger;
    return Scaffold(
      appBar: AppBar(title: const Text('Quỹ chung')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addFunds(context),
        icon: const Icon(Icons.add),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Nộp quỹ chung'),
      ),
      body: ListView(
        // Chừa chỗ cho nút "Nộp quỹ chung" cộng thanh Home: cuộn hết thì nút
        // không đè lên dòng cuối (và nút xoá của dòng đó).
        padding: EdgeInsets.only(bottom: 88 + MediaQuery.paddingOf(context).bottom),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  const Text('Số dư quỹ chung'),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(vnd(store.commonFund),
                        style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Quỹ chung được ưu tiên dùng trả tiền sân và các chi phí tính cho '
                    'tất cả mọi người. Khi hết quỹ chung, phần thiếu chia đều cho người chơi.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Lịch sử', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          if (entries.isEmpty) const EmptyHint('Chưa có giao dịch quỹ chung'),
          for (final e in entries)
            LedgerTile(
              entry: e,
              showPlayer: false,
              // Chỉ cho xoá các khoản nộp thủ công; khoản chi tự động gắn với
              // buổi chơi / chi phí sẽ được tính lại khi sửa buổi đó.
              onDelete: e.refId == null ? () => _deleteEntry(context, store, e) : null,
            ),
        ],
      ),
    );
  }
}

/// Hộp "Nộp vào quỹ chung". Lưu ngay trong hộp: đang gửi thì nút quay và các
/// ô khoá, lỗi thì báo ngay trong hộp và giữ nguyên số tiền đã gõ để thử lại.
class _AddCommonFundDialog extends StatefulWidget {
  const _AddCommonFundDialog({required this.store});
  final TeamStore store;

  @override
  State<_AddCommonFundDialog> createState() => _AddCommonFundDialogState();
}

class _AddCommonFundDialogState extends State<_AddCommonFundDialog> {
  final _form = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  final _errorKey = GlobalKey();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  /// Dòng lỗi nằm dưới ô cuối: chữ rất lớn thì nó dài hơn chỗ còn lại trong
  /// hộp, phần lớn khuất dưới hàng nút. Cuộn cho thấy hết.
  void _revealError() {
    final error = _errorKey.currentContext;
    if (error == null || !error.mounted) return;
    Scrollable.ensureVisible(error,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: const Duration(milliseconds: 200));
  }

  Future<void> _submit() async {
    if (_busy || !validateAndReveal(_form)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final sent = await waitForWrite(widget.store.repo
          .addCommonFund(amount: parseAmount(_amount.text), note: _note.text.trim()));
      if (mounted) Navigator.pop(context, sent);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Không lưu được: ${friendlyError(e)}';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _revealError());
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Đang gửi thì chờ xong (tối đa vài giây) rồi mới đóng, để còn báo kết quả.
      canPop: !_busy,
      child: AlertDialog(
        // Máy nhỏ, chữ lớn, bàn phím chữ đang mở: nội dung cuộn được thay vì tràn đè nút.
        scrollable: true,
        title: const Text('Nộp vào quỹ chung'),
        // Phím Tiếp đi hết các ô rồi mới tới hàng nút. Mặc định Flutter xếp theo
        // toạ độ trên màn: chữ lớn, ô Ghi chú bị cuộn khuất dưới hàng nút thì
        // nút Huỷ được chọn trước, bàn phím cụp mà con trỏ không sang Ghi chú.
        content: FocusTraversalGroup(
          child: Form(
            key: _form,
            autovalidateMode: AutovalidateMode.onUserInteractionIfError,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Đang gửi (mạng yếu là tới 8 giây) thì khoá các ô: mờ đi, chạm
                // không mở bàn phím, ô đang gõ thì cất bàn phím. Lần nộp đã lấy
                // số lúc bấm Nộp, sửa lúc này là mất mà hộp vẫn báo đã nộp.
                AmountField(
                  controller: _amount,
                  autofocus: true,
                  enabled: !_busy,
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _note,
                  enabled: !_busy,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(labelText: 'Ghi chú (nguồn tiền...)'),
                  // Bấm Xong ở ô cuối là nộp luôn, như bấm nút Nộp.
                  onFieldSubmitted: (_) => _submit(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!,
                      key: _errorKey,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy ? const ButtonSpinner() : const Text('Nộp'),
          ),
        ],
      ),
    );
  }
}

void _tell(ScaffoldMessengerState messenger, String text) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));
