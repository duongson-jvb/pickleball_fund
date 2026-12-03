import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuthException;
import 'package:flutter/material.dart';

import '../services/team_store.dart';
import 'common.dart';
import 'keyboard.dart';

/// Yêu cầu quyền quản trị trước khi sửa dữ liệu.
/// Trả về true nếu đang là quản trị (hoặc vừa mở khoá thành công).
Future<bool> requireAdmin(BuildContext context) async {
  final store = TeamScope.of(context);
  if (store.isAdmin) return true;
  if (!store.settings.hasAdmin) {
    final set = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        // Chữ lớn trên máy nhỏ: lời giải thích vẫn cuộn đọc hết được.
        scrollable: true,
        title: const Text('Chưa có mã bảo mật'),
        content: const Text(
          'Nhóm chưa đặt mã bảo mật quản trị nên chưa sửa được dữ liệu. '
          'Đặt mã ngay? Người giữ mã sẽ là người được sửa quỹ.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Để sau')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Đặt mã')),
        ],
      ),
    );
    if (set != true || !context.mounted) return false;
    return setupAdminPin(context);
  }
  if (!context.mounted) return false;
  return unlockAdmin(context);
}

/// Hộp thoại nhập mã để mở khoá quản trị.
Future<bool> unlockAdmin(BuildContext context) async {
  final store = TeamScope.of(context);
  final ok = await showDialog<bool>(
    context: context,
    // Chạm vùng tối chỉ cất bàn phím (xem appActions), không đóng hộp; Huỷ mới là đóng.
    barrierDismissible: false,
    builder: (_) => FollowKeyboard(child: _UnlockDialog(store)),
  );
  final owed = _relockOnClose;
  _relockOnClose = false;
  if (ok != true && owed && store.isAdmin) {
    // Lúc hộp này còn mở, một lần mở khoá đã Huỷ trước đó về muộn và chưa
    // được khoá lại. Hộp đóng mà không mở khoá → khoá lại như người dùng đã chọn.
    _relock(store);
  }
  return ok == true;
}

/// Đặt mã bảo mật lần đầu cho nhóm (tạo tài khoản quản trị).
Future<bool> setupAdminPin(BuildContext context) async {
  final store = TeamScope.of(context);
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => FollowKeyboard(child: _SetupDialog(store)),
  );
  if (ok == true && context.mounted) showSnack(context, _setupDone);
  return ok == true;
}

/// Đổi mã bảo mật (đang là quản trị).
Future<void> changeAdminPin(BuildContext context) async {
  final store = TeamScope.of(context);
  final ok = await showDialog<bool>(
    context: context,
    // Trước đây chạm vùng tối (để cất bàn phím) là đóng hộp, mất cả 3 mã đã gõ.
    barrierDismissible: false,
    builder: (_) => FollowKeyboard(child: _ChangeDialog(store)),
  );
  if (ok == true && context.mounted) showSnack(context, _changeDone);
}

const _setupDone = 'Đã đặt mã bảo mật. Bạn đang ở chế độ quản trị.';
const _setupDoneLocked = 'Mã bảo mật vừa nhập đã được đặt. Máy này vẫn khoá.';
const _changeDone = 'Đã đổi mã bảo mật';

/// Các hộp mở khoá đang có trên màn hình.
final _openUnlocks = <_UnlockDialogState>{};

/// Lệnh khoá lại đang chạy (sau một lần đăng nhập về muộn đã bị Huỷ).
Future<void>? _relocking;

/// Một lần đăng nhập đã Huỷ về muộn lúc đang có hộp mở khoá khác: hộp đó đóng
/// mà không mở khoá thì phải khoá lại.
var _relockOnClose = false;

/// Khoá lại máy sau một lần đăng nhập quản trị mà người dùng đã Huỷ (mạng ở
/// sân chậm, mã đúng về sau khi đã bấm Huỷ). Trả về false nếu đang có hộp mở
/// khoá khác: người dùng đang mở khoá lại, để hộp đó quyết định (khoá lúc này
/// là đè mất lần mở khoá đó; hộp đó đóng mà không mở khoá thì [unlockAdmin]
/// khoá lại).
bool _relockAfterCancel(TeamStore store) {
  if (_openUnlocks.any((d) => !d.closed)) {
    _relockOnClose = true;
    return false;
  }
  _relock(store);
  return true;
}

void _relock(TeamStore store) {
  final previous = _relocking;
  final run = () async {
    await previous;
    try {
      await store.auth.lock();
    } catch (_) {
      // Lỗi (thường là mất mạng) ở bước vào lại chế độ xem; đăng xuất đã xong
      // trên máy nên máy vẫn là khoá. Người dùng đã chọn Huỷ nên không báo gì.
    }
  }();
  _relocking = run;
  unawaited(run.whenComplete(() {
    if (identical(_relocking, run)) _relocking = null;
  }));
}

/// Gõ sai mã (không phải mất mạng, bị chặn tạm...).
bool _isWrongPin(Object e) =>
    e is FirebaseAuthException &&
    const {'wrong-password', 'invalid-credential', 'INVALID_LOGIN_CREDENTIALS'}.contains(e.code);

/// Thử sai nhiều lần nên Firebase chặn tạm: lỗi thuộc về ô mã đang thử.
bool _isThrottled(Object e) => e is FirebaseAuthException && e.code == 'too-many-requests';

/// Mã mới không hợp lệ (quá ngắn / quá yếu): lỗi thuộc về ô mã mới.
bool _isWeakPin(Object e) =>
    e is ArgumentError || (e is FirebaseAuthException && e.code == 'weak-password');

String _describe(Object e) => e is StateError ? e.message : friendlyError(e);

/// Phần chung của 3 hộp nhập mã: biết hộp còn mở không sau mỗi lần chờ mạng.
mixin _PinDialogState<T extends StatefulWidget> on State<T> {
  bool busy = false;
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  /// Hộp đã bị Huỷ (đang hoặc đã đóng). Dùng cùng `mounted`: trong lúc hộp
  /// chạy hiệu ứng đóng, `mounted` vẫn đúng mà pop thêm lần nữa sẽ đóng nhầm
  /// màn hình bên dưới.
  bool get closed => !mounted || !(_route?.isActive ?? false);

  /// Báo qua thanh thông báo của app, dùng được cả khi hộp đã đóng.
  ScaffoldMessengerState? get messenger => ScaffoldMessenger.maybeOf(context);

  /// Huỷ luôn bấm được, kể cả lúc đang chờ mạng (mạng ở sân chập chờn,
  /// Firebase có thể treo cả phút). Kết quả về sau khi đã huỷ không đóng gì
  /// thêm; mở khoá / đặt mã về muộn thì khoá lại máy như lúc bấm Huỷ.
  Widget cancelButton() =>
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Huỷ'));

  Widget submitButton(String label, VoidCallback onPressed) => FilledButton(
        onPressed: busy ? null : onPressed,
        child: busy ? const ButtonSpinner() : Text(label),
      );
}

class _UnlockDialog extends StatefulWidget {
  const _UnlockDialog(this.store);
  final TeamStore store;

  @override
  State<_UnlockDialog> createState() => _UnlockDialogState();
}

class _UnlockDialogState extends State<_UnlockDialog> with _PinDialogState {
  final _pin = TextEditingController();
  final _focus = FocusNode();
  String? _error;

  @override
  void initState() {
    super.initState();
    _openUnlocks.add(this);
  }

  @override
  void dispose() {
    _openUnlocks.remove(this);
    _pin.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // Đang chờ mạng thì bấm Xong / Mở khoá lần nữa không gửi thêm yêu cầu.
    if (busy) return;
    final pin = _pin.text.trim();
    if (pin.isEmpty) {
      setState(() => _error = 'Nhập mã bảo mật');
      _focus.requestFocus();
      return;
    }
    final store = widget.store;
    setState(() {
      busy = true;
      _error = null;
    });
    try {
      // Lần mở khoá trước (đã Huỷ) đang được khoá lại thì đợi xong mới đăng
      // nhập, không thì lệnh khoá về sau đè mất lần mở khoá này.
      await _relocking;
      if (!mounted || closed) return;
      final uid = await store.auth.unlock(store.repo.teamId, pin);
      if (mounted && !closed && uid != store.settings.adminUid) {
        // Có tài khoản nhưng không trùng uid đã lưu (hiếm, dữ liệu lệch) → tự sửa lại.
        await waitForWrite(store.repo.claimAdmin(uid));
      }
      if (!mounted || closed) {
        // Đã bấm Huỷ mà mã đúng về muộn: người dùng đã chọn không mở khoá →
        // khoá lại, không báo gì, máy giữ nguyên như lúc bấm Huỷ.
        _relockAfterCancel(store);
        return;
      }
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted || closed) return;
      setState(() {
        busy = false;
        _error = _describe(e);
      });
      if (_isWrongPin(e)) {
        // Ô ẩn ký tự: không thấy mã sai để sửa, gõ nối vào lại sai tiếp. Xoá
        // rồi bật lại bàn phím để gõ lại ngay.
        _pin.clear();
        _focus.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      // Bàn phím bật trên máy nhỏ / chữ lớn: nội dung cuộn được, ô nhập không
      // bị đẩy xuống dưới hàng nút.
      scrollable: true,
      // Biểu tượng tách khỏi tiêu đề để tiêu đề xuống dòng được khi chữ lớn.
      icon: const Icon(Icons.lock_outline),
      title: const Text('Mã bảo mật quản trị'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Chỉ quản trị viên mới sửa được quỹ, buổi chơi, chi phí, cài đặt. '
              'Vote thì không cần mã.'),
          const SizedBox(height: 12),
          ErrorInView(
            focusNode: _focus,
            error: _error,
            child: TextField(
              controller: _pin,
              focusNode: _focus,
              autofocus: true,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(labelText: 'Mã bảo mật', errorText: _error),
              onSubmitted: (_) => _submit(),
            ),
          ),
        ],
      ),
      actions: [
        cancelButton(),
        submitButton('Mở khoá', _submit),
      ],
    );
  }
}

class _SetupDialog extends StatefulWidget {
  const _SetupDialog(this.store);
  final TeamStore store;

  @override
  State<_SetupDialog> createState() => _SetupDialogState();
}

class _SetupDialogState extends State<_SetupDialog> with _PinDialogState {
  final _p1 = TextEditingController();
  final _p2 = TextEditingController();
  final _f1 = FocusNode();
  final _f2 = FocusNode();
  String? _e1;
  String? _other;

  @override
  void dispose() {
    _p1.dispose();
    _p2.dispose();
    _f1.dispose();
    _f2.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (busy) return;
    if (_p1.text.trim().length < 6) {
      setState(() {
        _e1 = 'Cần ít nhất 6 ký tự';
        _other = null;
      });
      _f1.requestFocus();
      return;
    }
    if (_p1.text != _p2.text) {
      // Cả hai ô đều ẩn ký tự, không biết sai ở ô nào → xoá, gõ lại từ ô đầu
      // (như khi đặt mật mã trên iPhone). Lỗi hiện ngay dưới ô có con trỏ để
      // luôn thấy được, kể cả khi bàn phím che bớt hộp thoại.
      setState(() {
        _e1 = 'Hai lần nhập không khớp, gõ lại cả hai ô';
        _other = null;
      });
      _p1.clear();
      _p2.clear();
      _f1.requestFocus();
      return;
    }
    final store = widget.store;
    final messenger = this.messenger;
    setState(() {
      busy = true;
      _e1 = _other = null;
    });
    try {
      // Như hộp mở khoá: lệnh khoá lại của lần đã Huỷ không được đè lên tài
      // khoản vừa tạo.
      await _relocking;
      if (!mounted || closed) return;
      final uid = await store.auth.createAdmin(store.repo.teamId, _p1.text.trim());
      // Tài khoản đã tạo thì PHẢI ghi uid vào nhóm, kể cả khi vừa bấm Huỷ:
      // không ghi thì nhóm kẹt (đặt lại báo "đã có mã", app vẫn coi là chưa có).
      final acked = await waitForWrite(store.repo.claimAdmin(uid));
      if (mounted && !closed) {
        Navigator.pop(context, true);
      } else {
        // Đã bấm Huỷ nhưng mã vẫn được đặt: phải báo, không thì người dùng
        // tưởng chưa có mã. Máy thì khoá lại như người dùng đã chọn, trừ khi
        // uid chưa lên tới máy chủ: lệnh ghi đang chờ chỉ được gửi dưới tài
        // khoản quản trị, khoá lúc này là nhóm kẹt ở "chưa có mã".
        final locked = acked && _relockAfterCancel(store);
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(locked ? _setupDoneLocked : _setupDone)));
      }
    } catch (e) {
      if (!mounted || closed) return;
      final weak = _isWeakPin(e);
      setState(() {
        busy = false;
        if (weak) {
          _e1 = _describe(e);
        } else {
          _other = _describe(e);
        }
      });
      if (weak) _f1.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Đặt mã bảo mật quản trị'),
      // Nhóm riêng cho các ô: phím Tiếp luôn sang ô kế tiếp. Không có nhóm thì
      // Flutter chọn theo vị trí trên màn hình, ô sau đang khuất dưới hàng nút
      // (máy nhỏ, chữ lớn, bàn phím bật) là con trỏ nhảy sang nút Huỷ.
      content: FocusTraversalGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Ít nhất 6 ký tự. Chia sẻ mã này chỉ cho người được phép sửa quỹ.'),
            const SizedBox(height: 12),
            ErrorInView(
              focusNode: _f1,
              error: _e1,
              child: TextField(
                controller: _p1,
                focusNode: _f1,
                autofocus: true,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                // Phím Tiếp: sang ô "Nhập lại" luôn, không phải chạm tay.
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: 'Mã bảo mật', errorText: _e1),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _p2,
              focusNode: _f2,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(labelText: 'Nhập lại'),
              onSubmitted: (_) => _submit(),
            ),
            if (_other != null) DialogError(_other!),
          ],
        ),
      ),
      actions: [
        cancelButton(),
        submitButton('Lưu mã', _submit),
      ],
    );
  }
}

class _ChangeDialog extends StatefulWidget {
  const _ChangeDialog(this.store);
  final TeamStore store;

  @override
  State<_ChangeDialog> createState() => _ChangeDialogState();
}

class _ChangeDialogState extends State<_ChangeDialog> with _PinDialogState {
  final _cur = TextEditingController();
  final _p1 = TextEditingController();
  final _p2 = TextEditingController();
  final _fCur = FocusNode();
  final _f1 = FocusNode();
  final _f2 = FocusNode();
  String? _eCur;
  String? _e1;
  String? _other;

  @override
  void dispose() {
    for (final c in [_cur, _p1, _p2]) {
      c.dispose();
    }
    for (final f in [_fCur, _f1, _f2]) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (busy) return;
    final cur = _cur.text.trim();
    final pin = _p1.text.trim();
    // Kiểm tra ngay trên máy, lỗi ô nào hiện dưới ô đó (trước đây mọi lỗi đều
    // hiện dưới ô cuối, kể cả sai mã hiện tại).
    final eCur = cur.isEmpty ? 'Nhập mã hiện tại' : null;
    final mismatch = pin.length >= 6 && _p1.text != _p2.text;
    final e1 = pin.length < 6
        ? 'Cần ít nhất 6 ký tự'
        // Như hộp Đặt mã: không biết gõ sai ở ô nào → xoá, gõ lại mã mới từ đầu.
        : mismatch
            ? 'Hai lần nhập không khớp, gõ lại mã mới'
            : null;
    if (eCur != null || e1 != null) {
      setState(() {
        _eCur = eCur;
        _e1 = e1;
        _other = null;
      });
      if (mismatch) {
        _p1.clear();
        _p2.clear();
      }
      (eCur != null ? _fCur : _f1).requestFocus();
      return;
    }
    final store = widget.store;
    final messenger = this.messenger;
    setState(() {
      busy = true;
      _eCur = _e1 = _other = null;
    });
    try {
      await store.auth.changePin(store.repo.teamId, cur, pin);
      if (mounted && !closed) {
        Navigator.pop(context, true);
      } else {
        // Đã bấm Huỷ nhưng máy chủ vẫn đổi: phải báo, không thì người dùng cứ
        // nhập mã cũ và bị báo sai.
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text(_changeDone)));
      }
    } catch (e) {
      if (!mounted || closed) return;
      final wrong = _isWrongPin(e);
      final atCur = wrong || _isThrottled(e);
      final weak = !atCur && _isWeakPin(e);
      setState(() {
        busy = false;
        if (atCur) {
          _eCur = _describe(e);
        } else if (weak) {
          _e1 = _describe(e);
        } else {
          _other = _describe(e);
        }
      });
      if (wrong) {
        _cur.clear();
        _fCur.requestFocus();
      } else if (weak) {
        _f1.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Đổi mã bảo mật'),
      // Phím Tiếp đi lần lượt 3 ô, không nhảy sang nút Huỷ (xem hộp Đặt mã).
      content: FocusTraversalGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ErrorInView(
              focusNode: _fCur,
              error: _eCur,
              child: TextField(
                controller: _cur,
                focusNode: _fCur,
                autofocus: true,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: 'Mã hiện tại', errorText: _eCur),
              ),
            ),
            const SizedBox(height: 8),
            ErrorInView(
              focusNode: _f1,
              error: _e1,
              child: TextField(
                controller: _p1,
                focusNode: _f1,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: 'Mã mới (≥ 6 ký tự)', errorText: _e1),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _p2,
              focusNode: _f2,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(labelText: 'Nhập lại mã mới'),
              onSubmitted: (_) => _submit(),
            ),
            if (_other != null) DialogError(_other!),
          ],
        ),
      ),
      actions: [
        cancelButton(),
        submitButton('Đổi', _submit),
      ],
    );
  }
}

/// Nút ổ khoá cho AppBar: hiện trạng thái, bấm để mở/khoá quản trị.
class AdminLockButton extends StatelessWidget {
  const AdminLockButton({super.key});

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final admin = store.isAdmin;
    return IconButton(
      tooltip: admin ? 'Đang ở chế độ quản trị · bấm để khoá' : 'Mở khoá quản trị',
      icon: Icon(admin ? Icons.lock_open : Icons.lock_outline,
          color: admin ? Colors.green.shade700 : null),
      onPressed: () async {
        if (admin) {
          if (await confirm(context, 'Khoá chế độ quản trị?',
              message: 'Vẫn xem và vote được, nhưng không sửa được dữ liệu cho tới khi nhập lại mã.',
              okLabel: 'Khoá', danger: false)) {
            try {
              await store.auth.lock();
            } catch (e) {
              if (context.mounted) showSnack(context, friendlyError(e));
            }
          }
        } else {
          await requireAdmin(context);
        }
      },
    );
  }
}
