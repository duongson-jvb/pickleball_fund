import 'package:flutter/material.dart';

/// Hành động dùng chung cho cả app (truyền vào `MaterialApp.actions`).
///
/// Trên iPhone/Android, Flutter cố ý KHÔNG cất bàn phím khi chạm ra ngoài ô
/// nhập (chỉ web và máy tính mới cất): người dùng không có cách nào tắt bàn
/// phím, nhất là bàn phím số không có phím Xong. Ở đây ghi đè hành động "chạm
/// ra ngoài ô nhập": chạm vào bất cứ đâu ngoài ô đang nhập - nút, ô chọn,
/// khoảng trống, bắt đầu cuộn - là cất bàn phím.
///
/// Chạm sang một ô nhập khác, vào danh sách gợi ý hay menu chép/dán thì không
/// tính là "ra ngoài" (mọi ô nhập chung một nhóm `TextFieldTapRegion`), nên ô
/// mới nhận con trỏ luôn, bàn phím không bị cất rồi mở lại.
Map<Type, Action<Intent>> appActions() => <Type, Action<Intent>>{
      ...WidgetsApp.defaultActions,
      EditableTextTapOutsideIntent: CallbackAction<EditableTextTapOutsideIntent>(
        onInvoke: (intent) {
          intent.focusNode.unfocus();
          return null;
        },
      ),
    };

/// Bọc hộp thoại có ô nhập (dùng trong `builder` của showDialog): tự chừa chỗ
/// cho bàn phím ngay trong khung hình bàn phím đổi cỡ, và phím Tiếp đi lần lượt
/// từng ô theo thứ tự trong hộp thoại.
///
/// Mặc định hộp thoại co lại theo bàn phím bằng hiệu ứng 100ms, chậm hơn lần
/// Flutter cuộn tới ô đang gõ (chạy ngay sau khung hình đầu), nên ô cuối của
/// hộp thoại cuộn được vẫn bị khuất dưới hàng nút Huỷ / Lưu.
///
/// Phím Tiếp mặc định chọn chỗ "kế tiếp" theo toạ độ trên màn hình: ô sau còn
/// khuất dưới bàn phím (chữ lớn, máy nhỏ) thì nút Huỷ của hàng nút ghim dưới
/// vùng cuộn lại nằm "trước" nó, con trỏ nhảy vào nút, bàn phím cụp. Theo thứ
/// tự dựng thì mọi ô đứng trước hàng nút.
Widget keyboardAwareDialog(BuildContext context, Widget dialog) => MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: FocusTraversalGroup(policy: WidgetOrderTraversalPolicy(), child: dialog),
      ),
    );

/// Câu báo lỗi lưu ở cuối hộp thoại (thông báo dưới đáy màn hình bị lớp tối
/// của hộp thoại che mất).
///
/// Vừa hiện là tự cuộn vào tầm nhìn: chữ lớn thì nội dung hộp thoại dài hơn
/// khung, câu báo nằm khuất dưới hàng nút, trông như bấm Lưu mà không có gì
/// xảy ra.
class DialogError extends StatefulWidget {
  const DialogError(this.text, {super.key});
  final String text;

  @override
  State<DialogError> createState() => _DialogErrorState();
}

class _DialogErrorState extends State<DialogError> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(DialogError oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _reveal();
  }

  void _reveal() {
    // Chờ khung hình này dựng xong (câu báo đã có chỗ, có cỡ) rồi mới cuộn.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        // Cuộn vừa đủ thấy trọn câu báo ở mép dưới, giữ lại phía trên càng
        // nhiều ô càng tốt.
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(widget.text, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      );
}

/// Hộp nhập liệu co theo bàn phím ngay trong cùng khung hình.
///
/// Hộp Material tự co theo bàn phím nhưng trễ 100ms: bước cuộn cho thấy ô
/// (của Flutter lẫn [ErrorInView]) tính theo hộp còn cao, hộp co nốt sau đó
/// là ô / dòng lỗi lại khuất sau hàng nút. Ở đây tự chừa chỗ bàn phím ngay, hộp
/// bên trong không thấy bàn phím nên không co trễ nữa. iPhone đã đẩy bàn phím
/// lên dần theo từng khung hình nên hộp vẫn di chuyển mượt.
class FollowKeyboard extends StatelessWidget {
  const FollowKeyboard({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: MediaQuery.removeViewInsets(context: context, removeBottom: true, child: child),
      );
}

/// Giữ trọn ô đang nhập cùng dòng báo lỗi bên dưới trong phần nhìn thấy của hộp.
///
/// Flutter chỉ cuộn cho thấy con trỏ (chừa 20pt). Máy nhỏ, chữ lớn, bàn phím
/// bật: gõ sai mã thì ô được xoá mà dòng "Sai mã bảo mật" nằm khuất sau hàng
/// nút, chỉ thấy ô trống không biết vì sao. Cuộn thêm khi lỗi hiện (đổi
/// [error]), khi ô nhận con trỏ, khi bàn phím bật lại (bấm Xong là bàn phím
/// cất trong lúc chờ mạng) và khi ô đang gõ cao lên hay thấp đi (sửa đúng thì
/// dòng báo lỗi một dòng đổi lại thành dòng hướng dẫn hai dòng, dòng thứ hai
/// khuất sau nút ghim; ô tự báo lỗi qua Form nên [error] không đổi).
class ErrorInView extends StatefulWidget {
  const ErrorInView({
    super.key,
    required this.focusNode,
    required this.error,
    this.always = false,
    required this.child,
  });
  final FocusNode focusNode;

  /// Lỗi đang hiện dưới ô (null = chưa có). Đổi giá trị là cuộn lại cho thấy.
  final Object? error;

  /// Giữ trọn ô cả khi chưa có lỗi: dòng gợi ý dưới ô (vd. "Ví dụ: 50k, 1tr")
  /// cũng phải đọc được trong lúc gõ.
  final bool always;
  final Widget child;

  @override
  State<ErrorInView> createState() => _ErrorInViewState();
}

class _ErrorInViewState extends State<ErrorInView> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.focusNode.addListener(_reveal);
  }

  @override
  void didUpdateWidget(ErrorInView old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_reveal);
      widget.focusNode.addListener(_reveal);
    }
    if (old.error != widget.error) _reveal();
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_reveal);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Bàn phím bật / cất.
  @override
  void didChangeMetrics() => _reveal();

  void _reveal() {
    // Đợi khung hình vẽ xong: lúc đó dòng lỗi mới có chỗ, hộp đã co theo bàn phím.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || (widget.error == null && !widget.always) || !widget.focusNode.hasFocus) {
        return;
      }
      // Thấy cả dòng lỗi; ô cao hơn phần nhìn thấy thì ưu tiên đầu ô (chỗ đang gõ).
      Scrollable.ensureVisible(context,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      Scrollable.ensureVisible(context,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    });
  }

  /// Ô vừa đổi chiều cao (lúc xếp chỗ): cuộn lại sau khi vẽ xong, khi ô đã ở
  /// chỗ mới. Gõ mà chiều cao không đổi thì không cuộn gì (không giật).
  bool _resized(SizeChangedLayoutNotification _) {
    _reveal();
    return true;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<SizeChangedLayoutNotification>(
        onNotification: _resized,
        child: SizeChangedLayoutNotifier(child: widget.child),
      );
}
