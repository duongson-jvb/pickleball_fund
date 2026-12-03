import 'package:flutter/material.dart';

import '../widgets/common.dart';

/// Màn hình nhập mã nhóm. Mọi thành viên dùng chung một mã để thấy
/// cùng dữ liệu. Mã nhóm hoạt động như "mật khẩu" của nhóm.
class TeamGateScreen extends StatefulWidget {
  const TeamGateScreen({super.key, required this.onJoin, this.teamExists});
  final Future<void> Function(String teamId, String teamName) onJoin;

  /// Mã [teamId] đã có nhóm chưa. Có truyền thì mã chưa có nhóm sẽ được hỏi
  /// lại trước khi tạo nhóm mới: gõ sai một ký tự là rơi vào một nhóm trống,
  /// người dùng tưởng mất hết dữ liệu.
  final Future<bool> Function(String teamId)? teamExists;

  @override
  State<TeamGateScreen> createState() => _TeamGateScreenState();
}

class _TeamGateScreenState extends State<TeamGateScreen> {
  static const _defaultName = 'Team Pickleball';

  /// Mạng ở sân chập chờn: kiểm tra mã quá lâu thì báo lỗi, không quay mãi.
  static const _checkTimeout = Duration(seconds: 15);

  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  final _name = TextEditingController(text: _defaultName);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _codeFocus.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // Phím Xong trên bàn phím vẫn gọi được hàm này khi nút đang xám.
    if (_busy || !_form.currentState!.validate()) return;
    final code = _code.text.trim().toLowerCase();
    final name = _name.text.trim().isEmpty ? _defaultName : _name.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final exists = widget.teamExists;
      if (exists != null && !await exists(code).timeout(_checkTimeout)) {
        if (!mounted) return;
        // Đang chờ người dùng trả lời chứ không chờ mạng: thôi quay vòng.
        setState(() => _busy = false);
        final create = await confirm(
          context,
          'Chưa có nhóm với mã "$code"',
          message: 'Tạo nhóm mới "$name" với mã này? Nếu bạn định vào nhóm đã có, '
              'bấm Huỷ rồi kiểm tra lại mã.',
          okLabel: 'Tạo nhóm mới',
          danger: false,
        );
        if (!mounted) return;
        if (!create) {
          // Đưa con trỏ về ô mã để sửa ngay, khỏi phải chạm lại.
          _codeFocus.requestFocus();
          return;
        }
        setState(() => _busy = true);
      }
      await widget.onJoin(code, name);
    } catch (e) {
      final reason = friendlyError(e);
      if (mounted) setState(() => _error = 'Không vào được nhóm: $reason');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Bàn phím lên thì form cuộn về đầu: chừa thanh trạng thái / Dynamic
      // Island để logo và tiêu đề không chui xuống dưới.
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _form,
                autovalidateMode: AutovalidateMode.onUserInteractionIfError,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.sports_tennis, size: 72, color: Color(0xFF00897B)),
                    const SizedBox(height: 12),
                    Text('Quỹ Pickleball',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineMedium),
                    const SizedBox(height: 8),
                    const Text(
                      'Nhập mã nhóm để vào. Cả team dùng chung một mã, '
                      'ai có mã sẽ xem và cập nhật được quỹ.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    // Chuyển ô (phím Tab, trợ năng) đi hết hai ô nhập rồi mới
                    // tới nút "Vào nhóm", dù bàn phím che ô nào.
                    FocusTraversalGroup(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextFormField(
                            controller: _code,
                            focusNode: _codeFocus,
                            autofocus: true,
                            // Mã nhóm là chuỗi kỹ thuật: bàn phím chữ Latin
                            // (iPhone không bật Telex), tắt tự sửa, gợi ý, gạch
                            // ngang và ngoặc "thông minh" để máy không tự đổi
                            // mã đã gõ.
                            keyboardType: TextInputType.visiblePassword,
                            autocorrect: false,
                            enableSuggestions: false,
                            smartDashesType: SmartDashesType.disabled,
                            smartQuotesType: SmartQuotesType.disabled,
                            // Phần lớn người dùng chỉ cần gõ mã: bấm Xong là vào
                            // luôn (mã chưa có nhóm thì còn hỏi lại, sửa tên được).
                            textInputAction: TextInputAction.done,
                            onFieldSubmitted: (_) => _submit(),
                            decoration: const InputDecoration(
                              labelText: 'Mã nhóm',
                              helperText: 'Ít nhất 6 ký tự, chữ/số, nên khó đoán',
                              prefixIcon: Icon(Icons.key),
                            ),
                            validator: (v) {
                              final s = (v ?? '').trim();
                              if (s.length < 6) return 'Mã nhóm cần ít nhất 6 ký tự';
                              if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(s)) {
                                return 'Chỉ dùng chữ, số, gạch ngang / gạch dưới';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: _name,
                            textCapitalization: TextCapitalization.sentences,
                            textInputAction: TextInputAction.done,
                            decoration: const InputDecoration(
                              labelText: 'Tên nhóm (nếu tạo mới)',
                              prefixIcon: Icon(Icons.group),
                            ),
                            onFieldSubmitted: (_) => _submit(),
                          ),
                        ],
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!,
                          style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ],
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: _busy ? null : _submit,
                      icon: _busy ? const ButtonSpinner() : const Icon(Icons.login),
                      label: const Text('Vào nhóm'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
