import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../services/image_util.dart';
import '../../services/share_service.dart';
import '../../services/team_store.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';

/// Màn hình QR chuyển khoản: xem, đổi ảnh QR, sửa thông tin tài khoản, chia sẻ.
class QrScreen extends StatefulWidget {
  const QrScreen({super.key});

  @override
  State<QrScreen> createState() => _QrScreenState();
}

class _QrScreenState extends State<QrScreen> {
  /// Đang lấy ảnh từ nguồn nào (chọn / chụp → nén → lưu); null = rảnh. Trong
  /// lúc đó các nút ảnh mờ đi, không mở trình chọn ảnh lần nữa.
  ImageSource? _picking;

  Future<void> _pick(ImageSource source) async {
    if (_picking != null) return;
    if (!await requireAdmin(context) || !mounted) return;
    setState(() => _picking = source);
    final repo = TeamScope.of(context).repo;
    try {
      final b64 = await ImageUtil.pickAsBase64(
        source: source,
        maxWidth: 800,
        quality: 80,
        // Ảnh quá lớn: hỏi trước rồi mới mở lại trình chọn ảnh với khổ nhỏ
        // hơn, không lẳng lặng mở lại khiến người dùng không hiểu vì sao.
        onTooLarge: () async =>
            mounted &&
            await confirm(context, 'Ảnh lớn quá',
                message: 'Ảnh vượt 700KB nên không lưu được. Chọn / chụp lại để app thu nhỏ?',
                okLabel: 'Chọn lại',
                danger: false),
      );
      if (b64 == null) return;
      final sent = await waitForWrite(repo.updateSettings({'qrImage': b64}));
      if (mounted) {
        showSnack(context, sent ? 'Đã cập nhật ảnh QR' : 'Đã lưu trên máy, sẽ gửi lên khi có mạng');
      }
    } on ImagePickFailure catch (e) {
      // Chưa cho phép Camera / Ảnh, ảnh vẫn quá lớn...: câu đã có hướng dẫn.
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _picking = null);
    }
  }

  Future<void> _deleteQr() async {
    // Hỏi mã trước hộp xác nhận: người thường không thấy ảnh biến mất rồi
    // hiện lại kèm lời báo chung chung.
    if (!await requireAdmin(context) || !mounted) return;
    if (!await confirm(context, 'Xoá ảnh QR?') || !mounted) return;
    final repo = TeamScope.of(context).repo;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await repo.updateSettings({'qrImage': null});
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  Future<void> _editBankInfo() async {
    if (!await requireAdmin(context) || !mounted) return;
    final initial = TeamScope.of(context).settings.bankInfo;
    final sent = await showDialog<bool>(
      context: context,
      // Ô nhiều dòng: phím Return là xuống dòng, muốn cất bàn phím thì chạm ra
      // ngoài. Chạm vùng tối vì thế chỉ cất bàn phím, không đóng hộp làm mất
      // chữ đã gõ; muốn bỏ thì bấm Huỷ.
      barrierDismissible: false,
      // Hộp đi theo bàn phím ngay trong từng khung hình (xem [FollowKeyboard]):
      // đang gõ mà dải "Đừng tắt app" hiện / mất (một lần lưu khác chậm rồi vào
      // máy) thì hộp không nhảy dưới ngón tay; bàn phím bật lên không che nút Lưu.
      builder: (_) => FollowKeyboard(child: _BankInfoDialog(initial: initial)),
    );
    if (sent == false && mounted) showSnack(context, 'Đã lưu trên máy, sẽ gửi lên khi có mạng');
  }

  Future<void> _copyBank(String bank) async {
    await Clipboard.setData(ClipboardData(text: bank));
    if (mounted) showSnack(context, 'Đã sao chép thông tin tài khoản');
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final qr = store.settings.qrImageBase64;
    final bank = store.settings.bankInfo;
    final busy = _picking != null;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('QR chuyển khoản'),
        actions: [
          if (qr != null)
            IconButton(
              tooltip: 'Gửi QR lên Zalo',
              icon: const Icon(Icons.share),
              onPressed: () => ShareService.shareImageBase64(
                context,
                qr,
                fileName: 'qr-quy-pickleball.jpg',
                text: bank.isEmpty ? 'QR nộp quỹ pickleball' : '🏦 $bank',
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (qr == null)
            Container(
              // Cao tối thiểu chứ không cố định: chữ cỡ lớn thì khung cao thêm
              // thay vì tràn; chữ cách viền, căn giữa dưới biểu tượng.
              constraints: const BoxConstraints(minHeight: 260),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.qr_code_2, size: 72),
                    SizedBox(height: 8),
                    Text(
                      'Chưa có ảnh QR. Thêm ảnh QR ngân hàng để mọi người quét chuyển khoản.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          else
            Base64Image(qr, height: 360, fit: BoxFit.contain),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: busy ? null : () => _pick(ImageSource.gallery),
                icon: _picking == ImageSource.gallery
                    ? const ButtonSpinner()
                    : const Icon(Icons.photo_library),
                label: Text(qr == null ? 'Chọn ảnh QR' : 'Đổi ảnh QR'),
              ),
              OutlinedButton.icon(
                onPressed: busy ? null : () => _pick(ImageSource.camera),
                icon: _picking == ImageSource.camera
                    ? const ButtonSpinner()
                    : const Icon(Icons.photo_camera),
                label: const Text('Chụp ảnh'),
              ),
              if (qr != null)
                TextButton.icon(
                  onPressed: busy ? null : _deleteQr,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Xoá'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              // Bấm vào thẻ là chép cả thông tin; giữ lâu trên chữ để chọn một
              // phần (vd. chỉ số tài khoản). Sửa có nút riêng (cần mã quản
              // trị), nên người thường bấm đọc / chép không bị hỏi mã.
              onTap: bank.isEmpty ? null : () => _copyBank(bank),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.account_balance),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text('Thông tin tài khoản', style: theme.textTheme.titleMedium),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // Chữ chiếm hết bề ngang thẻ (trước đây bị các nút bên
                    // phải chiếm chỗ, 2 dòng thành 4).
                    if (bank.isEmpty)
                      Text('Chưa có thông tin chuyển khoản.',
                          style: TextStyle(color: theme.hintColor))
                    else
                      SelectableText(
                        bank,
                        style: theme.textTheme.bodyLarge,
                        onTap: () => _copyBank(bank),
                      ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        spacing: 4,
                        alignment: WrapAlignment.end,
                        children: [
                          if (bank.isNotEmpty)
                            TextButton.icon(
                              onPressed: () => _copyBank(bank),
                              icon: const Icon(Icons.copy),
                              label: const Text('Sao chép'),
                            ),
                          TextButton.icon(
                            onPressed: _editBankInfo,
                            icon: const Icon(Icons.edit),
                            label: Text(bank.isEmpty ? 'Nhập thông tin' : 'Sửa'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Hộp sửa thông tin chuyển khoản: lưu xong mới đóng, trả về true (hoặc false
/// khi mất mạng: đã lưu trên máy); lỗi thì báo ngay trong hộp và giữ nguyên
/// chữ đã gõ.
class _BankInfoDialog extends StatefulWidget {
  const _BankInfoDialog({required this.initial});
  final String initial;

  @override
  State<_BankInfoDialog> createState() => _BankInfoDialogState();
}

class _BankInfoDialogState extends State<_BankInfoDialog> {
  late final _ctrl = TextEditingController(text: widget.initial);
  var _busy = false;

  /// Câu báo lỗi của lần lưu vừa rồi, giữ tới lần bấm Lưu sau. Báo trong hộp
  /// chứ không bằng SnackBar: SnackBar nằm dưới lớp tối của hộp, chữ lớn thì
  /// bị chính hộp che mất nửa câu.
  String? _error;
  final _errorKey = GlobalKey();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = TeamScope.of(context).repo;
    try {
      final sent = await waitForWrite(repo.updateSettings({'bankInfo': _ctrl.text.trim()}));
      if (mounted) Navigator.pop(context, sent);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Không lưu được: ${friendlyError(e)}';
      });
      // Ô nhiều dòng + chữ lớn: dòng lỗi cuối nội dung có thể nằm khuất sau
      // hàng nút, cuộn cho thấy.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final line = _errorKey.currentContext;
        if (line == null || !line.mounted) return;
        // Dán / gõ nhiều dòng rồi bấm Lưu ngay: lần cuộn tới con trỏ (tính lúc
        // bàn phím còn mở) chạy nốt khi hộp đã cao lên theo bàn phím vừa cất,
        // vượt quá cuối rồi bật ngược lại theo đà. Dừng đà đó trước, không thì
        // câu lỗi đang thấy (không cần cuộn) bị đà kéo khuất dưới hàng nút.
        final scroll = Scrollable.of(line).position;
        scroll.jumpTo(scroll.pixels);
        Scrollable.ensureVisible(line,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Đang lưu thì nút Back (Android) / Esc không đóng được hộp.
      canPop: !_busy,
      child: AlertDialog(
        // Chữ cỡ lớn + bàn phím: nội dung cuộn được, nút Lưu luôn thấy.
        scrollable: true,
        title: const Text('Thông tin chuyển khoản'),
        // Hàng nút đứng sau ô nhập khi đi bằng bàn phím, không theo toạ độ.
        content: FocusTraversalGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _ctrl,
                autofocus: true,
                // Đang lưu (mạng yếu là tới 8 giây) thì khoá ô, cất bàn phím: lần
                // lưu đã lấy chữ lúc bấm Lưu, số tài khoản sửa thêm lúc này sẽ
                // bị bỏ mà hộp vẫn báo đã lưu.
                enabled: !_busy,
                minLines: 3,
                maxLines: 6,
                keyboardType: TextInputType.multiline,
                textCapitalization: TextCapitalization.sentences,
                // Số tài khoản, tên viết hoa không dấu: tự sửa chính tả dễ làm sai.
                autocorrect: false,
                decoration: const InputDecoration(
                  hintText: 'VD: Vietcombank 0123456789 – NGUYEN VAN A\nNội dung: Tên + Quỹ PB',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  key: _errorKey,
                  // VoiceOver đọc ngay khi câu lỗi hiện ra.
                  liveRegion: true,
                  child: Text(_error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy ? const ButtonSpinner() : const Text('Lưu'),
          ),
        ],
      ),
    );
  }
}
