import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuthException;
import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' show ClientException;

import '../models/models.dart';
import '../services/auth_service.dart';
import '../services/image_util.dart';
import '../services/team_repository.dart' show SentWrite;
import '../services/zalo_bot_service.dart' show ZaloBotException;
import '../utils/format.dart';
import '../utils/net_error.dart';
import '../utils/text.dart';
import 'keyboard.dart';

/// Ô nhập số tiền (chấp nhận 50k, 1tr, 50.000...).
class AmountField extends StatelessWidget {
  const AmountField({
    super.key,
    required this.controller,
    this.label = 'Số tiền',
    this.autofocus = false,
    this.onChanged,
    this.focusNode,
    this.textInputAction,
    this.onFieldSubmitted,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String label;
  final bool autofocus;

  /// false trong lúc đang lưu: ô mờ đi, không nhận chạm / con trỏ như các ô khác.
  final bool enabled;
  final ValueChanged<int>? onChanged;
  final FocusNode? focusNode;

  /// Phím Return của bàn phím: mặc định "Xong" (cất bàn phím). Ô còn ô nhập
  /// phía sau thì truyền [TextInputAction.next].
  final TextInputAction? textInputAction;

  /// Bấm phím Return (vd. Lưu luôn trong hộp thoại một ô).
  final ValueChanged<String>? onFieldSubmitted;

  /// Bàn phím số có dấu: trên iPhone là bàn phím "số và dấu câu", CÓ phím Xong
  /// và phím ABC để gõ 50k, 1tr. Bàn phím số thập phân mặc định của iPhone không
  /// có phím Xong cũng không có chữ, gõ theo gợi ý không được.
  static const keyboardType = TextInputType.numberWithOptions(signed: true, decimal: true);

  /// Bàn phím số của Android không có chữ nên không gợi ý k / tr.
  static String get hint => !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? 'Ví dụ: 50000 hoặc 50.000'
      : 'Ví dụ: 50000, 50k, 1tr';

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: enabled,
      keyboardType: keyboardType,
      textInputAction: textInputAction ?? TextInputAction.done,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        suffixText: 'đ',
        helperText: hint,
      ),
      validator: (v) => parseAmount(v ?? '') <= 0 ? 'Nhập số tiền hợp lệ' : null,
      onChanged: (v) => onChanged?.call(parseAmount(v)),
      onFieldSubmitted: onFieldSubmitted,
    );
  }
}

/// Chữ hiện trong vòng tròn đại diện: chữ cái đầu tiên của tên ("🌸 Lan" →
/// "L"). Cắt theo ký tự hiển thị chứ không theo mã UTF-16: lấy `name[0]` của
/// tên bắt đầu bằng emoji là cắt đôi emoji, ra ký tự lỗi.
String initialOf(String name) {
  final chars = name.trim().characters;
  final letter = RegExp(r'\p{L}', unicode: true);
  for (final c in chars) {
    if (letter.hasMatch(c)) return c.toUpperCase();
  }
  return chars.isEmpty ? '?' : chars.first;
}

/// Hộp thoại xác nhận đơn giản. Trả về true nếu đồng ý.
Future<bool> confirm(BuildContext context, String title,
    {String? message, String okLabel = 'Xoá', bool danger = true}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      // Chữ lớn trên máy nhỏ: lời cảnh báo dài vẫn cuộn đọc hết được.
      scrollable: true,
      title: Text(title),
      content: message == null ? null : Text(message),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Huỷ')),
        FilledButton(
          style: danger
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error)
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(okLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Hàng nút ghim dưới đáy form (Lưu, Cập nhật quỹ…): đặt vào
/// `Scaffold.bottomNavigationBar`, nằm ngay trên bàn phím khi đang gõ, trên
/// thanh Home khi không.
///
/// Để trong thân màn hình thì Scaffold không biết hàng nút này, thanh báo
/// (SnackBar) nằm đè lên nút: lưu hỏng mà bấm lại nút ngay để thử lại là trúng
/// thanh báo, không có gì xảy ra. Ở chỗ thanh dưới, mọi thanh báo hiện lúc form
/// đang mở (của form, kết quả về muộn của việc khác) đều nằm trên hàng nút;
/// quay ra màn khác thì về chỗ thường của màn đó, không mang theo lề của form.
/// (Lời dặn "Mạng yếu… Đừng tắt app." không phải thanh báo: nó ở dải dưới cùng
/// màn hình, dưới hàng nút, xem lib/widgets/slow_save_bar.dart.)
class PinnedBar extends StatelessWidget {
  const PinnedBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        // Thanh dưới của Scaffold không tự né bàn phím: chừa đúng phần bàn phím,
        // thân màn hình ngắn lại tương ứng (như khi nút nằm trong thân màn hình).
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: child,
      );
}

/// Đánh dấu các màn đang là một tab của màn chính (có thanh tab dưới).
///
/// Nút nổi của tab ("Tạo buổi / vote", "Thêm", "Thêm chi phí") khi đó do
/// Scaffold của màn chính giữ, không nằm trong Scaffold của tab: thanh báo
/// (SnackBar) chỉ hiện ở Scaffold ngoài cùng và chỉ đẩy nút nổi của chính
/// Scaffold đó lên. Nút nằm trong tab thì thanh báo đè lên nút: thêm liền mấy
/// người chơi phải chờ câu "Đã thêm…" tắt mới bấm "Thêm" lại được.
class HomeTab extends InheritedWidget {
  const HomeTab({super.key, required super.child});

  /// Màn ở [context] có nằm trong một tab của màn chính không (màn mở riêng,
  /// hay mở chồng lên màn chính, thì không).
  static bool contains(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HomeTab>() != null;

  @override
  bool updateShouldNotify(HomeTab oldWidget) => false;
}

/// Câu báo lỗi ngắn bằng tiếng Việt cho người dùng, thay cho chữ kỹ thuật
/// kiểu "[cloud_firestore/unavailable] …".
String friendlyError(Object e) {
  if (e is FirebaseAuthException) return AuthService.describe(e);
  if (e is FirebaseException) {
    switch (e.code) {
      case 'permission-denied':
        return 'Cần mã bảo mật quản trị để sửa';
      case 'unavailable':
      case 'deadline-exceeded':
        return 'Không kết nối được máy chủ, kiểm tra mạng rồi thử lại';
      case 'not-found':
        return 'Dữ liệu đã bị xoá ở máy khác';
      case 'resource-exhausted':
        return 'Máy chủ đang quá tải, thử lại sau';
    }
    return e.message ?? e.code;
  }
  if (e is TimeoutException) return 'Mạng chậm, chưa nhận được phản hồi';
  // Lỗi mạng của gói http (mất mạng, sai địa chỉ...): câu gốc tiếng Anh, có cả
  // địa chỉ webhook kèm mã nhóm. Lỗi bắt tay TLS (Wi-Fi ở sân bắt đăng nhập
  // trước) không được gói lại nên kiểm riêng.
  if (e is ClientException || isLowLevelNetworkError(e)) {
    return 'Không kết nối được, kiểm tra mạng rồi thử lại';
  }
  // Lỗi bot đã là câu tiếng Việt; nơi hiện đã nói là Zalo nên bỏ tiền tố
  // "Zalo Bot:", chỉ giữ mã lỗi Zalo trả về nếu có.
  if (e is ZaloBotException) return '${e.message}${e.code == null ? '' : ' (${e.code})'}';
  // Lỗi tự viết dạng Exception('…') đã là câu tiếng Việt: bỏ chữ "Exception: ".
  return AuthService.describe(e).replaceFirst(RegExp(r'^Exception: '), '');
}

/// Chờ một lệnh ghi THẲNG vào Firestore (set / add / update / batch; KHÔNG dùng
/// cho transaction) tối đa [timeout].
///
/// Firestore ghi vào bộ nhớ máy ngay và tự gửi lên khi có mạng, nhưng Future
/// chỉ xong khi máy chủ nhận: mất mạng ở sân là chờ mãi, nút cứ xám. Trả về
/// true nếu máy chủ đã nhận, false nếu quá hạn (đã lưu trên máy, đang chờ
/// mạng). Lỗi (vd. bị từ chối quyền) thì ném ra như thường.
///
/// Transaction thì khác: mất mạng là thất bại chứ không xếp hàng, nên phải chờ
/// kết quả thật, không được báo "sẽ tự gửi".
Future<bool> waitForWrite(Future<void> write,
    {Duration timeout = const Duration(seconds: 8)}) async {
  try {
    await write.timeout(timeout);
    return true;
  } on TimeoutException {
    // Lệnh ghi vẫn chạy tiếp; nếu về sau mới lỗi thì báo qua bộ báo lỗi chung.
    unawaited(write.catchError((Object e, StackTrace s) {
      FlutterError.reportError(
          FlutterErrorDetails(exception: e, stack: s, library: 'lưu dữ liệu'));
    }));
    return false;
  }
}

/// Lệnh ghi đã nằm trong máy, máy chủ chưa nhận (mất mạng): Firestore tự gửi
/// khi có mạng, tắt app cũng không mất.
const savedOnDevice = 'Đã lưu trên máy, sẽ gửi lên khi có mạng';

/// Như [savedOnDevice], cho lệnh xoá.
const deletedOnDevice = 'Đã xoá trên máy, sẽ gửi lên khi có mạng';

/// Quá lâu mà lệnh ghi còn chưa vào được bộ nhớ máy (mạng yếu: hàng đợi lưu
/// còn đang đọc dữ liệu từ máy chủ). Tắt app lúc này là mất lần lưu đó, nên
/// chưa được báo [savedOnDevice]. Hiện ở dải dưới cùng màn hình tới đúng lúc
/// lệnh ghi vào máy (SlowSaves trong lib/widgets/slow_save_bar.dart), không
/// phải thanh báo: thanh báo nằm đè lên thân màn hình, câu báo khác cất mất nó.
const savingSlowly = 'Mạng yếu, đang lưu vào máy… Đừng tắt app.';

/// Chờ một lệnh ghi đi qua hàng đợi lưu (`TeamRepository.queueExpenseSave`,
/// `queueExpenseDelete`, `queueSessionDelete`): true = máy chủ đã nhận trong
/// [timeout]; false = đã vào bộ nhớ máy nhưng máy chủ chưa nhận (báo
/// [savedOnDevice]). Lỗi (kể cả lỗi trước lúc gửi) thì ném ra.
///
/// Khác [waitForWrite]: lệnh xếp hàng có thể quá [timeout] mà CHƯA vào máy
/// (mạng yếu, việc trước còn đang đọc). Lúc đó gọi [onSlow] một lần (để dặn
/// [savingSlowly]; người gọi bỏ lời dặn khi hàm này trả về hay ném lỗi) rồi
/// chờ tiếp tới khi lệnh vào máy mới trả false.
Future<bool> waitForQueuedWrite(SentWrite write,
    {Duration timeout = const Duration(seconds: 8), VoidCallback? onSlow}) async {
  var landed = false;
  var acked = false;
  final applied = write.applied.then<void>((_) {
    landed = true;
  });
  // Cùng một lỗi tới cả hai mốc: báo một lần, qua đường chờ bên dưới.
  applied.then((_) {}, onError: (Object _) {});
  write.acked.then<void>((_) {
    acked = true;
  }, onError: (Object _) {});
  try {
    await write.acked.timeout(timeout);
    return true;
  } on TimeoutException {
    if (!landed) onSlow?.call();
    await applied;
    // Máy chủ có thể nhận cùng lúc lệnh vào máy (Android: mốc vào máy là lúc
    // máy chủ nhận, hoặc sau 1 giây): đã nhận thì không báo "trên máy".
    await Future<void>.delayed(Duration.zero);
    if (acked) return true;
    // Máy chủ từ chối về sau thì báo qua bộ báo lỗi chung (như [waitForWrite]).
    unawaited(write.acked.catchError((Object e, StackTrace s) {
      FlutterError.reportError(
          FlutterErrorDetails(exception: e, stack: s, library: 'lưu dữ liệu'));
    }));
    return false;
  }
}

/// Kiểm tra cả form. Có ô sai thì cuộn tới ô sai nằm trên cùng rồi trả về
/// false: người dùng thường bấm Lưu ở cuối form, còn chữ báo lỗi đỏ lại nằm ở
/// đầu form, khuất màn hình, trông như nút không làm gì.
///
/// Mọi ô phải luôn được dựng: thân form dùng SingleChildScrollView + Column,
/// KHÔNG dùng ListView (ô ngoài màn hình bị ListView huỷ thì Form bỏ qua, ô
/// bắt buộc còn trống vẫn lưu được).
bool validateAndReveal(GlobalKey<FormState> form) {
  final bad = form.currentState!.validateGranularly();
  if (bad.isEmpty) return true;
  BuildContext? top;
  double? topY;
  for (final f in bad) {
    final box = f.context.findRenderObject();
    if (box is RenderBox && box.attached && box.hasSize) {
      final y = box.localToGlobal(Offset.zero).dy;
      if (topY == null || y < topY) {
        topY = y;
        top = f.context;
      }
    } else {
      top ??= f.context;
    }
  }
  if (top != null && top.mounted) {
    Scrollable.ensureVisible(top,
        alignment: 0.1, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }
  return false;
}

/// Vòng quay nhỏ đặt vào chỗ biểu tượng / nhãn của nút trong lúc đang lưu.
class ButtonSpinner extends StatelessWidget {
  const ButtonSpinner({super.key, this.size = 18});
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: const CircularProgressIndicator(strokeWidth: 2),
      );
}

/// Chọn nhiều người chơi bằng chip, xếp theo vần tên.
class PlayerMultiSelect extends StatelessWidget {
  const PlayerMultiSelect({
    super.key,
    required this.players,
    required this.selected,
    required this.onChanged,
    this.balances,
  });

  /// Có thể gồm cả người đã ngưng mà vẫn đang được chọn (để còn thấy và bỏ
  /// chọn được); chip của họ ghi thêm "(ngưng)".
  final List<Player> players;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  final Map<String, int>? balances;

  @override
  Widget build(BuildContext context) {
    final list = sortedVi(players, (p) => p.name);
    final ids = {for (final p in list) p.id};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Wrap chứ không Row: chữ lớn thì bộ đếm xuống dòng thay vì tràn mép.
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: () => onChanged(ids),
              child: const Text('Chọn tất cả'),
            ),
            TextButton(
              onPressed: () => onChanged({}),
              child: const Text('Bỏ chọn'),
            ),
            _SelectedCount(selected.where(ids.contains).length, list.length),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final p in list)
              FilterChip(
                label: Text('${p.name}${p.active ? '' : ' (ngưng)'}'
                    '${balances == null ? '' : ' (${vnd(balances![p.id] ?? 0)})'}'),
                selected: selected.contains(p.id),
                onSelected: (v) {
                  final next = {...selected};
                  v ? next.add(p.id) : next.remove(p.id);
                  onChanged(next);
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// Bộ đếm "đã chọn / tổng" của [PlayerMultiSelect], luôn rộng bằng lúc chọn
/// đủ: chọn thêm người làm số có thêm chữ số (9 → 10) thì bộ đếm không bị đẩy
/// xuống dòng, kéo mọi chip bên dưới xê dịch ngay dưới ngón tay.
class _SelectedCount extends StatelessWidget {
  const _SelectedCount(this.count, this.total);
  final int count;
  final int total;

  /// Chữ số cùng bề rộng: "11" không hẹp hơn "10".
  static const _style = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);

  @override
  Widget build(BuildContext context) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [
          Visibility(
            visible: false,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Text('$total/$total', style: _style),
          ),
          Text('$count/$total', style: _style),
        ],
      );
}

/// Hiển thị ảnh base64, bấm để xem toàn màn hình.
///
/// Giải mã một lần và giữ nguyên đối tượng ảnh giữa các lần vẽ lại: trước đây
/// mỗi lần màn hình vẽ lại (có vote về, bấm tích...) là giải mã lại chuỗi
/// base64 và ảnh nháy trắng.
class Base64Image extends StatefulWidget {
  const Base64Image(this.base64, {super.key, this.height = 200, this.fit = BoxFit.cover});
  final String base64;
  final double height;
  final BoxFit fit;

  @override
  State<Base64Image> createState() => _Base64ImageState();
}

class _Base64ImageState extends State<Base64Image> {
  late MemoryImage _image;

  @override
  void initState() {
    super.initState();
    _image = MemoryImage(ImageUtil.decode(widget.base64));
  }

  @override
  void didUpdateWidget(Base64Image oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.base64 != widget.base64) {
      _image = MemoryImage(ImageUtil.decode(widget.base64));
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(),
            backgroundColor: Colors.black,
            body: Center(
              child: InteractiveViewer(child: Image(image: image, gaplessPlayback: true)),
            ),
          ),
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image(
          image: image,
          height: widget.height,
          width: double.infinity,
          fit: widget.fit,
          gaplessPlayback: true,
        ),
      ),
    );
  }
}

/// Phần cuối dòng danh sách (số tiền...). Theme cho chữ ở đây cỡ thường 14pt
/// để dễ đọc; khi bật chữ trợ năng rất lớn thì không phóng quá [maxScale] lần
/// (bằng cỡ chữ 11pt mặc định cũ ở mức AX3), kẻo số tiền chiếm hết bề ngang,
/// tên bị bẻ mỗi dòng một chữ.
class ListTrailing extends StatelessWidget {
  const ListTrailing(this.child, {super.key});
  final Widget child;

  static const maxScale = 1.8;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.withClampedTextScaling(maxScaleFactor: maxScale, child: child);
}

/// Số tiền của dòng danh sách xuống một dòng riêng dưới tên khi màn hình hẹp
/// hơn 16 chữ cỡ số tiền (iPhone thường: từ cỡ chữ trợ năng AX2; bật Phóng to
/// màn hình: từ AX1). Đứng cuối dòng lúc đó thì tên chỉ còn vài chữ mỗi dòng,
/// bẻ cả giữa từ; iOS cũng xếp chữ phụ của dòng danh sách như vậy ở cỡ chữ này.
bool stackListAmount(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 16 * MediaQuery.textScalerOf(context).scale(14);

/// Số tiền đặt dưới tên (xem [stackListAmount]): giữ cỡ chữ của số tiền cuối
/// dòng, không nhỏ theo chữ phụ.
class AmountUnderTitle extends StatelessWidget {
  const AmountUnderTitle(this.amount, {super.key});
  final Widget amount;

  @override
  Widget build(BuildContext context) => DefaultTextStyle.merge(
      style: ListTileTheme.of(context).leadingAndTrailingTextStyle, child: amount);
}

/// Số tiền có màu: dương xanh, âm đỏ.
class MoneyText extends StatelessWidget {
  const MoneyText(this.amount,
      {super.key, this.signed = false, this.style, this.warnBelow});
  final int amount;
  final bool signed;
  final TextStyle? style;
  final int? warnBelow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Color color;
    if (amount < 0) {
      color = scheme.error;
    } else if (warnBelow != null && amount < warnBelow!) {
      color = Colors.orange.shade800;
    } else {
      color = Colors.green.shade700;
    }
    return Text(
      signed ? vndSigned(amount) : vnd(amount),
      style: (style ?? const TextStyle(fontWeight: FontWeight.w600))
          .copyWith(color: color),
    );
  }
}

/// Câu hướng dẫn khi danh sách còn trống, nằm giữa chỗ trống.
///
/// Chiếm cả thân màn hình (chiều cao có hạn) thì cuộn được: chữ trợ năng rất
/// lớn trên máy nhỏ thì câu dài hơn màn hình, phần cuối nằm dưới thanh tab mà
/// không vuốt lên đọc được. Nằm trong một danh sách thì vẫn là một dòng như cũ.
class EmptyHint extends StatelessWidget {
  const EmptyHint(this.text,
      {super.key, this.icon = Icons.inbox_outlined, this.bottomGap = 0});
  final String text;
  final IconData icon;

  /// Chỗ chừa dưới đáy (nút nổi "Thêm…" ở góc dưới): câu nằm giữa phần phía
  /// trên, cuộn hết thì dòng cuối nằm trên nút, không bị nút che. Bằng lề dưới
  /// của danh sách cùng màn.
  final double bottomGap;

  @override
  Widget build(BuildContext context) {
    final hint = Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: Theme.of(context).disabledColor),
            const SizedBox(height: 12),
            Text(text,
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).hintColor)),
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (!box.hasBoundedHeight) return hint;
        final room = box.maxHeight - bottomGap;
        return SingleChildScrollView(
          padding: EdgeInsets.only(bottom: bottomGap),
          child: ConstrainedBox(
            // Câu ngắn: nằm giữa phần trên [bottomGap] như cũ, không cuộn.
            constraints: BoxConstraints(minHeight: room > 0 ? room : 0),
            child: hint,
          ),
        );
      },
    );
  }
}

/// Chọn ngày bằng ListTile.
class DateTile extends StatelessWidget {
  const DateTile({super.key, required this.date, required this.onChanged, this.label = 'Ngày'});
  final DateTime date;
  final ValueChanged<DateTime> onChanged;
  final String label;

  /// Chữ trong lịch / đồng hồ lớn nhất tới cỡ này (máy dựng, xoay ngang); xem
  /// [pickerBuilder].
  static const pickerMaxTextScale = 2.12;
  static const pickerMaxTextScaleLandscape = 1.6;

  /// `builder` cho lịch / đồng hồ chọn giờ có sẵn của Flutter (cả ở form buổi
  /// chơi).
  ///
  /// Gõ ngày giờ bằng bàn phím (nút bút chì): hộp đi theo bàn phím ngay, không
  /// nhảy khi dải "Đừng tắt app" hiện / mất (xem [FollowKeyboard]).
  ///
  /// Chữ trợ năng rất lớn (từ AX3): chữ trong hộp chỉ lớn tới x2,12. Hộp của
  /// Flutter cao cố định nên chữ lớn hơn là tràn: trên iPhone SE ngày ở đầu
  /// lịch xuống hai dòng đè lên lịch; gõ giờ sai thì dòng báo lỗi đẩy Huỷ / OK
  /// ra khỏi hộp, xuống dưới bàn phím. Xoay ngang thì tới x1,6: gõ ngày sai lúc
  /// bàn phím mở là ô ngày bị đẩy ra khỏi mép trên của hộp. Chỉ chữ trong hộp
  /// nhỏ lại, màn hình phía sau vẫn giữ cỡ chữ của người dùng.
  ///
  /// Mở hộp với `barrierDismissible: false`: chạm ra ngoài hộp do [_PickerFrame]
  /// lo (đã gõ ngày giờ thì chỉ cất bàn phím, không đóng hộp mất số vừa gõ).
  static Widget pickerBuilder(BuildContext context, Widget? picker) => _PickerFrame(
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: MediaQuery.orientationOf(context) == Orientation.landscape
              ? pickerMaxTextScaleLandscape
              : pickerMaxTextScale,
          child: FollowKeyboard(child: picker!),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.calendar_today_outlined),
      title: Text(label),
      subtitle: Text(fmtWeekday(date)),
      onTap: () async {
        final picked = await showDatePicker(
          context: context,
          initialDate: date,
          firstDate: DateTime(2020),
          lastDate: DateTime(2100),
          // Chạm ra ngoài hộp: xem [_PickerFrame].
          barrierDismissible: false,
          builder: pickerBuilder,
        );
        if (picked != null) {
          onChanged(DateTime(picked.year, picked.month, picked.day, date.hour, date.minute));
        }
      },
    );
  }
}

/// Khung quanh lịch / đồng hồ có sẵn của Flutter ([DateTile.pickerBuilder]): lo
/// việc chạm ra ngoài hộp thay lớp tối (hộp mở với `barrierDismissible: false`).
///
/// Lớp tối mặc định đóng hộp mỗi khi chạm: đang gõ ngày giờ bằng bàn phím (bàn
/// phím số của đồng hồ không có phím Xong) mà chạm ra ngoài để cất bàn phím là
/// mất luôn hộp cùng số vừa gõ. Ở đây chưa gõ gì thì chạm ra ngoài vẫn đóng hộp
/// như mọi bảng chọn; đã gõ thì chạm ra ngoài chỉ cất bàn phím (ô nhập tự cất),
/// như các hộp có ô nhập khác của app; muốn bỏ thì bấm Huỷ.
class _PickerFrame extends StatefulWidget {
  const _PickerFrame({required this.child});
  final Widget child;

  @override
  State<_PickerFrame> createState() => _PickerFrameState();
}

class _PickerFrameState extends State<_PickerFrame> {
  /// Đã có lúc gõ ngày giờ bằng bàn phím (một ô nhập trong hộp từng được chọn).
  bool _typed = false;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          // Phần ngoài hộp: hộp chỉ nhận chạm trong khung của chính nó.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: () {
              // Hộp đang đóng (vừa bấm OK / Huỷ, hay chạm hai lần liền) thì thôi:
              // đóng thêm lần nữa là đóng luôn màn phía sau, mất form đang nhập.
              final route = ModalRoute.of(context);
              if (_typed || route == null || !route.isCurrent) return;
              Navigator.of(context).pop();
            },
          ),
          Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (focused) {
              if (focused) _typed = true;
            },
            child: widget.child,
          ),
        ],
      );
}

/// Phần cuối của một vùng cuộn mà chiều cao đổi theo thao tác của người dùng
/// (bản xem trước, khối chọn người…). Dùng ở màn Chia sẻ và form chi phí.
///
/// Phần này ngắn đi lúc đang cuộn sâu thì chỗ đang cuộn vượt quá cuối mới: iOS
/// kéo cả danh sách về ngay trong lần vẽ đó, mọi thứ phía trên (cả mục vừa
/// chạm) trượt xuống dưới ngón tay, chạm tiếp là trúng mục khác. Cuộn bù sau
/// đó (jumpTo) không cứu được: lúc ấy đã hết chỗ để cuộn. Nên phần này không
/// ngắn đi ngay trong lần dựng đó: phần vừa mất thành chỗ trống ở cuối, chỉ
/// giữ vừa đủ cho chỗ đang cuộn. Không cần giữ thì bỏ ngay; còn cần thì bỏ khi
/// người dùng cuộn lên tới phần có nội dung (bỏ lúc đó không xê dịch gì).
class KeepScrollExtent extends StatefulWidget {
  const KeepScrollExtent({super.key, required this.child});
  final Widget child;

  @override
  State<KeepScrollExtent> createState() => _KeepScrollExtentState();
}

class _KeepScrollExtentState extends State<KeepScrollExtent> {
  final _content = GlobalKey();

  /// Chiều cao tối thiểu khi dựng: chiều cao lần vẽ trước, để thao tác kế tiếp
  /// không làm phần này ngắn đi ngay (phần ngắn đi thành chỗ trống).
  double _min = 0;

  ScrollPosition? _position;
  bool _scheduled = false;

  /// Vừa dựng lại (nội dung có thể đã đổi): được bớt chỗ trống thừa.
  bool _rebuilt = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.removeListener(_schedule);
      _position = position?..addListener(_schedule);
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_schedule);
    super.dispose();
  }

  /// Kiểm sau khi vẽ xong khung hình (lúc đang dựng / xếp chỗ thì không được
  /// gọi setState).
  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _check();
    });
  }

  void _check() {
    final trim = _rebuilt;
    _rebuilt = false;
    final box = context.findRenderObject();
    final content = _content.currentContext?.findRenderObject();
    if (box is! RenderBox || content is! RenderBox || !box.hasSize || !content.hasSize) return;
    final height = content.size.height;
    final blank = box.size.height - height;
    if (blank < 0.5) {
      // Không có chỗ trống: chỉ nhớ chiều cao cho lần dựng sau (không cần vẽ lại).
      _min = height;
      return;
    }
    // Chỗ trống cần giữ để chỗ đang cuộn không vượt cuối danh sách. [end]: chỗ
    // cuộn tới cuối khi bỏ hết chỗ trống; âm khi nội dung còn lại ngắn hơn
    // khung nhìn (cuộn được tới 0), lúc đó cần giữ nhiều hơn chỗ đang cuộn.
    var keep = 0.0;
    final position = _position;
    if (position != null && position.hasPixels && position.hasContentDimensions) {
      final end = position.maxScrollExtent - blank;
      final last = end < position.minScrollExtent ? position.minScrollExtent : end;
      if (position.pixels > last) keep = position.pixels - end;
    }
    final double min;
    if (keep <= 0) {
      min = height;
    } else if (trim) {
      // Chỉ bớt ngay sau lần đổi nội dung: lúc người dùng đang cuộn thì cuối
      // danh sách không chạy theo ngón tay. Dư 1 điểm: cuối danh sách tính ra
      // lệch số lẻ dưới chỗ đang cuộn là iOS lại kéo về.
      min = height + keep + 1;
    } else {
      return;
    }
    // Chỉ dựng lại khi chỗ trống bớt đi thật sự: so sánh số lẻ dễ lệch, dựng
    // lại mãi với cùng một chiều cao.
    if (min < box.size.height - 0.5) setState(() => _min = min);
  }

  @override
  Widget build(BuildContext context) {
    _rebuilt = true;
    _schedule();
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: _min),
      // Nội dung nằm trên cùng, chỗ trống (nếu có) ở dưới.
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [KeyedSubtree(key: _content, child: widget.child)],
      ),
    );
  }
}

/// Như [KeepScrollExtent], cho lúc KHUNG NHÌN của vùng cuộn cao lên: bàn phím
/// cất trong lúc form đang cuộn sát cuối (đang gõ ô cuối, như Ghi chú). Chạm
/// một mục phía trên (chip người, nút ảnh…) là cất bàn phím, khung nhìn cao thêm
/// đúng bằng bàn phím mà phía dưới hết nội dung: iOS kéo cả form xuống 260-336pt
/// ngay dưới ngón tay, chạm tiếp đúng chỗ cũ là trúng mục khác (tick nhầm người
/// chịu tiền, mở nhầm lịch Hạn vote).
///
/// Bọc ngoài vùng cuộn dọc (SingleChildScrollView) và đặt [end] ở cuối nội dung
/// của nó. Khung nhìn cao lên lúc đang cuộn sát cuối thì ngay trong lần xếp chỗ
/// đó [end] cao thêm vừa đủ cho chỗ đang cuộn (bàn phím cất dần qua nhiều khung
/// hình: cộng dồn từng khung): phần vừa lộ ra là chỗ trống, nội dung đứng yên.
/// Cuộn bù sau đó (jumpTo) thì muộn, form đã bị kéo về. Khung nhìn thấp lại
/// (bàn phím bật) thì bớt dần; người dùng cuộn lên tới phần có nội dung thì bỏ
/// hẳn (bỏ lúc đó không xê dịch gì). Không cuộn sát cuối thì không thêm gì.
///
/// Đo khung nhìn bằng LayoutBuilder: Scaffold đã bỏ phần bàn phím khỏi
/// MediaQuery của thân màn hình. Không dùng ScrollController (chạm thanh trạng
/// thái để cuộn lên đầu của iPhone vẫn chạy).
class KeepScrollExtentOnGrow extends StatefulWidget {
  const KeepScrollExtentOnGrow({super.key, required this.child});

  /// Vùng cuộn dọc có [end] ở cuối nội dung.
  final Widget child;

  /// Chỗ trống giữ chỗ, đặt ở cuối nội dung của vùng cuộn [child]: sau
  /// [KeepScrollExtent] nếu có (mỗi bên chỉ bớt chỗ trống của mình).
  static const Widget end = _GrowSpace();

  @override
  State<KeepScrollExtentOnGrow> createState() => _KeepScrollExtentOnGrowState();
}

class _KeepScrollExtentOnGrowState extends State<KeepScrollExtentOnGrow> {
  ScrollPosition? _position;

  /// Chiều cao khung nhìn lần xếp chỗ trước.
  double? _extent;

  /// Chỗ trống đang giữ ở cuối nội dung.
  double _space = 0;

  /// Chỗ trống của lần xếp chỗ trước: vùng cuộn đã tính nó vào cuối nội dung
  /// (khác [_space] khi vừa bỏ chỗ trống mà chưa xếp chỗ lại).
  double _laidOut = 0;
  bool _scheduled = false;

  /// [end] báo vùng cuộn nó nằm trong.
  void _attach(ScrollPosition? position) {
    if (position == _position) return;
    _position?.removeListener(_schedule);
    _position = position?..addListener(_schedule);
  }

  @override
  void dispose() {
    _position?.removeListener(_schedule);
    super.dispose();
  }

  /// Chỗ cuộn tới cuối phần có nội dung (bỏ chỗ trống) khi khung nhìn cao thêm
  /// [grow]; âm khi nội dung ngắn hơn khung nhìn. null: vùng cuộn chưa cuộn
  /// được (nội dung ngắn hơn khung nhìn, chỗ đang cuộn là đầu: không cần giữ).
  double? _end(ScrollPosition p, double grow) {
    if (!p.hasPixels || !p.hasContentDimensions || !p.hasViewportDimension) return null;
    if (p.maxScrollExtent <= p.minScrollExtent) return null;
    return p.maxScrollExtent - _laidOut - grow;
  }

  /// Chạy lúc xếp chỗ, trước khi vùng cuộn xếp nội dung: chiều cao khung nhìn
  /// đổi thì tính lại chỗ trống cần giữ cho chỗ đang cuộn.
  void _fit(double extent) {
    final old = _extent;
    _extent = extent;
    final p = _position;
    if (old == null || p == null || (extent - old).abs() < 0.01) return;
    final end = _end(p, extent - old);
    if (end == null) {
      _space = 0;
      return;
    }
    final last = end < p.minScrollExtent ? p.minScrollExtent : end;
    if (p.pixels <= last + 0.5) {
      _space = 0;
    } else if (extent < old) {
      // Khung nhìn thấp lại (bàn phím đang bật): chỉ bớt chỗ trống, cuối vùng
      // cuộn không được xa hơn lần trước, không dư điểm nào. Bàn phím bật qua
      // từng khung hình và mỗi khung Flutter lại cuộn cho thấy ô đang gõ (Ghi
      // chú muốn chừa 120pt dưới con trỏ, nhiều hơn phần còn lại của form):
      // cuối mà dư 1 điểm mỗi khung thì form bị cuộn thêm 1 điểm mỗi khung,
      // mỗi lần chạm lại Ghi chú gõ tiếp là ô trôi lên cao thêm, dải trống dưới
      // ô và chỗ trống sau khi cất bàn phím lớn dần.
      final cap = _laidOut - (old - extent);
      _space = cap <= 0 ? 0 : (p.pixels - end).clamp(0.0, cap);
    } else {
      // Khung nhìn cao lên (bàn phím cất): dư 1 điểm như [KeepScrollExtent],
      // cuối tính ra lệch số lẻ dưới chỗ đang cuộn là bị kéo về.
      _space = p.pixels - end + 1;
    }
  }

  /// Người dùng cuộn: về tới phần có nội dung thì bỏ chỗ trống (kiểm sau khi vẽ
  /// xong khung hình, lúc đó mới được gọi setState). Đang cuộn trong chỗ trống
  /// thì giữ nguyên, cuối vùng cuộn không chạy theo ngón tay.
  void _schedule() {
    if (_space == 0 || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final p = _position;
      if (!mounted || _space == 0 || p == null) return;
      final end = _end(p, 0);
      final last = end == null || end < p.minScrollExtent ? p.minScrollExtent : end;
      if (p.pixels <= last + 0.5) setState(() => _space = 0);
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.hasBoundedHeight) _fit(constraints.maxHeight);
          _laidOut = _space;
          return _GrowSpaceScope(state: this, space: _space, child: widget.child);
        },
      );
}

class _GrowSpaceScope extends InheritedWidget {
  const _GrowSpaceScope({required this.state, required this.space, required super.child});
  final _KeepScrollExtentOnGrowState state;
  final double space;

  @override
  bool updateShouldNotify(_GrowSpaceScope old) => old.space != space || old.state != state;
}

/// [KeepScrollExtentOnGrow.end]: dựng lại ngay trong lần xếp chỗ của
/// LayoutBuilder (cùng lần vùng cuộn xếp nội dung), cao bằng chỗ trống cần giữ.
class _GrowSpace extends StatefulWidget {
  const _GrowSpace();

  @override
  State<_GrowSpace> createState() => _GrowSpaceState();
}

class _GrowSpaceState extends State<_GrowSpace> {
  _KeepScrollExtentOnGrowState? _owner;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = context.dependOnInheritedWidgetOfExactType<_GrowSpaceScope>()?.state;
    if (owner != _owner) {
      _owner?._attach(null);
      _owner = owner;
    }
    owner?._attach(Scrollable.maybeOf(context)?.position);
  }

  @override
  void dispose() {
    _owner?._attach(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
      height: context.dependOnInheritedWidgetOfExactType<_GrowSpaceScope>()?.space ?? 0);
}

/// Nhãn của nút nổi có chữ (`FloatingActionButton.extended`: "Tạo buổi / vote",
/// "Thêm loại nước"…). [context] là của màn hình, ở ngoài Scaffold của màn
/// (trong ô nút nổi, Scaffold đã bỏ lề an toàn hai bên khỏi MediaQuery).
///
/// Nút nổi rộng theo nhãn viết trên một dòng và luôn cách mép phải 16pt: chữ
/// trợ năng rất lớn (AX5) trên máy hẹp thì nút rộng hơn màn hình, mép trái lòi
/// ra ngoài, mất chữ đầu ("Thêm loại nước" chỉ còn "hêm loại nước"). Nên nhãn
/// chỉ được rộng bằng phần màn hình còn lại (lề 16pt cả hai bên như mép phải,
/// trừ biểu tượng và lề trong của nút): vừa thì nút y như cũ; không vừa thì chữ
/// thu nhỏ vừa đủ, nút vẫn cao 56pt (AX5 trên iPhone SE: nhỏ đi không quá chừng
/// 20%, vẫn to hơn cỡ AX3). Không cho xuống 2 dòng: nút cao gấp đôi thì che dòng
/// cuối danh sách (lề dưới các danh sách chỉ chừa cho nút cao 56pt).
Widget fabLabel(BuildContext context, String text) {
  final fab = Theme.of(context).floatingActionButtonTheme;
  final insets = MediaQuery.paddingOf(context);
  // Phần của nút ngoài nhãn (mặc định Material 3 của nút có biểu tượng): lề
  // trong 16pt, biểu tượng 24pt, khoảng cách 8pt, lề trong 20pt.
  final chrome =
      (fab.extendedPadding ?? const EdgeInsetsDirectional.only(start: 16, end: 20)).horizontal +
          (fab.iconSize ?? 24) +
          (fab.extendedIconLabelSpacing ?? 8);
  final room = MediaQuery.widthOf(context) -
      2 * kFloatingActionButtonMargin -
      insets.left -
      insets.right -
      chrome;
  return ConstrainedBox(
    constraints: BoxConstraints(maxWidth: room > 0 ? room : 0),
    child: FittedBox(fit: BoxFit.scaleDown, child: Text(text)),
  );
}
