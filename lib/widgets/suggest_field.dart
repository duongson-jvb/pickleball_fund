import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../utils/text.dart';

/// Ô nhập có danh sách gợi ý: chọn từ danh sách hoặc gõ tự do.
///
/// Khác `Autocomplete` mặc định của Flutter:
/// - Chạm một mục là đóng danh sách và cất bàn phím, kể cả mục ĐANG chọn
///   (Flutter bỏ qua khi chọn lại đúng mục đang chọn, danh sách cứ mở, người
///   dùng phải chọn một người khác mới tắt được).
/// - Chạm ra ngoài cũng đóng (ô mất con trỏ, xem `appActions`).
/// - Vừa chạm vào ô (chưa gõ gì) thì hiện CẢ danh sách để chọn / đổi người,
///   cuộn sẵn tới tên đang có trong ô; gõ thì lọc theo chữ đang gõ.
/// - Danh sách xếp theo vần, lọc không phân biệt dấu: bàn phím Telex gõ dấu ở
///   cuối âm tiết nên lúc đang gõ "Binh" chữ còn chưa dấu, vẫn phải ra "Bình".
/// - Danh sách không bao giờ chui xuống dưới bàn phím: mở về phía còn nhiều
///   chỗ (chữ rất lớn, ô ở giữa màn hình thì mở lên trên), không đè lên ô.
///   Mở xuống thì dừng ở đáy vùng cuộn chứa ô, không đè lên nút ghim dưới đáy
///   form (chạm nút "Lưu" là trúng một tên, lưu nhầm người tạo).
/// - Danh sách luôn cao ít nhất trọn một dòng tên, cả ở chữ trợ năng rất lớn
///   khi form đã kéo cho ô lên gần đầu màn hình: phía nhiều chỗ không đủ một
///   dòng thì mở về phía kia; cả hai phía đều không đủ thì cuộn form vừa đủ
///   cho một phía. Chỉ khi màn hình không có chỗ nào vừa thì mới đè lên thanh
///   trên / hàng nút, đè ít nhất có thể.
/// - Dùng thẳng [controller] của màn hình, không đồng bộ qua listener.
class SuggestField extends StatefulWidget {
  const SuggestField({
    super.key,
    required this.controller,
    required this.options,
    required this.decoration,
    this.validator,
    this.textCapitalization = TextCapitalization.none,
    this.textInputAction,
  });

  final TextEditingController controller;
  final List<String> options;
  final InputDecoration decoration;
  final FormFieldValidator<String>? validator;
  final TextCapitalization textCapitalization;
  final TextInputAction? textInputAction;

  @override
  State<SuggestField> createState() => _SuggestFieldState();
}

class _SuggestFieldState extends State<SuggestField> with WidgetsBindingObserver {
  static const _maxListHeight = 240.0;

  /// Khoảng chừa giữa danh sách và mép vùng trống (bàn phím, thanh tiêu đề).
  /// Chỉ thiếu khoảng này mà vẫn trọn một dòng thì danh sách sát mép.
  static const _gap = 8.0;

  /// Sai số đo (điểm) bỏ qua khi so chỗ trống.
  static const _slack = 0.5;

  final _focus = FocusNode();
  final _fieldKey = GlobalKey();

  /// Chữ trong ô lúc vừa nhận con trỏ: còn y nguyên nghĩa là chưa gõ gì.
  String? _textAtFocus;

  late List<String> _sorted;

  /// Vùng cuộn dọc gần nhất chứa ô (null: không có).
  ScrollableState? _scrollable;

  /// Lớp phủ chứa danh sách: RawAutocomplete tính chỗ trống theo MediaQuery
  /// của lớp phủ (có bàn phím, thanh trạng thái), ở đây đọc đúng chỗ đó.
  OverlayState? _overlay;

  /// Chiều cao một dòng tên ở cỡ chữ đang dùng (xem [_rowHeight]).
  double _row = kMinInteractiveDimension;

  /// Hướng mở / chiều cao danh sách tính ở lần xếp chỗ gần nhất.
  _Placement? _placement;

  /// Chỗ cuộn của form lúc tính [_placement]: form cuộn sau đó thì số đo cũ.
  double? _placedAt;

  /// Số lần màn hình đổi cỡ (bàn phím trượt từng khung hình), và số đã thấy ở
  /// lần hỏi trước: không đổi qua một khung hình là bàn phím đã đứng yên.
  int _metrics = 0;
  int _metricsSeen = -1;
  bool _adjustScheduled = false;
  bool _adjusting = false;

  /// Số lần liền hỏi lại ở khung hình sau mà danh sách không xếp chỗ lại: chặn
  /// trên để không bao giờ xin vẽ khung hình mãi (tốn pin).
  int _idleChecks = 0;

  @override
  void initState() {
    super.initState();
    _sorted = sortedVi(widget.options, (o) => o);
    WidgetsBinding.instance.addObserver(this);
    // Đăng ký trước RawAutocomplete (widget con) nên chạy trước lúc nó mở gợi ý.
    _focus.addListener(() {
      if (!_focus.hasFocus) return;
      _textAtFocus = widget.controller.text;
      // Dựng lại cho [_scrollable], [_overlay], [_row] mới nhất trước khi
      // danh sách mở.
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(SuggestField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameList(oldWidget.options, widget.options)) {
      _sorted = sortedVi(widget.options, (o) => o);
    }
  }

  static bool _sameList(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void didChangeMetrics() {
    _metrics++;
    // Bàn phím trượt lên SAU khi danh sách đã mở (chạm thẳng vào ô lúc bàn
    // phím đang cất): dựng lại để danh sách co lên trên bàn phím.
    if (_focus.hasFocus && mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    super.dispose();
  }

  static RenderBox? _boxOf(BuildContext? context) {
    final box = context?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  /// Chiều cao một dòng tên của danh sách ở cỡ chữ đang dùng, tính như
  /// ListTile một dòng: dòng chữ tên (đo bằng TextPainter, cùng kiểu chữ và
  /// cỡ chữ trợ năng) cộng lề trên dưới, không thấp hơn dòng mặc định. Danh
  /// sách không bao giờ thấp hơn số này: thấp hơn là không đọc trọn tên nào.
  static double _rowHeight(BuildContext context) {
    final theme = Theme.of(context);
    final tiles = ListTileTheme.of(context);
    final dense = tiles.dense ?? false;
    var style = tiles.titleTextStyle ??
        (theme.useMaterial3 ? theme.textTheme.bodyLarge : theme.textTheme.titleMedium) ??
        const TextStyle();
    if (dense) style = style.copyWith(fontSize: 13);
    final painter = TextPainter(
      text: TextSpan(text: 'Ây', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final text = painter.height;
    painter.dispose();
    final padding = tiles.minVerticalPadding ?? (theme.useMaterial3 ? 8.0 : 4.0);
    final density = (tiles.visualDensity ?? theme.visualDensity).baseSizeAdjustment.dy;
    final least = tiles.minTileHeight ?? (dense ? 48.0 : 56.0) + density;
    return math.max(least, text + 2 * padding);
  }

  /// MediaQuery của lớp phủ: RawAutocomplete đặt danh sách trong khoảng từ dưới
  /// thanh trạng thái tới mép trên bàn phím theo đúng số này (MediaQuery trong
  /// thân Scaffold thì đã bỏ phần bàn phím).
  MediaQueryData? get _overlayMedia =>
      _overlay?.context.getInheritedWidgetOfExactType<MediaQuery>()?.data;

  /// Vùng danh sách được nằm: từ dưới thanh trạng thái tới mép trên bàn phím,
  /// và phần nằm trong vùng cuộn chứa ô (dưới thanh tiêu đề, trên hàng nút ghim
  /// ở đáy form; vùng cuộn ngắn lại theo bàn phím từng khung hình). Toạ độ màn
  /// hình, đo ngay lúc gọi.
  ({double areaTop, double areaBottom, double top, double bottom})? _bounds() {
    final media = _overlayMedia;
    if (media == null) return null;
    final areaTop = media.padding.top + media.viewInsets.top;
    final areaBottom = media.size.height - media.padding.bottom - media.viewInsets.bottom;
    final scroll = _boxOf(_scrollable?.context);
    if (scroll == null) {
      return (areaTop: areaTop, areaBottom: areaBottom, top: areaTop, bottom: areaBottom);
    }
    return (
      areaTop: areaTop,
      areaBottom: areaBottom,
      top: math.max(areaTop, scroll.localToGlobal(Offset.zero).dy),
      bottom: math.min(areaBottom, scroll.localToGlobal(Offset(0, scroll.size.height)).dy),
    );
  }

  /// Hướng mở và chiều cao danh sách (null: ô chưa có bố cục để đo).
  ///
  /// RawAutocomplete hỏi hướng mở ([_direction]) đúng lúc lớp phủ xếp chỗ danh
  /// sách, sau khi form đã xếp chỗ xong trong khung hình đó (và dựng lại mỗi
  /// khung bàn phím đổi cỡ), nên vị trí ô và vùng cuộn đo ở đây là của chính
  /// khung hình đang vẽ; chiều cao tính cùng lúc nên luôn khớp hướng mở.
  /// - Như RawAutocomplete ([OptionsViewOpenDirection.mostSpace]): mở về phía
  ///   còn nhiều chỗ tới mép màn hình / bàn phím, cao vừa chỗ trống phía đó
  ///   trong vùng cuộn: mở xuống không xuống quá đáy vùng cuộn (danh sách đè
  ///   lên nút ghim thì chạm nút là chọn trúng một tên), mở lên không che
  ///   thanh tiêu đề.
  /// - Phía đó không đủ trọn một dòng tên (chữ rất lớn, form đã kéo cho ô lên
  ///   gần đầu màn hình) mà phía kia đủ: mở về phía kia.
  /// - Cả hai phía đều không đủ: vẫn trọn một dòng, về phía phải đè ít nhất
  ///   lên thanh tiêu đề / hàng nút, rồi cuộn form cho vừa ([_requestAdjust]).
  _Placement? _place() {
    final field = _boxOf(_fieldKey.currentContext);
    final b = _bounds();
    if (field == null || b == null) return null;
    final position = _scrollable?.position;
    _placedAt = position != null && position.hasPixels ? position.pixels : null;
    _idleChecks = 0;
    final fieldTop = field.localToGlobal(Offset.zero).dy;
    final fieldBottom = fieldTop + field.size.height;
    final mostUp = fieldTop - b.areaTop > b.areaBottom - fieldBottom;
    final roomUp = fieldTop - b.top;
    final roomDown = b.bottom - fieldBottom;
    double height(double room) => math.max(_row, math.min(room - _gap, _maxListHeight));
    final room = mostUp ? roomUp : roomDown;
    if (room >= _row - _slack) return _Placement(mostUp, height(room), fits: true);
    final other = mostUp ? roomDown : roomUp;
    if (other >= _row - _slack) return _Placement(!mostUp, height(other), fits: true);
    // Phía nào cũng thiếu: đè ít nhất, nhưng phải còn đủ chỗ tới mép màn hình /
    // bàn phím (RawAutocomplete không cho danh sách vượt qua đó).
    final overUp = fieldTop - b.areaTop >= _row ? _row - roomUp : double.infinity;
    final overDown = b.areaBottom - fieldBottom >= _row ? _row - roomDown : double.infinity;
    if (overUp == double.infinity && overDown == double.infinity) {
      // Cả màn hình cũng không đủ một dòng: phía nhiều chỗ, cao hết chỗ đó.
      final most = mostUp ? fieldTop - b.areaTop : b.areaBottom - fieldBottom;
      return _Placement(mostUp, math.max(kMinInteractiveDimension, most), fits: false);
    }
    final up = overUp < overDown || (overUp == overDown && mostUp);
    return _Placement(up, _row, fits: false);
  }

  /// Hướng mở cho RawAutocomplete, hỏi đúng lúc nó xếp chỗ danh sách (xem
  /// [_place]); chiều cao tính cùng lần đó, [optionsViewBuilder] dùng lại.
  OptionsViewOpenDirection _direction() {
    final place = _placement = _place();
    if (place == null) return OptionsViewOpenDirection.mostSpace;
    return place.up ? OptionsViewOpenDirection.up : OptionsViewOpenDirection.down;
  }

  /// Danh sách chưa vừa trọn một dòng ([_Placement.fits] sai): đợi bàn phím
  /// đứng yên (không đổi cỡ qua một khung hình) và form thôi cuộn (Flutter
  /// đang cuộn cho thấy con trỏ) rồi mới cuộn form, một lần, êm. Cuộn theo
  /// từng khung bàn phím thì chưa biết bàn phím cao tới đâu: form chạy lên
  /// rồi lại chạy xuống.
  void _requestAdjust() {
    if (_adjustScheduled) return;
    _adjustScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _adjustScheduled = false;
      final position = _scrollable?.position;
      if (!mounted || !_focus.hasFocus || _adjusting || position == null) return;
      if (_metricsSeen != _metrics ||
          position.isScrollingNotifier.value ||
          !position.hasPixels ||
          position.pixels != _placedAt) {
        // Hỏi lại ở khung hình sau (không gì đổi thì danh sách không dựng lại,
        // không tự hỏi nữa).
        _metricsSeen = _metrics;
        if (++_idleChecks > 3) return;
        _requestAdjust();
        SchedulerBinding.instance.scheduleFrame();
        return;
      }
      final target = _scrollTarget(position);
      if (target == null) return;
      _adjusting = true;
      position
          .animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut)
          .whenComplete(() => _adjusting = false);
    }, debugLabel: 'SuggestField.adjust');
  }

  /// Phần nhập chữ của ô.
  EditableTextState? _editableText() {
    EditableTextState? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is EditableTextState) {
        found = e.state as EditableTextState;
      } else {
        e.visitChildElements(visit);
      }
    }

    _fieldKey.currentContext?.visitChildElements(visit);
    return found;
  }

  /// Con trỏ trong ô (đỉnh, đáy tính từ đỉnh ô) và khoảng Flutter chừa trên /
  /// dưới con trỏ mỗi lần cuộn cho thấy nó (như EditableText: scrollPadding,
  /// phía dưới tính cả tay nắm chọn chữ).
  ({double top, double bottom, double above, double below})? _caret(RenderBox field) {
    final editable = _editableText();
    if (editable == null) return null;
    final render = editable.renderEditable;
    final selection = render.selection;
    if (!render.attached || !render.hasSize || selection == null || !selection.isValid) {
      return null;
    }
    final rect = MatrixUtils.transformRect(
        render.getTransformTo(field), render.getLocalRectForCaret(selection.extent));
    final padding = editable.widget.scrollPadding;
    var below = padding.bottom;
    final controls = editable.widget.selectionControls;
    if (controls != null) {
      final line = render.preferredLineHeight;
      final handle = controls.getHandleSize(line).height;
      final anchor = controls.getHandleAnchor(TextSelectionHandleType.collapsed, line);
      below = math.max(
          handle / 2 - anchor.dy + math.max(handle, kMinInteractiveDimension) / 2, below);
    }
    return (top: rect.top, bottom: rect.bottom, above: padding.top, below: below);
  }

  /// Chỗ cuộn form để danh sách mở được trọn một dòng mà không đè lên thanh
  /// tiêu đề hay hàng nút ghim: đẩy ô lên vừa đủ một dòng phía dưới, hay hạ ô
  /// xuống vừa đủ một dòng phía trên, cách nào cuộn ít hơn (ưu tiên còn chừa
  /// [_gap]). Không chỗ nào vừa (ô cao hơn cả phần nhìn thấy): chỗ danh sách
  /// đè ít nhất. Con trỏ vẫn cách mép vùng cuộn đúng như Flutter giữ khi gõ
  /// (mỗi lần gõ Flutter cuộn cho thấy con trỏ: đặt khác đi thì hai bên giành
  /// nhau, form giật theo từng chữ). null: không cần / không cuộn được.
  double? _scrollTarget(ScrollPosition position) {
    final field = _boxOf(_fieldKey.currentContext);
    final b = _bounds();
    if (field == null || b == null || !position.hasContentDimensions) return null;
    final caret = _caret(field);
    if (caret == null) return null;
    final fieldTop = field.localToGlobal(Offset.zero).dy;
    final height = field.size.height;
    if (b.bottom - fieldTop - height >= _row - _slack || fieldTop - b.top >= _row - _slack) {
      return null;
    }
    // Đỉnh ô đặt được trong khoảng này: con trỏ còn cách mép như Flutter muốn
    // và form còn cuộn tới được.
    final lo = math.max(b.top + caret.above - caret.top,
        fieldTop - (position.maxScrollExtent - position.pixels));
    final hi = math.min(b.bottom - caret.below - caret.bottom,
        fieldTop + (position.pixels - position.minScrollExtent));
    if (lo > hi) return null;
    double? to;
    for (final gap in const [_gap, 0.0]) {
      final down = b.bottom - height - _row - gap;
      final up = b.top + _row + gap;
      final ok = [if (down >= lo && down <= hi) down, if (up >= lo && up <= hi) up];
      if (ok.isEmpty) continue;
      to = ok.reduce((a, c) => (a - fieldTop).abs() <= (c - fieldTop).abs() ? a : c);
      break;
    }
    if (to == null) {
      final overDown =
          lo + height + _row <= b.areaBottom ? lo + height + _row - b.bottom : double.infinity;
      final overUp = hi - _row >= b.areaTop ? b.top + _row - hi : double.infinity;
      if (overDown == double.infinity && overUp == double.infinity) return null;
      to = overUp < overDown ? hi : lo;
    }
    final target = (position.pixels + fieldTop - to)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    return (target - position.pixels).abs() < _slack ? null : target;
  }

  /// Danh sách gợi ý cho chữ trong ô. Chưa gõ gì (hay xoá trắng) thì đủ cả
  /// danh sách.
  List<String> _filter(TextEditingValue value) {
    final q = normalizeVi(value.text);
    if (q.isEmpty || value.text == _textAtFocus) return _sorted;
    final starts = <String>[];
    final contains = <String>[];
    for (final o in _sorted) {
      final n = normalizeVi(o);
      if (!n.contains(q)) continue;
      // Tên có một chữ BẮT ĐẦU bằng chữ đang gõ lên trước ("an" → An, Nguyễn
      // Văn An rồi mới tới Lan, Hoàng).
      (n.startsWith(q) || n.contains(' $q') ? starts : contains).add(o);
    }
    return [...starts, ...contains];
  }

  @override
  Widget build(BuildContext context) {
    _scrollable = Scrollable.maybeOf(context, axis: Axis.vertical);
    _overlay = Overlay.maybeOf(context);
    _row = _rowHeight(context);
    return _Autocomplete(
      textEditingController: widget.controller,
      focusNode: _focus,
      // Hướng mở tính theo chỗ trống của từng khung hình (xem [_place]): chữ rất
      // lớn, ô giữa màn hình, bàn phím mở thì dưới ô không còn chỗ cho trọn một
      // tên (mở xuống thì danh sách bị đẩy lên đè dòng hướng dẫn).
      direction: _direction,
      // RawAutocomplete chỉ tính lại gợi ý khi CHỮ đổi: chạm lại vào ô lần sau sẽ
      // hiện danh sách cũ đã lọc từ lần gõ trước. Nên ở đây luôn trả đủ (để lớp
      // gợi ý mở khi ô có con trỏ), còn lọc thật làm ở optionsViewBuilder.
      optionsBuilder: (_) => _sorted,
      // Không truyền onFieldSubmitted: phím Xong / Tiếp giữ nguyên chữ đang gõ
      // (không tự thay bằng gợi ý đầu tiên) và để ô nhập tự lo như mọi ô khác:
      // Xong cất bàn phím, Tiếp sang đúng MỘT ô sau.
      fieldViewBuilder: (context, controller, focusNode, _) => TextFormField(
        key: _fieldKey,
        controller: controller,
        focusNode: focusNode,
        decoration: widget.decoration,
        validator: widget.validator,
        textCapitalization: widget.textCapitalization,
        textInputAction: widget.textInputAction,
      ),
      optionsViewBuilder: (context, onSelected, _) => ValueListenableBuilder<TextEditingValue>(
        valueListenable: widget.controller,
        builder: (context, value, _) {
          final shown = _filter(value);
          // Gõ tên mới không có trong danh sách: không hiện khung gợi ý trống.
          if (shown.isEmpty) return const SizedBox.shrink();
          final place = _placement;
          // Chưa vừa trọn một dòng: cuộn form cho vừa khi bàn phím đứng yên.
          if (place != null && !place.fits) _requestAdjust();
          final unchanged = value.text == _textAtFocus;
          return _SuggestOptions(
            // Mỗi lần lọc là một danh sách mới, bắt đầu từ trên cùng (kết quả
            // khớp nhất xếp đầu), không giữ chỗ cuộn của danh sách trước.
            key: ValueKey(unchanged ? null : value.text),
            options: shown,
            selected: value.text,
            reveal: unchanged,
            maxHeight: place?.height ?? _maxListHeight,
            onTap: (o) {
              onSelected(o);
              // Đóng cả khi chọn lại đúng mục đang chọn (Flutter không đóng).
              _focus.unfocus();
            },
          );
        },
      ),
    );
  }
}

/// RawAutocomplete đọc [optionsViewOpenDirection] đúng lúc lớp phủ xếp chỗ
/// danh sách, sau khi form đã xếp chỗ xong trong khung hình đó: hỏi [direction]
/// ở chính lúc ấy thì hướng mở theo đúng vị trí ô, bàn phím, hàng nút của
/// khung hình đang vẽ (quyết từ lúc dựng là theo khung hình trước, lệch từng
/// khung khi bàn phím trượt).
class _Autocomplete extends RawAutocomplete<String> {
  const _Autocomplete({
    required this.direction,
    required super.optionsViewBuilder,
    required super.optionsBuilder,
    super.fieldViewBuilder,
    super.focusNode,
    super.textEditingController,
  });

  final OptionsViewOpenDirection Function() direction;

  @override
  OptionsViewOpenDirection get optionsViewOpenDirection => direction();
}

/// Chỗ đặt danh sách gợi ý ở một khung hình.
class _Placement {
  const _Placement(this.up, this.height, {required this.fits});

  /// Mở lên trên ô (không thì xuống dưới ô).
  final bool up;

  /// Chiều cao tối đa của danh sách: ít nhất trọn một dòng tên.
  final double height;

  /// Trọn một dòng mà không đè lên thanh tiêu đề / hàng nút ghim.
  final bool fits;
}

class _SuggestOptions extends StatefulWidget {
  const _SuggestOptions({
    super.key,
    required this.options,
    required this.selected,
    required this.reveal,
    required this.maxHeight,
    required this.onTap,
  });

  final List<String> options;

  /// Chữ đang có trong ô.
  final String selected;

  /// Cuộn sẵn tới mục ứng với [selected] (vừa mở, chưa gõ gì).
  final bool reveal;
  final double maxHeight;
  final ValueChanged<String> onTap;

  /// Mục ứng với chữ [typed] (đánh dấu và cuộn tới), -1 nếu không có. Như lúc
  /// lưu tên người tạo: trùng hẳn (không phân biệt hoa thường) trước; không
  /// có thì khớp không dấu, nhưng chỉ khi chữ gõ không dấu và ra đúng một mục
  /// (gõ "Cương" không đánh dấu "Cường"; "duc" không đoán Đức hay Dục).
  static int selectedIndex(List<String> options, String typed) {
    final t = typed.trim().toLowerCase();
    if (t.isEmpty) return -1;
    final exact = options.indexWhere((o) => o.trim().toLowerCase() == t);
    if (exact >= 0 || hasViMarks(t)) return exact;
    final key = normalizeVi(t);
    var found = -1;
    for (var i = 0; i < options.length; i++) {
      if (normalizeVi(options[i]) != key) continue;
      if (found >= 0) return -1;
      found = i;
    }
    return found;
  }

  @override
  State<_SuggestOptions> createState() => _SuggestOptionsState();
}

class _SuggestOptionsState extends State<_SuggestOptions> {
  final _scroll = ScrollController();
  late int _selected = _SuggestOptions.selectedIndex(widget.options, widget.selected);

  /// Người dùng đã tự vuốt danh sách: thôi tự cuộn tới mục đang chọn.
  bool _userScrolled = false;

  @override
  void initState() {
    super.initState();
    _scheduleReveal();
  }

  @override
  void didUpdateWidget(_SuggestOptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.options, widget.options) || oldWidget.selected != widget.selected) {
      _selected = _SuggestOptions.selectedIndex(widget.options, widget.selected);
    }
    // Bàn phím lên sau khi danh sách đã mở: danh sách thấp đi, đưa mục đang
    // chọn vào lại phần thấy được.
    if (oldWidget.maxHeight != widget.maxHeight) _scheduleReveal();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Đưa mục đang chọn ra giữa danh sách (sửa buổi của người cuối vần: không
  /// phải cuộn tìm). Chạy sau khi dựng xong khung hình đầu, lúc đã biết chiều
  /// cao danh sách.
  void _scheduleReveal() {
    if (!widget.reveal || _selected <= 0 || _userScrolled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _userScrolled) return;
      final pos = _scroll.position;
      if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0) return;
      // Mọi dòng cao bằng nhau (tên một dòng): chiều cao dòng = tổng / số dòng.
      final row = (pos.maxScrollExtent + pos.viewportDimension) / widget.options.length;
      final target = _selected * row - (pos.viewportDimension - row) / 2;
      pos.jumpTo(target.clamp(0.0, pos.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.options;
    // RawAutocomplete tự canh danh sách sát ô (dưới ô, hay trên ô khi mở lên):
    // ở đây chỉ co theo nội dung, không tự canh lại.
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.maxHeight),
        // Danh sách nằm trong lớp phủ nhưng vẫn là con của form trong cây
        // widget: chặn sự kiện cuộn của nó lại, kẻo form tưởng người dùng
        // đang cuộn form (form cất bàn phím khi kéo) và đóng luôn danh sách.
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollStartNotification && n.dragDetails != null) _userScrolled = true;
            return true;
          },
          child: ListView.builder(
            controller: _scroll,
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
            itemCount: list.length,
            itemBuilder: (context, i) {
              final o = list[i];
              final isSelected = i == _selected;
              return ListTile(
                title: Text(o, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: isSelected ? const Icon(Icons.check, size: 18) : null,
                selected: isSelected,
                onTap: () => widget.onTap(o),
              );
            },
          ),
        ),
      ),
    );
  }
}
