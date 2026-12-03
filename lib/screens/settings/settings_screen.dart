import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';
import 'drink_types_screen.dart';
import 'qr_screen.dart';
import 'zalo_bot_screen.dart';

/// Câu báo khi lệnh ghi chưa tới máy chủ (mất mạng): đã lưu trên máy.
const _savedOffline = 'Đã lưu trên máy, sẽ gửi lên khi có mạng';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.teamId, required this.onLeaveTeam});
  final String teamId;
  final Future<void> Function() onLeaveTeam;

  Future<void> _editName(BuildContext context) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    final store = TeamScope.of(context);
    final acked = await showDialog<bool>(
      context: context,
      // Chạm vùng tối chỉ cất bàn phím, không đóng hộp; Huỷ mới là đóng.
      barrierDismissible: false,
      builder: (_) => OneFieldDialog(
        title: 'Tên nhóm',
        initial: store.settings.name,
        field: (ctrl, focus, submit) => TextFormField(
          controller: ctrl,
          focusNode: focus,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          // Trước đây để trống rồi Lưu thì hộp đóng mà tên cũ vẫn giữ, không báo gì.
          validator: (v) => (v ?? '').trim().isEmpty ? 'Nhập tên nhóm' : null,
          onFieldSubmitted: (_) => submit(),
        ),
        save: (text) => store.repo.updateSettings({'name': text.trim()}),
      ),
    );
    if (acked == false && context.mounted) showSnack(context, _savedOffline);
  }

  Future<void> _editThreshold(BuildContext context) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    final store = TeamScope.of(context);
    final acked = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => OneFieldDialog(
        title: 'Ngưỡng cảnh báo hết quỹ',
        initial: store.settings.lowBalanceThreshold.toString(),
        field: (ctrl, focus, submit) => AmountField(
          controller: ctrl,
          focusNode: focus,
          label: 'Báo khi số dư dưới',
          autofocus: true,
          onFieldSubmitted: (_) => submit(),
        ),
        save: (text) => store.repo.updateSettings({'lowBalanceThreshold': parseAmount(text)}),
      ),
    );
    if (acked == false && context.mounted) showSnack(context, _savedOffline);
  }

  Future<void> _lock(BuildContext context, TeamStore store) async {
    try {
      await store.auth.lock();
    } catch (e) {
      if (context.mounted) showSnack(context, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Cài đặt')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.group),
            title: const Text('Tên nhóm'),
            subtitle: Text(store.settings.name),
            trailing: const Icon(Icons.edit),
            onTap: () => _editName(context),
          ),
          ListTile(
            leading: const Icon(Icons.key),
            title: const Text('Mã nhóm'),
            subtitle: Text('$teamId  ·  gửi mã này cho thành viên để cùng dùng app'),
            trailing: const Icon(Icons.copy),
            onTap: () {
              Clipboard.setData(ClipboardData(text: teamId));
              showSnack(context, 'Đã sao chép mã nhóm');
            },
          ),
          const Divider(),
          ListTile(
            leading: Icon(store.isAdmin ? Icons.lock_open : Icons.lock_outline,
                color: store.isAdmin ? Colors.green.shade700 : null),
            title: const Text('Mã bảo mật quản trị'),
            subtitle: Text(!store.settings.hasAdmin
                ? 'Chưa đặt. Hiện chưa ai sửa được dữ liệu.'
                : store.isAdmin
                    ? 'Đang mở khoá trên máy này. Ai có mã nhóm vẫn xem và vote được.'
                    : 'Đang khoá. Nhập mã để sửa quỹ, buổi chơi, chi phí, cài đặt.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              if (!store.settings.hasAdmin) {
                await setupAdminPin(context);
              } else if (store.isAdmin) {
                await showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  builder: (ctx) => SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          leading: const Icon(Icons.password),
                          title: const Text('Đổi mã bảo mật'),
                          onTap: () {
                            Navigator.pop(ctx);
                            changeAdminPin(context);
                          },
                        ),
                        ListTile(
                          leading: const Icon(Icons.lock),
                          title: const Text('Khoá chế độ quản trị trên máy này'),
                          onTap: () async {
                            Navigator.pop(ctx);
                            await _lock(context, store);
                          },
                        ),
                      ],
                    ),
                  ),
                );
              } else {
                await unlockAdmin(context);
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.warning_amber),
            title: const Text('Ngưỡng cảnh báo hết quỹ'),
            subtitle: Text('Báo khi số dư dưới ${vnd(store.settings.lowBalanceThreshold)}'),
            trailing: const Icon(Icons.edit),
            onTap: () => _editThreshold(context),
          ),
          ListTile(
            leading: const Icon(Icons.local_drink),
            title: const Text('Loại nước & giá'),
            subtitle: Text('${store.drinkTypes.where((d) => d.active).length} loại'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => const DrinkTypesScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.qr_code),
            title: const Text('QR & thông tin chuyển khoản'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                Navigator.push(context, MaterialPageRoute(builder: (_) => const QrScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('Zalo Bot (vote tự động)'),
            subtitle: Text(store.settings.hasZaloBot
                ? 'Đã kết nối: ${store.settings.zaloBotName}'
                    '${store.settings.zaloGroupId.isEmpty ? ' · chưa chọn nhóm' : ''}'
                : 'Chưa kết nối'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => const ZaloBotScreen())),
          ),
          const Divider(),
          ListTile(
            leading: Icon(Icons.logout, color: Theme.of(context).colorScheme.error),
            title: const Text('Đổi nhóm / thoát'),
            subtitle: const Text('Dữ liệu vẫn còn trên Firebase, vào lại bằng mã nhóm'),
            onTap: () async {
              if (await confirm(context, 'Thoát nhóm hiện tại?', okLabel: 'Thoát')) {
                await onLeaveTeam();
              }
            },
          ),
          const SizedBox(height: 24),
          Center(
            child: Text('Quỹ Pickleball · Firebase project pickleball-fund-phm',
                style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

/// Hộp sửa một giá trị cài đặt (tên nhóm, ngưỡng cảnh báo, chat_id Zalo).
///
/// Phím Xong của bàn phím làm giống nút Lưu: kiểm tra, lưu, đóng hộp. Đang
/// lưu thì nút quay và khoá (không lưu hai lần); lưu lỗi thì giữ hộp và báo
/// lỗi ngay trong hộp chứ không im lặng. Trả về true khi máy chủ đã nhận,
/// false khi mất mạng (đã lưu trên máy, Firestore tự gửi sau), null khi Huỷ.
class OneFieldDialog extends StatefulWidget {
  const OneFieldDialog({
    super.key,
    required this.title,
    required this.initial,
    required this.field,
    required this.save,
  });

  final String title;
  final String initial;

  /// Dựng ô nhập; gắn `focusNode` vào ô và `submit` vào phím Xong (onFieldSubmitted).
  final Widget Function(TextEditingController controller, FocusNode focusNode, VoidCallback submit)
      field;

  /// Lệnh ghi thẳng (set / update) với chữ đã nhập.
  final Future<void> Function(String text) save;

  @override
  State<OneFieldDialog> createState() => _OneFieldDialogState();
}

class _OneFieldDialogState extends State<OneFieldDialog> {
  // Controller thuộc hộp thoại: huỷ khi hộp đóng hẳn, không huỷ sớm lúc hộp
  // còn chạy hiệu ứng đóng.
  late final _ctrl = TextEditingController(text: widget.initial);
  final _focus = FocusNode();
  final _form = GlobalKey<FormState>();
  var _busy = false;

  /// Số lần bấm Xong / Lưu với giá trị sai.
  var _invalidTries = 0;

  /// Lỗi khi lưu (bị từ chối, mất mạng...): hiện ngay dưới ô, trong hộp. Thanh
  /// thông báo của màn hình nằm dưới lớp tối của hộp, mờ và dễ bị bỏ qua.
  String? _saveError;

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!_form.currentState!.validate()) {
      // Phím Xong vừa cất bàn phím: giữ con trỏ trong ô để sửa luôn, không phải chạm lại.
      _focus.requestFocus();
      setState(() {
        _invalidTries++;
        _saveError = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _saveError = null;
    });
    try {
      final acked = await waitForWrite(widget.save(_ctrl.text));
      if (mounted) Navigator.pop(context, acked);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _saveError = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return FollowKeyboard(
      child: AlertDialog(
        // Chữ lớn + bàn phím trên máy nhỏ: nội dung cuộn được, không tràn.
        scrollable: true,
        title: Text(widget.title),
        content: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteractionIfError,
          // Ô, dòng gợi ý / báo lỗi dưới ô luôn nằm trên hàng nút, kể cả máy nhỏ chữ lớn.
          child: ErrorInView(
            focusNode: _focus,
            // Lỗi lưu, hoặc số lần bấm Xong / Lưu với giá trị sai: mỗi lần là
            // một giá trị mới nên lại cuộn cho thấy dòng lỗi.
            error: _saveError ?? (_invalidTries == 0 ? null : _invalidTries),
            always: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Đang lưu (mạng yếu là tới 8 giây) thì khoá ô: thôi giữ con trỏ
                // (bàn phím cất, kể cả khi bấm Lưu bằng VoiceOver không chạm ra
                // ngoài ô), chạm lại không mở bàn phím. Lần lưu đã lấy chữ lúc bấm
                // Lưu, sửa lúc này là mất mà hộp vẫn báo đã lưu. Chỉ khoá sau khi
                // kiểm tra đạt: giá trị sai thì [_submit] giữ con trỏ trong ô.
                ExcludeFocus(
                  excluding: _busy,
                  child: IgnorePointer(
                    ignoring: _busy,
                    child: widget.field(_ctrl, _focus, _submit),
                  ),
                ),
                if (_saveError != null) DialogError(_saveError!),
              ],
            ),
          ),
        ),
        actions: [
          // Lệnh ghi đã gửi thì không huỷ được nữa (tối đa 8 giây) → khoá Huỷ.
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy ? const ButtonSpinner() : const Text('Lưu'),
          ),
        ],
      ),
    );
  }
}
