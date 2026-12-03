import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../utils/text.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';

/// Câu báo kết quả của lần nộp trước ("Đã cập nhật quỹ", hiện 4 giây ở màn
/// trước khi form đã đóng) và thanh báo nó nằm trong.
({
  ScaffoldMessengerState messenger,
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> shown,
})? _lastResult;

/// Nộp quỹ: cho một người, hoặc cho tất cả (chia đều theo đầu người).
class DepositScreen extends StatefulWidget {
  const DepositScreen({super.key, this.initialPlayerId});
  final String? initialPlayerId;

  @override
  State<DepositScreen> createState() => _DepositScreenState();
}

class _DepositScreenState extends State<DepositScreen> {
  final _form = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  final _amountFocus = FocusNode();
  String? _playerId; // null = tất cả
  bool _forAll = false;
  DateTime _date = DateTime.now();
  bool _busy = false;
  int _parsed = 0;

  @override
  void initState() {
    super.initState();
    _playerId = widget.initialPlayerId;
    // Câu báo của lần nộp trước (hiện 4 giây) nằm đè lên nút "Cập nhật quỹ"
    // ghim dưới đáy: thu quỹ liền cho người sau là chạm trúng câu báo. Mở form
    // là cất câu báo đó, CHỈ câu đó: câu báo của việc khác (vd. kết quả về muộn
    // của lần xoá chi phí: "Không xoá được: …") phải còn nguyên, cất đi là
    // người dùng không biết việc đó đã hỏng. (Lời dặn "Mạng yếu… Đừng tắt app."
    // không phải câu báo: nó ở dải dưới cùng màn hình, form không cất được.)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final last = _lastResult;
      _lastResult = null;
      // Câu báo đó đã tắt hẳn thì không còn ở [_lastResult] (xem [_tellResult]).
      // Thanh báo khác (app đã dựng lại) thì không đụng tới.
      if (!mounted || last == null) return;
      if (identical(last.messenger, ScaffoldMessenger.maybeOf(context))) last.shown.close();
    });
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  void _pickPlayer(String? id) {
    setState(() => _playerId = id);
    // Chọn người xong là gõ số tiền luôn: chạm ô chọn đã làm bàn phím tắt,
    // không đưa con trỏ về thì phải chạm lại ô Số tiền mới gõ được.
    if (id != null && _amount.text.trim().isEmpty) _amountFocus.requestFocus();
  }

  Future<void> _save() async {
    if (_busy || !validateAndReveal(_form)) return;
    if (!_forAll && _playerId == null) {
      showSnack(context, 'Chọn người nộp hoặc chọn "Tất cả"');
      return;
    }
    // Chốt chặn cuối: nơi mở màn này đã hỏi mã, nhưng quyền có thể vừa bị khoá.
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final amount = parseAmount(_amount.text);
    final note = _note.text.trim();
    setState(() => _busy = true);
    try {
      // Mất mạng ở sân thì Firestore vẫn ghi vào máy và tự gửi sau; không chờ
      // máy chủ mãi (nút xám, người dùng tưởng hỏng rồi nộp lại thành trùng).
      final sent = await waitForWrite(_forAll
          ? store.repo.depositForAll(
              amount: amount,
              playerIds: store.activePlayers.map((p) => p.id).toList(),
              note: note,
              date: _date,
            )
          : store.repo.deposit(playerId: _playerId!, amount: amount, note: note, date: _date));
      _tellResult(messenger, sent ? 'Đã cập nhật quỹ' : savedOnDevice);
      _closeIfCurrent();
    } catch (e) {
      // Báo cả khi người dùng đã rời màn: không được lỗi mà im lặng. Form còn
      // mở thì thanh báo nằm trên nút (xem [PinnedBar]): bấm lại ngay được.
      _tell(messenger, 'Không lưu được: ${friendlyError(e)}');
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Báo kết quả rồi đóng form (thanh báo ở màn trước). Nhớ lại để lần mở form
  /// sau cất đúng câu này (xem [initState]).
  static void _tellResult(ScaffoldMessengerState messenger, String text) {
    final shown = _tell(messenger, text);
    _lastResult = (messenger: messenger, shown: shown);
    shown.closed.whenComplete(() {
      if (_lastResult?.shown == shown) _lastResult = null;
    });
  }

  /// Đóng màn sau khi lưu, trừ khi người dùng đã tự bấm quay lại trong lúc
  /// chờ (pop thêm lần nữa là đóng nhầm màn bên dưới).
  void _closeIfCurrent() {
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final active = store.activePlayers;
    // Tính số dư một lần cho cả danh sách: mỗi lần gõ một chữ số là dựng lại
    // màn, tính cho từng người là duyệt lại toàn bộ sổ quỹ từng ấy lần.
    final balances = store.balances;
    // Mở từ chi tiết một người đã ngưng (vd. người đã nghỉ đang trả nợ quỹ):
    // vẫn phải có người đó trong danh sách, không thì ô trống như chưa chọn ai.
    // Giữ cả khi lỡ chọn sang người khác, để mở lại ô chọn còn chọn lại được.
    final kept = [
      for (final id in {widget.initialPlayerId, _playerId}.nonNulls)
        if (store.playerById(id) case final p? when !p.active) p,
    ];
    final players = sortedVi([...active, ...kept], (p) => p.name);
    final perHead = (_forAll && active.isNotEmpty) ? _parsed ~/ active.length : 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Nộp quỹ')),
      body: Form(
        key: _form,
        // Sửa đúng rồi thì dòng báo lỗi đỏ tự mất, không phải bấm lưu lại.
        autovalidateMode: AutovalidateMode.onUserInteractionIfError,
        // Phím Tiếp đi hết các ô trong vùng này rồi mới tới nút dưới cùng.
        // Mặc định Flutter xếp theo toạ độ trên màn: ô Ghi chú đang khuất
        // dưới bàn phím (thấp hơn nút) thì nút Cập nhật quỹ được chọn trước,
        // bàn phím cụp mà con trỏ không sang Ghi chú.
        child: FocusTraversalGroup(
          // Đang gõ ô dưới (form cuộn tới cuối) mà chạm mục phía trên: bàn
          // phím cất, form không bị kéo xuống dưới ngón tay.
          child: KeepScrollExtentOnGrow(
            // Không dùng ListView: ô bị cuộn khuất sẽ bị huỷ và Form bỏ qua.
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              // Đang lưu thì ô đang gõ thôi nhận chữ, bàn phím cất, kể cả khi
              // bấm "Cập nhật quỹ" bằng VoiceOver (không có lần chạm nào ra
              // ngoài ô): lần lưu đã lấy số lúc bấm, sửa số lúc này là mất mà
              // form vẫn báo đã cập nhật.
              child: ExcludeFocus(
                excluding: _busy,
                child: AbsorbPointer(
                  // Đang lưu thì khoá form (chỉ còn nút quay lại).
                  absorbing: _busy,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                              value: false,
                              label: Text('Một người'),
                              icon: Icon(Icons.person)),
                          ButtonSegment(
                              value: true,
                              label: Text('Tất cả (chia đều)'),
                              icon: Icon(Icons.groups)),
                        ],
                        selected: {_forAll},
                        onSelectionChanged: (s) => setState(() => _forAll = s.first),
                      ),
                      const SizedBox(height: 16),
                      if (!_forAll)
                        DropdownButtonFormField<String>(
                          initialValue: _playerId,
                          // Tên dài thì cắt "…", số dư luôn còn thấy, không tràn đè mũi tên.
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Người nộp'),
                          items: [
                            for (final p in players)
                              DropdownMenuItem(
                                value: p.id,
                                child: _PayerLabel(player: p, balance: balances[p.id] ?? 0),
                              ),
                          ],
                          onChanged: _pickPlayer,
                          validator: (v) => (!_forAll && v == null) ? 'Chọn người nộp' : null,
                        ),
                      if (_forAll)
                        Card(
                          margin: EdgeInsets.zero,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: _SplitNote(count: active.length, perHead: perHead),
                          ),
                        ),
                      const SizedBox(height: 16),
                      // Đang gõ thì thấy trọn ô và dòng gợi ý "Ví dụ: 50000, 50k, 1tr"
                      // (cả dòng báo lỗi) trên nút ghim: chọn người nộp xong con trỏ tự
                      // sang đây, Flutter chỉ cuộn cho thấy dòng con trỏ (thêm 20pt),
                      // chữ lớn trên máy nhỏ là dòng gợi ý khuất sau nút.
                      ErrorInView(
                        focusNode: _amountFocus,
                        error: null,
                        always: true,
                        child: AmountField(
                          controller: _amount,
                          focusNode: _amountFocus,
                          // Mở từ Tổng quan thì việc đầu tiên là chọn người: bật bàn
                          // phím ngay chỉ che màn rồi lại tắt khi chạm ô chọn.
                          autofocus: widget.initialPlayerId != null,
                          textInputAction: TextInputAction.next,
                          onChanged: (v) => setState(() => _parsed = v),
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _note,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(labelText: 'Ghi chú (tuỳ chọn)'),
                      ),
                      DateTile(date: _date, onChanged: (d) => setState(() => _date = d)),
                      KeepScrollExtentOnGrow.end,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      // Nút luôn thấy: nằm ngay trên bàn phím khi đang gõ, trên thanh Home khi không.
      // Ở thanh dưới của Scaffold: thanh báo hiện lúc form đang mở (lưu hỏng, kết
      // quả về muộn của việc khác) nằm trên nút, không che nút. Lời dặn "Mạng yếu…
      // Đừng tắt app." thì ở dải dưới cùng màn hình, dưới nút.
      bottomNavigationBar: PinnedBar(
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: _busy ? const ButtonSpinner() : const Icon(Icons.check),
              label: const Text('Cập nhật quỹ'),
            ),
          ),
        ),
      ),
    );
  }
}

/// Một dòng trong ô chọn người nộp: tên (cắt "…" nếu dài) và số dư hiện tại.
class _PayerLabel extends StatelessWidget {
  const _PayerLabel({required this.player, required this.balance});
  final Player player;
  final int balance;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            '${player.name}${player.active ? '' : ' (ngưng)'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        // Chữ trợ năng rất lớn: số dư không phóng quá cỡ, chừa chỗ cho tên.
        ListTrailing(MoneyText(balance)),
      ],
    );
  }
}

/// Câu chia đều của "Tất cả (chia đều)", luôn cao bằng bản dài nhất của nó
/// (có cả "mỗi người …" với số tiền nhiều chữ số).
///
/// Gõ Số tiền là câu dài ra ("…: mỗi người 5.555đ."); chữ lớn thì câu xuống
/// thêm dòng, ô Số tiền bên dưới tụt xuống ngay lúc đang gõ, dòng gợi ý "Ví dụ:
/// 50000, 50k, 1tr" khuất sau nút ghim (Flutter chỉ cuộn cho thấy dòng con
/// trỏ). Chừa sẵn chỗ thì ô đứng yên.
class _SplitNote extends StatelessWidget {
  const _SplitNote({required this.count, required this.perHead});

  /// Số người đang hoạt động.
  final int count;

  /// Mỗi người nộp (0: chưa gõ số tiền).
  final int perHead;

  String _text(String? each) => 'Số tiền sẽ chia đều cho $count người đang hoạt động'
      '${each == null ? '' : ': mỗi người $each'}.';

  @override
  Widget build(BuildContext context) {
    // Số tiền rộng nhất (toàn chữ 8), ít nhất 7 chữ số (tới 9.999.999đ mỗi
    // người): gõ thêm từng chữ số không làm câu dài hơn chỗ đã chừa.
    final widest = vnd(math.max(perHead, 8888888)).replaceAll(RegExp(r'\d'), '8');
    return Stack(
      children: [
        // Chỉ chiếm chỗ: không vẽ, không bấm được, VoiceOver không đọc.
        Visibility(
          visible: false,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: Text(_text(widest)),
        ),
        Text(_text(perHead > 0 ? vnd(perHead) : null)),
      ],
    );
  }
}

ScaffoldFeatureController<SnackBar, SnackBarClosedReason> _tell(
    ScaffoldMessengerState messenger, String text) {
  messenger.hideCurrentSnackBar();
  return messenger.showSnackBar(SnackBar(content: Text(text)));
}
