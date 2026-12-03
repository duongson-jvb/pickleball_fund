import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'common.dart' show savingSlowly;

/// Những lần lưu đã chờ quá 8 giây mà còn chưa vào được bộ nhớ máy (mạng yếu:
/// hàng đợi lưu còn đang đọc máy chủ). Tắt app lúc này là mất lần lưu đó, nên
/// mỗi lần như vậy được dặn "Đừng tắt app" ở dải dưới cùng màn hình
/// ([SlowSaveBar]) tới đúng lúc nó vào máy (hay hỏng).
///
/// Cách dùng: lấy `SlowSaves.of(context)` TRƯỚC khi chờ (như ScaffoldMessenger:
/// lúc lần lưu chậm thì màn hình có khi đã đóng), `final note = saves.begin()`
/// khi quá 8 giây (`onSlow` của `waitForQueuedWrite`), đổi chữ ngay tại chỗ bằng
/// `note.text = …`, và `note.end()` ở MỌI đường ra (vào máy, máy chủ nhận, lỗi):
/// đặt trong `finally`. Gọi `end` nhiều lần cũng được.
class SlowSaves extends ChangeNotifier {
  SlowSaves._();

  /// Dùng khi không có [SlowSaveBar] phía trên (màn hình dựng riêng): ghi nhận
  /// rồi bỏ, không hiện ở đâu.
  static final _nowhere = SlowSaves._();

  /// Các lần lưu chậm đang chờ, theo thứ tự bắt đầu.
  final _live = <SlowSave>[];
  bool _disposed = false;
  bool _notifyLater = false;

  /// Sổ của [SlowSaveBar] gần nhất phía trên [context].
  static SlowSaves of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_SlowSavesScope>()?.saves ?? _nowhere;

  /// Một lần lưu vừa quá hạn chờ mà còn chưa vào máy: dải dưới cùng hiện
  /// [text] (lần lưu chậm mới nhất được hiện) tới khi gọi [SlowSave.end].
  SlowSave begin([String text = savingSlowly]) {
    final save = SlowSave._(this, text);
    if (!_disposed && !identical(this, _nowhere)) {
      _live.add(save);
      _notify();
    }
    return save;
  }

  /// Chữ đang hiện ở dải dưới cùng (của lần lưu chậm mới nhất); null: không
  /// còn lần lưu chậm nào, không có dải.
  String? get text => _live.isEmpty ? null : _live.last.text;

  void _changed(SlowSave save) {
    if (_live.contains(save)) _notify();
  }

  void _end(SlowSave save) {
    if (_live.remove(save)) _notify();
  }

  /// Báo cho dải vẽ lại. Lúc khung hình đang dựng (vd. từ `dispose` của một
  /// màn) thì chưa được dựng lại dải: báo sau khi khung hình đó vẽ xong.
  void _notify() {
    if (_disposed) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      notifyListeners();
      return;
    }
    if (_notifyLater) return;
    _notifyLater = true;
    scheduler.addPostFrameCallback((_) {
      _notifyLater = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _live.clear();
    super.dispose();
  }
}

/// Một lần lưu chậm (xem [SlowSaves.begin]).
class SlowSave {
  SlowSave._(this._saves, this._text);
  final SlowSaves _saves;
  String _text;
  bool _ended = false;

  String get text => _text;

  /// Đổi chữ ngay tại chỗ (vd. ghi rõ lưu cái gì khi người dùng đã rời màn):
  /// không tắt rồi hiện lại, không có lúc nào dải trống hay hai câu chồng nhau.
  set text(String value) {
    if (_ended || value == _text) return;
    _text = value;
    _saves._changed(this);
  }

  /// Đã kết thúc (vào máy, máy chủ nhận hay hỏng).
  bool get ended => _ended;

  /// Lần lưu đã có kết quả: bỏ khỏi dải. Gọi lại không sao.
  void end() {
    if (_ended) return;
    _ended = true;
    _saves._end(this);
  }
}

class _SlowSavesScope extends InheritedWidget {
  const _SlowSavesScope({required this.saves, required super.child});
  final SlowSaves saves;

  @override
  bool updateShouldNotify(_SlowSavesScope old) => !identical(old.saves, saves);
}

/// Dải "Mạng yếu, đang lưu vào máy… Đừng tắt app." ở dưới cùng màn hình, NGOÀI
/// mọi màn: dùng làm `MaterialApp.builder` (xem [builder]), nằm dưới Navigator.
///
/// Trước đây lời dặn là một thanh báo (SnackBar) hiện cả ngày: nó nằm đè lên
/// phần dưới thân màn hình, đúng chỗ Flutter cuộn ô đang gõ tới (gõ số tiền,
/// ghi chú mà không thấy chữ mình gõ), và đẩy nút nổi của các tab đè lên dòng
/// cuối danh sách (chạm số dư người cuối lại mở "Thêm người chơi"). Ở đây dải là
/// một phần của bố cục: phần dành cho các màn kết thúc ngay trên dải, nên mọi
/// thứ (thân màn, hàng nút ghim, nút nổi, thanh tab, thanh báo, bảng, hộp thoại)
/// đều xếp phía trên nó, không gì bị che.
///
/// Phần dành cho các màn nhận MediaQuery tính theo đúng chiều cao của nó: bàn
/// phím đang mở thì dải nằm SAU bàn phím, phần nhìn thấy của màn y như khi
/// không có dải (ô đang gõ không nhảy, hàng nút ghim vẫn sát bàn phím); bàn phím
/// cất thì dải nằm ngay trên thanh Home. Không có lần lưu chậm nào thì
/// MediaQuery giữ nguyên, các màn không xê dịch chút nào. Navigator (và mọi màn
/// đang mở, chữ đang gõ) không bị dựng lại khi dải hiện / mất.
class SlowSaveBar extends StatefulWidget {
  const SlowSaveBar({super.key, required this.child});

  /// Navigator của app (con của `MaterialApp.builder`).
  final Widget child;

  /// Dùng làm `MaterialApp.builder`.
  static Widget builder(BuildContext context, Widget? child) =>
      SlowSaveBar(child: child ?? const SizedBox.shrink());

  /// MediaQuery cho phần dành cho các màn khi phần đó chỉ cao [height] (dải
  /// chiếm phần còn lại ở dưới). Gốc toạ độ vẫn là góc màn hình.
  @visibleForTesting
  static MediaQueryData forChild(MediaQueryData media, double height) {
    final cut = media.size.height - height;
    if (cut <= 0) return media;
    double less(double v) => math.max(0, v - cut);
    return media.copyWith(
      size: Size(media.size.width, height),
      // Bàn phím phủ phần dưới màn hình: trừ phần nằm trên dải (nằm sau bàn
      // phím) thì còn lại bao nhiêu trong phần của các màn.
      viewInsets: media.viewInsets.copyWith(bottom: less(media.viewInsets.bottom)),
      // Vùng thanh Home nằm trong dải: các màn không phải chừa nữa.
      padding: media.padding.copyWith(bottom: less(media.padding.bottom)),
      viewPadding: media.viewPadding.copyWith(bottom: less(media.viewPadding.bottom)),
      systemGestureInsets:
          media.systemGestureInsets.copyWith(bottom: less(media.systemGestureInsets.bottom)),
    );
  }

  @override
  State<SlowSaveBar> createState() => _SlowSaveBarState();
}

class _SlowSaveBarState extends State<SlowSaveBar> {
  final _saves = SlowSaves._();

  @override
  void initState() {
    super.initState();
    _saves.addListener(_changed);
  }

  @override
  void dispose() {
    _saves.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final text = _saves.text;
    // Luôn cùng một cây (cột: phần của các màn + dải hay chỗ trống): dải hiện /
    // mất không dựng lại Navigator.
    return _SlowSavesScope(
      saves: _saves,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => MediaQuery(
                data: SlowSaveBar.forChild(media, box.maxHeight),
                child: widget.child,
              ),
            ),
          ),
          if (text == null) const SizedBox.shrink() else SlowSaveStrip(text),
        ],
      ),
    );
  }
}

/// Dải dặn đừng tắt app của [SlowSaveBar] (chỉ có khi còn lần lưu chậm). Không
/// tắt được bằng tay: tự mất khi lần lưu vào máy.
class SlowSaveStrip extends StatelessWidget {
  const SlowSaveStrip(this.text, {super.key});
  final String text;

  /// Chữ trợ năng rất lớn thì dải không phóng quá cỡ này, kẻo chiếm nửa màn.
  static const maxTextScale = 1.3;

  static const _background = Color(0xFFFFF1C7);
  static const _edge = Color(0xFFE0A100);
  static const _icon = Color(0xFFB45309);
  static const _ink = Color(0xFF3E2A00);

  @override
  Widget build(BuildContext context) {
    // MediaQuery thật của màn hình (dải nằm ngoài phần của các màn). Chừa vùng
    // thanh Home theo viewPadding (không đổi), không theo padding: lúc bàn phím
    // đang trượt lên / xuống, iOS báo padding dưới đáy = thanh Home − bàn phím
    // (34pt → 0 trong 34pt đầu / cuối đường trượt). Dải cao thấp theo đó thì
    // phần của các màn dài ra rồi ngắn lại giữa chừng: nút ghim dưới đáy ("Lưu
    // & trừ quỹ") tụt xuống gần 30pt rồi mới lên theo bàn phím (hộp thoại nửa
    // chừng đó), cất bàn phím thì nút lún xuống rồi nảy lên. Bàn phím mở thì dải
    // vẫn nằm trọn sau bàn phím.
    final padding = MediaQuery.viewPaddingOf(context);
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: _ink,
          fontWeight: FontWeight.w500,
        );
    return Material(
      color: _background,
      shape: const Border(top: BorderSide(color: _edge)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            16 + padding.left, 8, 16 + padding.right, 8 + padding.bottom),
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: maxTextScale,
          // VoiceOver đọc ngay khi lời dặn hiện ra hay đổi chữ.
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Row(
              children: [
                const ExcludeSemantics(
                  child: Icon(Icons.warning_amber_rounded, size: 20, color: _icon),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: style),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
