import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/models.dart';
import '../../services/image_util.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../utils/text.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';
import '../../widgets/slow_save_bar.dart';
import '../../widgets/suggest_field.dart';
import 'session_detail_screen.dart';

const _deletedElsewhere = 'Buổi này đã bị xoá ở máy khác';

/// Tạo mới / sửa thông tin buổi chơi (ngày, sân, tiền sân, ảnh đặt sân,
/// người tạo, hạn vote, giới hạn số người).
class SessionFormScreen extends StatefulWidget {
  const SessionFormScreen({super.key, this.session});
  final Session? session;

  @override
  State<SessionFormScreen> createState() => _SessionFormScreenState();
}

/// Tìm người chơi ứng với tên người tạo đã gõ: trùng hẳn (không phân biệt hoa
/// thường) trước, không có thì khớp không dấu ("binh" → "Bình", gõ Telex
/// chưa kịp bỏ dấu) nhưng chỉ khi chữ gõ CHƯA có dấu và ra đúng MỘT người.
/// Gõ đủ dấu là tên đã chọn: "Cương" là người khác "Cường", giữ nguyên chữ
/// đã gõ. Nhiều người cùng khớp không dấu (Đức / Dục) thì không đoán.
Player? _matchCreator(List<Player> players, String typed) {
  final name = typed.trim();
  if (name.isEmpty) return null;
  final lower = name.toLowerCase();
  final exact = [for (final p in players) if (p.name.trim().toLowerCase() == lower) p];
  if (exact.isNotEmpty) return exact.firstWhere((p) => p.active, orElse: () => exact.first);
  if (hasViMarks(name)) return null;
  final key = normalizeVi(name);
  final loose = [for (final p in players) if (normalizeVi(p.name) == key) p];
  if (loose.length == 1) return loose.single;
  // Người đã ngưng không có trong danh sách gợi ý: trùng với họ thì vẫn chọn
  // được người đang hoạt động duy nhất.
  final active = [for (final p in loose) if (p.active) p];
  return active.length == 1 ? active.single : null;
}

class _SessionFormScreenState extends State<SessionFormScreen> {
  static const minVoteWindow = Duration(minutes: 30);

  /// Chờ máy chủ nhận lần lưu tối đa bấy nhiêu. Mất mạng ở sân thì Firestore
  /// đã lưu trên máy và tự gửi khi có mạng: không bắt người dùng chờ mãi.
  static const saveWait = Duration(seconds: 8);

  final _form = GlobalKey<FormState>();
  final _deadlineKey = GlobalKey();
  final _noteFocus = FocusNode();
  final _maxFocus = FocusNode();
  final _feeFocus = FocusNode();
  late final TextEditingController _title;
  late final TextEditingController _location;
  late final TextEditingController _fee;
  late final TextEditingController _note;
  late final TextEditingController _creator;
  late final TextEditingController _maxPlayers;
  late DateTime _date;
  late DateTime _deadline;
  bool _deadlineEdited = false;
  String? _image;
  bool _busy = false;

  /// Đang mở trình chọn ảnh nào (để hiện vòng quay trên đúng nút đó).
  ImageSource? _picking;

  @override
  void initState() {
    super.initState();
    final s = widget.session;
    final now = DateTime.now();
    _title = TextEditingController(text: s?.title ?? '');
    _location = TextEditingController(text: s?.location ?? '');
    _fee = TextEditingController(text: s == null || s.courtFee == 0 ? '' : s.courtFee.toString());
    _note = TextEditingController(text: s?.note ?? '');
    _creator = TextEditingController(text: s?.createdByName ?? '');
    _maxPlayers = TextEditingController(text: s?.maxPlayers?.toString() ?? '');
    _date = s?.date ?? DateTime(now.year, now.month, now.day + 1, 18, 0);
    _deadline = s?.voteDeadline ?? _date;
    _deadlineEdited = s?.voteDeadline != null;
    _image = s?.courtImageBase64;
  }

  @override
  void dispose() {
    for (final c in [_title, _location, _fee, _note, _creator, _maxPlayers]) {
      c.dispose();
    }
    for (final f in [_noteFocus, _maxFocus, _feeFocus]) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _pickImage(ImageSource source) async {
    if (_picking != null) return;
    setState(() => _picking = source);
    try {
      final b64 = await ImageUtil.pickAsBase64(
        source: source,
        // Ảnh quá lớn: nói rõ lý do rồi mới mở lại trình chọn ảnh.
        onTooLarge: () async =>
            mounted &&
            await confirm(context, 'Ảnh lớn quá',
                message: 'Ảnh vượt 700KB nên không lưu được. Chọn / chụp lại để app thu nhỏ?',
                okLabel: 'Chọn lại',
                danger: false),
      );
      if (b64 != null && mounted) setState(() => _image = b64);
    } on ImagePickFailure catch (e) {
      // Chưa cho phép Camera / Ảnh: trước đây bấm "Chụp" không có phản hồi gì.
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, 'Không mở được ảnh, thử lại hoặc chọn ảnh khác');
    } finally {
      if (mounted) setState(() => _picking = null);
    }
  }

  void _setDate(DateTime d) {
    // Lịch / hộp giờ trả kết quả khi form đã đóng thì thôi.
    if (!mounted) return;
    setState(() {
      _date = d;
      // Hạn vote mặc định = giờ bắt đầu chơi, và không bao giờ muộn hơn giờ chơi.
      if (!_deadlineEdited || _deadline.isAfter(d)) _deadline = d;
    });
  }

  /// Lịch / đồng hồ cùng khung với ô ngày của app: đi theo bàn phím ngay, chữ
  /// trợ năng rất lớn thì chữ trong hộp nhỏ lại cho vừa, đã gõ ngày giờ thì
  /// chạm ra ngoài chỉ cất bàn phím (xem [DateTile.pickerBuilder]; mở hộp với
  /// `barrierDismissible: false`).
  static const _pickerBuilder = DateTile.pickerBuilder;

  Future<void> _pickTime() async {
    final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(_date),
        barrierDismissible: false,
        builder: _pickerBuilder);
    if (t != null) {
      _setDate(DateTime(_date.year, _date.month, _date.day, t.hour, t.minute));
    }
  }

  Future<void> _pickDeadline() async {
    // Lịch bắt buộc ngày đầu <= ngày đang chọn <= ngày cuối (= ngày chơi).
    // Sửa buổi đã chơi xong (nhập tiền sân sau buổi) hay hạn vote cũ thì "hôm
    // qua" đã muộn hơn ngày chơi: lùi ngày đầu về sớm nhất trong ba mốc, nếu
    // không lịch báo lỗi (bản release thì ngày nào cũng xám, không chọn được).
    var first = DateTime.now().subtract(const Duration(days: 1));
    if (_deadline.isBefore(first)) first = _deadline;
    if (_date.isBefore(first)) first = _date;
    var initial = _deadline.isAfter(_date) ? _date : _deadline;
    if (initial.isBefore(first)) initial = first;
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: _date,
      barrierDismissible: false,
      builder: _pickerBuilder,
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(_deadline),
        barrierDismissible: false,
        builder: _pickerBuilder);
    if (t == null || !mounted) return;
    var picked = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    if (picked.isAfter(_date)) picked = _date;
    setState(() {
      _deadline = picked;
      _deadlineEdited = true;
    });
  }

  /// Kiểm tra hạn vote: không muộn hơn giờ chơi, và cách lúc này ít nhất 30 phút
  /// (trừ khi giờ chơi đã quá gần, khi đó hạn = giờ chơi).
  String? _deadlineError() {
    if (_deadline.isAfter(_date)) return 'Hạn vote không được sau giờ bắt đầu chơi';
    final isNew = widget.session == null;
    final minDeadline = DateTime.now().add(minVoteWindow);
    if (isNew && _deadline.isBefore(minDeadline) && _date.isAfter(minDeadline)) {
      return 'Hạn vote phải cách bây giờ ít nhất 30 phút';
    }
    return null;
  }

  /// Tiền sân không bắt buộc (để trống / 0 = nhập sau), nhưng đã gõ thì phải
  /// đọc được: bàn phím số có dấu "-" và chữ, gõ nhầm trước đây bị lưu thầm
  /// thành 0đ (hoặc số âm).
  static String? _feeError(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) return null;
    final n = parseAmount(t);
    if (n > 0) return null;
    if (n == 0 && RegExp(r'^[0.,\s]+(k|tr|m)?$', caseSensitive: false).hasMatch(t)) return null;
    return 'Nhập số tiền hợp lệ (vd. 450k) hoặc để trống';
  }

  /// Kéo form là cất bàn phím, kể cả kéo bắt đầu ngay trên ô đang gõ (danh
  /// sách gợi ý không còn trôi theo). Chỉ tính khi chính form cuộn (depth 0):
  /// kéo chữ bên trong ô Ghi chú nhiều dòng để xem lại dòng trên, hay vuốt
  /// danh sách gợi ý, thì vẫn gõ tiếp được. (Kiểu onDrag có sẵn của Flutter
  /// cất bàn phím với mọi lần cuộn, cả cuộn chữ trong ô.)
  bool _dismissKeyboardOnDrag(ScrollUpdateNotification n) {
    if (n.depth == 0 && n.dragDetails != null) {
      final scope = FocusScope.of(context);
      if (!scope.hasPrimaryFocus && scope.hasFocus) FocusManager.instance.primaryFocus?.unfocus();
    }
    return false;
  }

  void _revealDeadline() {
    final ctx = _deadlineKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(ctx,
        alignment: 0.1, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  /// Báo kết quả lưu qua [messenger] lấy trước khi chờ: người dùng bấm quay
  /// lại trong lúc đang lưu thì vẫn biết đã lưu hay hỏng, ở màn đang mở.
  static void _tell(ScaffoldMessengerState messenger, String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  /// Chờ lần sửa buổi [id] ([saving]): true = máy chủ đã nhận, false = buổi đã
  /// bị xoá ở máy khác, null = đã nằm trong bộ nhớ máy nhưng máy chủ chưa nhận
  /// (mất mạng: Firestore tự gửi khi có mạng; nếu về sau mới hỏng thì báo qua
  /// [messenger], ở màn đang mở lúc đó). Hỏng trước khi vào máy thì ném lỗi ra.
  ///
  /// Chờ máy chủ tối đa [saveWait]. Quá hạn mà lần sửa còn chưa vào bộ nhớ máy
  /// (mạng yếu, hàng đợi lưu còn đang đọc máy chủ) thì chưa được báo "đã lưu
  /// trên máy" (tắt app lúc này là mất lần sửa): dặn [savingSlowly] ở dải dưới
  /// cùng màn hình ([slow], xem [SlowSaveBar]) tới đúng lúc lần sửa vào máy
  /// (hay xong / hỏng trước), chờ tiếp.
  static Future<bool?> _waitEdit(TeamStore store, String id, Future<bool> saving,
      ScaffoldMessengerState messenger, SlowSaves slow) async {
    try {
      return await saving.timeout(saveWait);
    } on TimeoutException {
      if (store.hasUnsentEdits(id)) {
        final note = slow.begin();
        final bool? done;
        try {
          done = await _landed(store, id, saving);
        } finally {
          // Đã vào máy, máy chủ đã nhận hay hỏng: lời dặn không còn đúng nữa.
          note.end();
        }
        if (done != null) return done;
      }
      unawaited(saving.then(
        (ok) {
          if (!ok) _tell(messenger, _deletedElsewhere);
        },
        onError: (Object e) =>
            _tell(messenger, 'Không lưu được thông tin buổi chơi: ${friendlyError(e)}'),
      ));
      return null;
    }
  }

  /// Xong khi lần sửa [saving] của buổi [id] đã vào bộ nhớ máy (null) hoặc đã
  /// xong hẳn (kết quả của [saving]); hỏng trước lúc vào máy thì ném lỗi đó.
  static Future<bool?> _landed(TeamStore store, String id, Future<bool> saving) {
    final out = Completer<bool?>();
    unawaited(saving.then((ok) {
      if (!out.isCompleted) out.complete(ok);
    }, onError: (Object e, StackTrace st) {
      if (!out.isCompleted) out.completeError(e, st);
    }));
    // Đợi hết lượt này rồi mới coi là đã vào máy: lần sửa hỏng cũng rời hàng
    // chờ (editsSent xong cùng lúc), lỗi của [saving] phải tới trước; máy chủ
    // nhận ngay trong lượt này thì cũng không báo "đã lưu trên máy" thừa.
    unawaited(store.editsSent(id).then((_) => Timer.run(() {
          if (!out.isCompleted) out.complete(null);
        })));
    return out.future;
  }

  /// Lưu xong thì đóng đúng màn form [route], kể cả khi có màn khác nằm trên
  /// nó. `Navigator.pop(context)` đóng màn trên cùng: có thể là một màn khác,
  /// hay màn bên dưới khi form đang trượt ra vì người dùng đã tự bấm quay lại
  /// (lúc đó thì thôi). Trả true nếu đã đóng.
  static bool _close(NavigatorState nav, Route<dynamic>? route) {
    if (route == null) return false;
    if (route.isCurrent) {
      nav.pop();
    } else if (route.isActive) {
      nav.removeRoute(route);
    } else {
      return false;
    }
    return true;
  }

  /// Như [_close] nhưng thay form bằng [next] (tạo buổi xong thì mở buổi mới).
  static bool _replace(NavigatorState nav, Route<dynamic>? route, Route<void> next) {
    if (route == null) return false;
    if (route.isCurrent) {
      nav.pushReplacement(next);
    } else if (route.isActive) {
      nav.replace(oldRoute: route, newRoute: next);
    } else {
      return false;
    }
    return true;
  }

  Future<void> _save() async {
    // Đang lấy ảnh vừa chọn (ảnh iCloud mất vài giây): lưu lúc này là mất ảnh.
    if (_busy || _picking != null) return;
    // Ô sai (vd. chưa có người tạo) thường nằm ở đầu form, khuất màn hình khi
    // bấm nút ở cuối: cuộn tới ô đó thay vì im lặng.
    if (!validateAndReveal(_form)) return;
    final creatorName = _creator.text.trim();
    if (creatorName.isEmpty) {
      // Chốt chặn cuối: không bao giờ lưu buổi thiếu người tạo.
      showSnack(context, 'Nhập người tạo buổi chơi trước khi lưu');
      return;
    }
    final dlErr = _deadlineError();
    if (dlErr != null) {
      _revealDeadline();
      showSnack(context, dlErr);
      return;
    }
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final slow = SlowSaves.of(context);
    // Lưu xong thì đóng / thay đúng màn form này (xem [_close]).
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    // Đang lưu thì form khoá: các ô thôi nhận con trỏ (ô đang gõ thì cất bàn
    // phím), vì lần lưu đã lấy giá trị lúc bấm. Xem ExcludeFocus trong [build].
    setState(() => _busy = true);
    var leaving = false;
    try {
      // Lấy mọi giá trị của form ngay lúc bấm. Lần sửa bên dưới được áp lại
      // mỗi lần một màn đọc buổi (tới khi lưu xong) và cả lúc hàng đợi lưu tới
      // lượt (mạng yếu: vài giây sau): luôn phải ra đúng những gì đã bấm lưu.
      final title = _title.text.trim();
      final date = _date;
      final location = _location.text.trim();
      final fee = parseAmount(_fee.text);
      final image = _image;
      final note = _note.text.trim();
      final old = widget.session;
      // Sửa buổi mà không đụng ô Người tạo: giữ nguyên người tạo đã lưu (cả
      // mã người chơi), không khớp lại theo danh sách người chơi hiện tại.
      final keepCreator = old != null && creatorName == old.createdByName.trim();
      final creator = keepCreator ? null : _matchCreator(store.players, creatorName);
      // Khớp được người chơi thì lưu đúng tên của họ ("binh" → "Bình").
      final byName = creator?.name ?? creatorName;
      final byId = creator?.id ?? '';
      final maxText = _maxPlayers.text.trim();
      final max = maxText.isEmpty ? null : int.tryParse(maxText);
      // Hạn vote trùng giờ chơi thì không cần lưu riêng (mặc định).
      final deadline = _deadline.isAtSameMomentAs(date) ? null : _deadline;

      if (old == null) {
        final id = store.repo.newSessionId();
        final s = Session(
          id: id,
          title: title,
          date: date,
          location: location,
          courtFee: fee,
          courtImageBase64: image,
          note: note,
          drinkPrices: store.defaultDrinkPrices(date),
          createdByName: byName,
          createdById: byId,
          voteDeadline: deadline,
          maxPlayers: max,
          code: store.nextSessionCode,
          createdAt: DateTime.now(),
        );
        // Ghi thẳng: Firestore lưu trên máy ngay rồi tự gửi khi có mạng. Mất
        // mạng ở sân thì không chờ máy chủ mãi (nút xám mãi), vẫn mở buổi.
        final sent = await waitForWrite(store.repo.createSession(s, id: id), timeout: saveWait);
        if (!sent) _tell(messenger, savedOnDevice);
        leaving = _replace(nav, route,
            MaterialPageRoute(builder: (_) => SessionDetailScreen(sessionId: id)));
      } else {
        // Qua kho chung: màn chi tiết bên dưới thấy thay đổi ngay. Còn lưu thì
        // chỉ ghi các trường của form lên bản MỚI NHẤT ở máy chủ, sau các lần
        // sửa bấm trước (vote có thể vừa về, máy khác có thể vừa chốt hay thêm
        // người), rồi tính lại tiền.
        final saving = store.editSession(old.id, (latest) => latest.copyWith(
          title: title,
          date: date,
          location: location,
          courtFee: fee,
          courtImageBase64: image,
          clearCourtImage: image == null,
          note: note,
          // null = giữ người tạo đang có trên máy chủ.
          createdByName: keepCreator ? null : byName,
          createdById: keepCreator ? null : byId,
          voteDeadline: deadline,
          clearVoteDeadline: deadline == null,
          maxPlayers: max,
          clearMaxPlayers: max == null,
        ));
        // Mất mạng thì máy chủ chưa nhận được (tới khi có mạng lại): lần sửa đã
        // vào bộ nhớ máy thì đóng form như tạo buổi, không quay mãi.
        final saved = await _waitEdit(store, old.id, saving, messenger, slow);
        if (saved == false) _tell(messenger, _deletedElsewhere);
        if (saved == null) _tell(messenger, savedOnDevice);
        leaving = _close(nav, route);
      }
    } catch (e) {
      // Lỗi mạng / máy chủ, buổi vừa chốt hay mở lại ở máy khác: báo rõ (kể
      // cả khi người dùng đã rời form), giữ nguyên form để thử lại. Form còn mở
      // thì thanh báo nằm trên nút chính (xem [PinnedBar]): bấm lại ngay được.
      _tell(messenger, friendlyError(e));
    } finally {
      // Đã rời màn hình thì giữ nút khoá, tránh bấm thêm lần nữa lúc chuyển màn.
      // Không rời (lỗi, hay người dùng đã tự quay lại) thì mở khoá form.
      if (mounted && !leaving) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final isNew = widget.session == null;
    final names = store.activePlayers.map((p) => p.name).toList();
    final dlErr = _deadlineError();
    final picking = _picking != null;
    // Đang lưu thì không đổi ảnh nữa: lần lưu đã lấy ảnh cũ, ảnh mới sẽ mất.
    final imageLocked = picking || _busy;

    return Scaffold(
      appBar: AppBar(title: Text(isNew ? 'Tạo buổi chơi' : 'Sửa buổi chơi')),
      body: Form(
        key: _form,
        autovalidateMode: AutovalidateMode.onUserInteractionIfError,
        // Phím Tiếp đi hết các ô của form trước, nút ghim ở đáy tính sau
        // cùng. Mặc định Flutter xếp theo toạ độ trên màn: ô kế tiếp còn
        // khuất dưới bàn phím thì nút ghim được chọn trước, bàn phím cụp
        // mà con trỏ không sang ô sau.
        child: FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: _dismissKeyboardOnDrag,
            // Đang gõ Ghi chú (form cuộn tới cuối) mà chạm mục phía trên (nút
            // ảnh, Hạn vote…): bàn phím cất, form không bị kéo xuống dưới ngón
            // tay, chạm tiếp vẫn trúng mục cũ.
            child: KeepScrollExtentOnGrow(
              // SingleChildScrollView chứ không ListView: ListView huỷ các ô đã
              // cuộn khuất, Form bỏ qua chúng nên ô bắt buộc còn trống vẫn lưu.
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                // Đang lưu thì các ô thôi nhận con trỏ, ô đang gõ cất bàn phím,
                // kể cả khi bấm Lưu bằng VoiceOver (không có lần chạm nào ra
                // ngoài ô) hay hộp mã bảo mật vừa đóng (Flutter trả con trỏ về ô
                // cũ): gõ thêm lúc này là mất mà form vẫn báo đã lưu.
                child: ExcludeFocus(
                  excluding: _busy,
                  // Đang lưu thì khoá các ô, vẫn cuộn xem được (như Nộp quỹ, Chi
                  // phí): sửa thêm lúc này không được lưu mà form đóng, mất không
                  // báo; lịch / hộp giờ mở lúc này thì lưu xong còn nằm trên.
                  child: AbsorbPointer(
                    absorbing: _busy,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextFormField(
                          controller: _title,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.next,
                          decoration:
                              const InputDecoration(labelText: 'Tiêu đề (VD: Thứ 7 sân A)'),
                        ),
                        const SizedBox(height: 12),
                        // Người tạo buổi: bắt buộc, gợi ý từ danh sách người chơi.
                        // Ô kế tiếp là ngày / giờ (không phải ô nhập) nên phím là Xong.
                        SuggestField(
                          controller: _creator,
                          options: names,
                          textCapitalization: TextCapitalization.words,
                          textInputAction: TextInputAction.done,
                          decoration: const InputDecoration(
                            labelText: 'Người tạo buổi chơi *',
                            prefixIcon: Icon(Icons.person_pin_outlined),
                            helperText: 'Chọn từ danh sách hoặc gõ tên',
                          ),
                          validator: (v) =>
                              (v ?? '').trim().isEmpty ? 'Nhập người tạo buổi chơi' : null,
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: DateTile(
                                  label: 'Ngày chơi', date: _date, onChanged: _setDate),
                            ),
                            TextButton.icon(
                              onPressed: _pickTime,
                              icon: const Icon(Icons.schedule),
                              label: Text(TimeOfDay.fromDateTime(_date).format(context)),
                            ),
                          ],
                        ),
                        ListTile(
                          key: _deadlineKey,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.timer_outlined),
                          title: const Text('Hạn vote'),
                          subtitle: Text(
                            '${fmtDateTime(_deadline)}'
                            '${_deadline.isAtSameMomentAs(_date) ? ' (= giờ bắt đầu chơi)' : ''}'
                            '${dlErr != null ? '\n$dlErr' : ''}',
                            style: dlErr != null
                                ? TextStyle(color: Theme.of(context).colorScheme.error)
                                : null,
                          ),
                          trailing: const Icon(Icons.edit),
                          onTap: _pickDeadline,
                        ),
                        // Ô có hai dòng hướng dẫn bên dưới: đang gõ thì giữ trọn cả
                        // ô lẫn dòng hướng dẫn / báo lỗi trên nút ghim. Mặc định
                        // Flutter chỉ cuộn cho thấy dòng con trỏ (thêm 20pt), phần
                        // dưới nằm khuất sau nút ghim ngay trên bàn phím.
                        ErrorInView(
                          focusNode: _maxFocus,
                          error: null,
                          always: true,
                          child: TextFormField(
                            controller: _maxPlayers,
                            focusNode: _maxFocus,
                            // Bàn phím số phím to; iPhone không có phím Xong nhưng chạm
                            // ra ngoài là cất. Chỉ nhận chữ số.
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Giới hạn số người chơi',
                              helperText: 'Để trống = không giới hạn. '
                                  'Đủ người thì không nhận thêm vote "đi".',
                              // Chữ trợ năng lớn nhất cần 4 dòng: mặc định 3 dòng
                              // cắt mất đuôi câu.
                              helperMaxLines: 6,
                              prefixIcon: Icon(Icons.groups_outlined),
                            ),
                            validator: (v) {
                              final t = (v ?? '').trim();
                              if (t.isEmpty) return null;
                              final n = int.tryParse(t);
                              if (n == null || n <= 0) {
                                return 'Nhập số nguyên dương hoặc để trống';
                              }
                              return null;
                            },
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _location,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(labelText: 'Địa điểm / sân'),
                        ),
                        const SizedBox(height: 12),
                        // Như ô Giới hạn: đang gõ thì thấy trọn dòng hướng dẫn / báo lỗi.
                        ErrorInView(
                          focusNode: _feeFocus,
                          error: null,
                          always: true,
                          child: TextFormField(
                            controller: _fee,
                            focusNode: _feeFocus,
                            // Bàn phím "số và dấu câu" của iPhone: có phím Tiếp / Xong
                            // và phím ABC để gõ 450k, 1tr (bàn phím số thập phân thì không).
                            keyboardType: AmountField.keyboardType,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.next,
                            // Ô nhập kế tiếp là Ghi chú (giữa hai ô là các nút ảnh).
                            onEditingComplete: _noteFocus.requestFocus,
                            decoration: InputDecoration(
                              labelText: 'Tiền sân (có thể nhập sau)',
                              suffixText: 'đ',
                              hintText: AmountField.hint,
                              helperText:
                                  'Ưu tiên trừ quỹ chung, thiếu thì chia đều cho người chơi',
                              helperMaxLines: 6,
                            ),
                            validator: _feeError,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text('Ảnh đặt sân', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 6),
                        if (_image != null) ...[
                          Base64Image(_image!, height: 180),
                          const SizedBox(height: 6),
                        ],
                        Wrap(
                          spacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed:
                                  imageLocked ? null : () => _pickImage(ImageSource.gallery),
                              icon: _picking == ImageSource.gallery
                                  ? const ButtonSpinner()
                                  : const Icon(Icons.photo_library),
                              label: Text(_image == null ? 'Chọn ảnh' : 'Đổi ảnh'),
                            ),
                            OutlinedButton.icon(
                              onPressed:
                                  imageLocked ? null : () => _pickImage(ImageSource.camera),
                              icon: _picking == ImageSource.camera
                                  ? const ButtonSpinner()
                                  : const Icon(Icons.photo_camera),
                              label: const Text('Chụp'),
                            ),
                            if (_image != null)
                              TextButton.icon(
                                onPressed:
                                    imageLocked ? null : () => setState(() => _image = null),
                                icon: const Icon(Icons.delete_outline),
                                label: const Text('Xoá ảnh'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _note,
                          focusNode: _noteFocus,
                          maxLines: 2,
                          // Ô cuối: phím Xong cất bàn phím (ghi chú ngắn, tự xuống dòng
                          // khi dài) thay vì phím xuống dòng không cất được.
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.done,
                          textCapitalization: TextCapitalization.sentences,
                          // Ô cuối form: bàn phím lên thì cuộn hết xuống, thấy trọn cả
                          // hai dòng (mặc định chỉ lộ dòng có con trỏ, dòng 2 bị khuất).
                          scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
                          decoration: const InputDecoration(labelText: 'Ghi chú'),
                        ),
                        KeepScrollExtentOnGrow.end,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      // Nút chính luôn hiện: nằm ngay trên bàn phím khi đang gõ (trước đây bị
      // bàn phím che khi gõ Ghi chú) và trên thanh Home của iPhone. Ở thanh dưới
      // của Scaffold: thanh báo hiện lúc form đang mở (lưu hỏng, mạng yếu) nằm
      // trên nút, bấm lại nút ngay để thử lại được (xem [PinnedBar]).
      bottomNavigationBar: PinnedBar(
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              // Khoá cả lúc đang lấy ảnh vừa chọn: lưu lúc đó là mất ảnh.
              onPressed: _busy || picking ? null : _save,
              icon: _busy
                  ? const ButtonSpinner()
                  : Icon(isNew ? Icons.how_to_vote : Icons.check),
              label: Text(isNew ? 'Tạo & mở vote' : 'Lưu & tính lại tiền'),
            ),
          ),
        ),
      ),
    );
  }
}
