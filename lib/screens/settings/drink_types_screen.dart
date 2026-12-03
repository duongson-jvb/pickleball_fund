import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';

/// Quản lý loại nước và lịch sử giá theo ngày.
class DrinkTypesScreen extends StatelessWidget {
  const DrinkTypesScreen({super.key});

  Future<void> _add(BuildContext context) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    final sent = await showDialog<bool>(
      context: context,
      // Chạm vùng tối quanh hộp chỉ cất bàn phím, không đóng hộp làm mất chữ
      // đã gõ; muốn bỏ thì bấm Huỷ.
      barrierDismissible: false,
      // Hộp đi theo bàn phím ngay trong từng khung hình (xem [FollowKeyboard]):
      // đang gõ mà dải "Đừng tắt app" hiện / mất (một lần lưu khác chậm rồi vào
      // máy) thì hộp không nhảy dưới ngón tay; bàn phím bật lên không che nút.
      builder: (_) => const FollowKeyboard(child: _AddDrinkDialog()),
    );
    if (context.mounted) _reportOffline(context, sent);
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final types = store.drinkTypes;
    // Chừa chỗ cho nút "Thêm loại nước" cộng thanh Home: cuộn hết thì dòng cuối
    // nằm trên nút, không bị nút che (cả dòng cuối câu hướng dẫn khi chưa có
    // loại nước nào, chữ rất lớn trên máy nhỏ).
    final bottomGap = 88 + MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(title: const Text('Loại nước & giá')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context),
        icon: const Icon(Icons.add),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Thêm loại nước'),
      ),
      body: types.isEmpty
          ? EmptyHint(
              'Chưa có loại nước.\nThêm các loại nước thường uống và giá để tính tiền nước mỗi buổi.',
              icon: Icons.local_drink_outlined,
              bottomGap: bottomGap)
          : ListView(
              padding: EdgeInsets.only(bottom: bottomGap),
              children: [
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Giá nước áp dụng theo ngày: buổi chơi sẽ lấy giá của lần sửa gần nhất '
                    'trước ngày chơi. Bạn cũng có thể sửa giá riêng trong từng buổi.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                for (final t in types)
                  ListTile(
                    leading: CircleAvatar(
                      radius: 18,
                      backgroundColor: t.active ? null : Colors.grey.shade300,
                      child: Text(t.codeLabel.isEmpty ? '?' : t.codeLabel,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    title: Text(t.name,
                        style: t.active
                            ? null
                            : const TextStyle(decoration: TextDecoration.lineThrough)),
                    subtitle: Text(
                      t.prices.isEmpty
                          ? 'Chưa có giá'
                          : 'Giá hiện tại ${vnd(t.latestPrice)} (từ ${fmtDate(t.prices.last.date)})',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => DrinkTypeDetailScreen(typeId: t.id)),
                    ),
                  ),
              ],
            ),
    );
  }
}

class DrinkTypeDetailScreen extends StatefulWidget {
  const DrinkTypeDetailScreen({super.key, required this.typeId});
  final String typeId;

  @override
  State<DrinkTypeDetailScreen> createState() => _DrinkTypeDetailScreenState();
}

class _DrinkTypeDetailScreenState extends State<DrinkTypeDetailScreen> {
  /// Bản loại nước thấy lần gần nhất.
  DrinkType? _last;

  /// Màn này vừa xoá loại nước và đang trượt về danh sách.
  bool _leaving = false;

  String get typeId => widget.typeId;

  /// Đổi giá (mốc mới) hoặc sửa / xoá một mốc trong lịch sử ([existing]).
  Future<void> _setPrice({DrinkPrice? existing}) async {
    if (!await requireAdmin(context) || !mounted) return;
    final t = TeamScope.of(context).drinkTypeById(typeId);
    if (t == null) return;
    final sent = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      // Đi theo bàn phím ngay, không nhảy (xem hộp Thêm loại nước).
      builder: (_) => FollowKeyboard(child: _PriceDialog(type: t, existing: existing)),
    );
    if (mounted) _reportOffline(context, sent);
  }

  Future<void> _rename() async {
    // Hỏi mã trước khi mở hộp, không để người dùng gõ xong mới bị từ chối.
    if (!await requireAdmin(context) || !mounted) return;
    final t = TeamScope.of(context).drinkTypeById(typeId);
    if (t == null) return;
    final sent = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      // Đi theo bàn phím ngay, không nhảy (xem hộp Thêm loại nước).
      builder: (_) => FollowKeyboard(child: _RenameDialog(type: t)),
    );
    if (mounted) _reportOffline(context, sent);
  }

  Future<void> _toggle() async {
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final t = store.drinkTypeById(typeId);
    if (t == null) return;
    final messenger = ScaffoldMessenger.of(context);
    // Firestore đổi trên máy ngay; màn này không có chỗ nào hiện trạng thái
    // bán nên báo bằng một dòng.
    final write = store.repo.updateDrinkType(t, active: !t.active);
    _snack(messenger, t.active ? 'Đã ngưng bán ${t.name}' : 'Đã bán lại ${t.name}');
    try {
      await write;
    } catch (e) {
      _snack(messenger, friendlyError(e));
    }
  }

  Future<void> _delete() async {
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final t = store.drinkTypeById(typeId);
    if (t == null) return;
    if (!await confirm(context, 'Xoá loại nước ${t.name}?',
            message: 'Các buổi đã tính vẫn giữ nguyên số tiền.') ||
        !mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    // Xoá thẳng: rời màn ngay. Chờ máy chủ xác nhận thì màn này hiện trang
    // trống "Đã xoá" (mất mạng là đứng mãi ở đó).
    _leaving = true;
    Navigator.pop(context);
    try {
      await store.repo.deleteDrinkType(t.id);
    } catch (e) {
      _snack(messenger, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final live = store.drinkTypeById(typeId);
    if (live != null) _last = live;
    // Firestore xoá trên máy ngay khi gửi lệnh, lúc màn này còn đang trượt ra:
    // vẽ tiếp bản cuối cùng, không chớp sang trang trống "Đã xoá" suốt lúc
    // trượt. Bị xoá ở máy khác trong lúc đang xem thì vẫn báo "Đã xoá".
    final t = live ?? (_leaving ? _last : null);
    if (t == null) {
      return Scaffold(appBar: AppBar(), body: const EmptyHint('Đã xoá'));
    }
    final history = t.prices.reversed.toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(t.codeLabel.isEmpty ? t.name : '${t.codeLabel} · ${t.name}'),
        actions: [
          IconButton(
            tooltip: 'Đổi tên',
            icon: const Icon(Icons.edit),
            onPressed: _rename,
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'toggle') {
                _toggle();
              } else if (v == 'delete') {
                _delete();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 'toggle',
                  child: Text(t.active ? 'Ngưng bán' : 'Bán lại')),
              const PopupMenuItem(value: 'delete', child: Text('Xoá')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _setPrice,
        icon: const Icon(Icons.price_change),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Đổi giá'),
      ),
      body: ListView(
        // Chừa chỗ cho nút "Đổi giá" cộng thanh Home (xem màn danh sách).
        padding: EdgeInsets.only(bottom: 88 + MediaQuery.paddingOf(context).bottom),
        children: [
          Card(
            child: ListTile(
              title: const Text('Giá hiện tại'),
              // Chữ trợ năng rất lớn: số tiền 20pt không phóng theo mãi, kẻo
              // "Giá hiện tại" bị bẻ giữa chữ.
              trailing: ListTrailing(Text(vnd(t.latestPrice),
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Lịch sử giá', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          for (final p in history)
            ListTile(
              dense: true,
              leading: const Icon(Icons.history),
              title: Text(vnd(p.price)),
              subtitle: Text('Áp dụng từ ${fmtDate(p.date)}'),
              trailing: const Icon(Icons.edit, size: 18),
              onTap: () => _setPrice(existing: p),
            ),
        ],
      ),
    );
  }
}

/// Hộp thoại trả về false: máy chủ chưa nhận (mất mạng). Firestore đã lưu trên
/// máy và tự gửi khi có mạng.
void _reportOffline(BuildContext context, bool? sent) {
  if (sent == false) showSnack(context, 'Đã lưu trên máy, sẽ gửi lên khi có mạng');
}

/// Báo qua ScaffoldMessenger lấy sẵn từ trước: lúc lệnh ghi xong (hoặc lỗi)
/// thì màn / hộp thoại có thể đã đóng.
void _snack(ScaffoldMessengerState messenger, String text) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Lưu ngay trong hộp thoại: trong lúc chờ máy chủ thì nút chính quay vòng, các
/// nút khác mờ; lưu xong mới đóng, trả về true (hoặc false khi mất mạng: đã lưu
/// trên máy). Lỗi thì báo ngay trong hộp, giữ nguyên chữ đã gõ để thử lại.
mixin _SaveInDialog<T extends StatefulWidget> on State<T> {
  /// Đang lưu. Các ô nhập của hộp đặt `enabled: !busy`: mạng yếu là chờ tới 8
  /// giây, lần lưu đã lấy chữ lúc bấm lưu; ô còn sửa được thì chữ sửa thêm bị
  /// bỏ mà hộp vẫn báo đã lưu. Khoá ô cũng cất luôn bàn phím.
  bool busy = false;

  /// Câu báo lỗi của lần lưu vừa rồi, giữ tới lần bấm lưu sau. Báo trong hộp
  /// chứ không bằng SnackBar: SnackBar nằm dưới lớp tối của hộp, chữ lớn thì
  /// bị chính hộp che mất nửa câu.
  String? error;
  final _errorKey = GlobalKey();

  /// [write] là lệnh ghi thẳng (không phải transaction) nên chờ có giới hạn.
  Future<void> save(Future<void> Function() write) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final sent = await waitForWrite(write());
      if (mounted) Navigator.pop(context, sent);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = 'Không lưu được: ${friendlyError(e)}';
      });
      _revealError(_errorKey);
    }
  }

  /// Dòng báo lỗi, đặt cuối nội dung hộp (ngay trên hàng nút).
  List<Widget> errorLine() => [
        if (error != null) ...[
          const SizedBox(height: 12),
          _ErrorText(error!, key: _errorKey),
        ],
      ];

  /// Đang lưu thì nút Back (Android) / Esc không đóng được hộp.
  Widget guard(Widget dialog) => PopScope(canPop: !busy, child: dialog);

  Widget cancelButton() => TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Huỷ'),
      );

  Widget primaryButton(String label, VoidCallback onPressed) => FilledButton(
        onPressed: busy ? null : onPressed,
        child: busy ? const ButtonSpinner() : Text(label),
      );
}

/// Câu báo lỗi đỏ trong hộp thoại; VoiceOver đọc ngay khi câu hiện ra.
class _ErrorText extends StatelessWidget {
  const _ErrorText(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
        // Thẳng lề trái với các ô, không nằm giữa hộp.
        width: double.infinity,
        child: Semantics(
          liveRegion: true,
          child: Text(text, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      );
}

/// Cuộn nội dung hộp cho thấy dòng lỗi vừa hiện: chữ lớn thì cuối nội dung
/// có thể nằm khuất sau hàng nút.
void _revealError(GlobalKey key) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final line = key.currentContext;
    if (line == null || !line.mounted) return;
    Scrollable.ensureVisible(line,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut);
  });
}

class _AddDrinkDialog extends StatefulWidget {
  const _AddDrinkDialog();

  @override
  State<_AddDrinkDialog> createState() => _AddDrinkDialogState();
}

class _AddDrinkDialogState extends State<_AddDrinkDialog> with _SaveInDialog {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _price = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    super.dispose();
  }

  void _submit() {
    if (busy || !validateAndReveal(_form)) return;
    final store = TeamScope.of(context);
    save(() => store.repo.addDrinkType(_name.text, parseAmount(_price.text),
        code: store.nextDrinkCode));
  }

  @override
  Widget build(BuildContext context) {
    return guard(AlertDialog(
      // Chữ cỡ lớn + bàn phím: nội dung cuộn được, ô giá không bị nút che.
      scrollable: true,
      title: const Text('Thêm loại nước'),
      // Phím Tiếp đi hết các ô rồi mới tới hàng nút, kể cả khi ô sau còn khuất
      // dưới mép hộp (mặc định Flutter xếp theo toạ độ, nút có thể đứng trước).
      content: FocusTraversalGroup(
        child: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteractionIfError,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                autofocus: true,
                enabled: !busy,
                // Return chuyển sang ô giá, bàn phím không cụp xuống rồi bật lên.
                textInputAction: TextInputAction.next,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Tên (VD: Revive, Nước suối)'),
                validator: (v) => (v ?? '').trim().isEmpty ? 'Nhập tên' : null,
              ),
              const SizedBox(height: 12),
              AmountField(
                controller: _price,
                label: 'Giá hiện tại',
                enabled: !busy,
                // Ô cuối của hộp: Xong là thêm luôn.
                onFieldSubmitted: (_) => _submit(),
              ),
              ...errorLine(),
            ],
          ),
        ),
      ),
      actions: [cancelButton(), primaryButton('Thêm', _submit)],
    ));
  }
}

class _PriceDialog extends StatefulWidget {
  const _PriceDialog({required this.type, this.existing});
  final DrinkType type;

  /// Mốc giá đang sửa; null = thêm mốc mới ("Đổi giá").
  final DrinkPrice? existing;

  @override
  State<_PriceDialog> createState() => _PriceDialogState();
}

class _PriceDialogState extends State<_PriceDialog> with _SaveInDialog {
  final _form = GlobalKey<FormState>();
  late final _price = TextEditingController(text: widget.existing?.price.toString() ?? '');
  late DateTime _date = widget.existing?.date ?? DateTime.now();

  @override
  void dispose() {
    _price.dispose();
    super.dispose();
  }

  /// Bản mới nhất (lịch giá có thể vừa đổi ở máy khác trong lúc mở hộp).
  DrinkType get _type => TeamScope.of(context).drinkTypeById(widget.type.id) ?? widget.type;

  Future<void> _submit() async {
    if (busy || !validateAndReveal(_form)) return;
    final price = parseAmount(_price.text);
    final old = widget.existing;
    // Ngày chọn đã có một mốc khác: lưu sẽ thay mốc đó, hỏi trước cho khỏi
    // mất giá cũ mà không biết.
    final clash = _type.prices.where((p) =>
        _sameDay(p.date, _date) &&
        (old == null || !_sameDay(p.date, old.date)) &&
        p.price != price);
    if (clash.isNotEmpty) {
      final replace = await confirm(
          context, 'Ngày ${fmtDate(_date)} đã có giá ${vnd(clash.first.price)}',
          message: 'Thay bằng giá ${vnd(price)}?', okLabel: 'Thay', danger: false);
      if (!replace || !mounted) return;
    }
    final store = TeamScope.of(context);
    final type = _type;
    // Sửa một mốc mà đổi ngày: mốc ở ngày cũ phải mất đi (replacing), không
    // thì thành hai mốc và giá sai vẫn áp cho các buổi ở giữa.
    await save(() => store.repo.setDrinkPrice(type, _date, price, replacing: old?.date));
  }

  Future<void> _delete() async {
    final old = widget.existing!;
    if (!await requireAdmin(context) || !mounted) return;
    final ok = await confirm(context, 'Xoá mốc giá ${vnd(old.price)}?',
        message: 'Áp dụng từ ${fmtDate(old.date)}. Các buổi đã tính vẫn giữ nguyên số tiền.');
    if (!ok || !mounted) return;
    final store = TeamScope.of(context);
    final type = _type;
    final messenger = ScaffoldMessenger.of(context);
    // Xoá thẳng: đóng hộp ngay (Firestore xoá trên máy trước), lỗi báo ở màn
    // bên dưới. Kể cả lỗi "phải còn ít nhất một mốc giá" khi các mốc khác
    // vừa bị xoá ở máy khác.
    Navigator.pop(context);
    try {
      await store.repo.deleteDrinkPrice(type, old.date);
    } catch (e) {
      _snack(messenger, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final old = widget.existing;
    // Loại nước phải còn ít nhất một mốc giá: chỉ cho xoá khi còn mốc khác.
    final canDelete = old != null && _type.prices.any((p) => !_sameDay(p.date, old.date));
    return guard(AlertDialog(
      scrollable: true,
      title: Text(old == null ? 'Đổi giá ${widget.type.name}' : 'Sửa giá ${widget.type.name}'),
      // Hàng nút đứng sau mọi ô khi đi bằng bàn phím (xem hộp Thêm loại nước).
      content: FocusTraversalGroup(
        child: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteractionIfError,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Xong chỉ cất bàn phím, chỉ nút Lưu mới lưu: bên dưới còn ô
              // "Áp dụng từ ngày", người dùng cất bàn phím để chọn ngày; lưu
              // ngay thì giá mới áp từ hôm nay, tính sai tiền nước các buổi.
              AmountField(
                controller: _price,
                label: 'Giá mới',
                autofocus: true,
                enabled: !busy,
              ),
              // Đang lưu thì không mở lịch: lưu xong hộp tự đóng, lịch đang mở
              // sẽ bị đóng nhầm thay cho hộp.
              IgnorePointer(
                ignoring: busy,
                child: DateTile(
                  label: 'Áp dụng từ ngày',
                  date: _date,
                  onChanged: (d) => setState(() => _date = d),
                ),
              ),
              ...errorLine(),
            ],
          ),
        ),
      ),
      actions: [
        if (canDelete)
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            onPressed: busy ? null : _delete,
            child: const Text('Xoá mốc giá'),
          ),
        cancelButton(),
        primaryButton('Lưu', _submit),
      ],
    ));
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.type});
  final DrinkType type;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> with _SaveInDialog {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.type.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    if (busy || !validateAndReveal(_form)) return;
    final store = TeamScope.of(context);
    final type = store.drinkTypeById(widget.type.id) ?? widget.type;
    save(() => store.repo.updateDrinkType(type, name: _name.text));
  }

  @override
  Widget build(BuildContext context) {
    return guard(AlertDialog(
      scrollable: true,
      title: const Text('Đổi tên'),
      content: FocusTraversalGroup(
        child: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteractionIfError,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                autofocus: true,
                enabled: !busy,
                textInputAction: TextInputAction.done,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Tên loại nước'),
                // Trước đây để trống bấm Lưu thì hộp đóng mà không đổi gì.
                validator: (v) => (v ?? '').trim().isEmpty ? 'Nhập tên' : null,
                // Hộp chỉ có một ô: Xong là lưu.
                onFieldSubmitted: (_) => _submit(),
              ),
              ...errorLine(),
            ],
          ),
        ),
      ),
      actions: [cancelButton(), primaryButton('Lưu', _submit)],
    ));
  }
}
