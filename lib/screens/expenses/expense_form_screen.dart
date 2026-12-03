import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/settlement.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/slow_save_bar.dart';

/// Thêm / sửa chi phí khác.
class ExpenseFormScreen extends StatefulWidget {
  const ExpenseFormScreen({super.key, this.expense});
  final Expense? expense;

  @override
  State<ExpenseFormScreen> createState() => _ExpenseFormScreenState();
}

class _ExpenseFormScreenState extends State<ExpenseFormScreen> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _amount;
  late final TextEditingController _note;
  late DateTime _date;
  late bool _forAll;
  late Set<String> _selected;

  /// Người có trong chi phí lúc mở form (để vẫn hiện chip của người đã ngưng
  /// sau khi bỏ chọn, lỡ tay còn chọn lại được).
  late final Set<String> _initialIds;
  int _parsed = 0;
  bool _busy = false;

  /// Dòng báo "chưa chọn ai" ở cuối khối chọn người.
  final _noneChosenError = GlobalKey();

  /// Lời dặn "mạng yếu, đừng tắt app" của lần lưu đang chờ, hiện lúc form còn
  /// mở (null: không có), và tên chi phí đang lưu: người dùng rời form lúc lời
  /// dặn còn đó thì đổi chữ ngay tại chỗ, ghi rõ chi phí nào (xem [dispose]).
  SlowSave? _slowNote;
  String _slowTitle = '';

  /// Mã chi phí lấy MỘT lần khi mở form: lưu lại sau một lần tưởng lỗi (mạng
  /// chậm) thì ghi đè đúng chi phí đó, không thành hai chi phí trừ tiền hai lần.
  late final String _id = widget.expense?.id ?? TeamScope.of(context).repo.newExpenseId();
  late final DateTime _createdAt = widget.expense?.createdAt ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    final e = widget.expense;
    _title = TextEditingController(text: e?.title ?? '');
    _amount = TextEditingController(text: e == null ? '' : e.amount.toString());
    _note = TextEditingController(text: e?.note ?? '');
    _date = e?.date ?? DateTime.now();
    _forAll = e?.isForEveryone ?? true;
    _selected = {...?e?.playerIds};
    _initialIds = {...?e?.playerIds};
    _parsed = e?.amount ?? 0;
  }

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _note.dispose();
    // Rời form khi lần lưu còn chưa vào máy: ở màn khác câu "Mạng yếu… Đừng tắt
    // app." trơn không nói việc nào đang lưu (trông như việc đang làm ở màn đó
    // lưu chậm). Đổi ngay tại chỗ thành câu ghi rõ chi phí nào, vẫn để tới khi
    // có kết quả. Không tắt rồi hiện lại: kết quả về đúng lúc đó vẫn thay được
    // lời dặn (lần lưu đã có kết quả thì đổi chữ không còn tác dụng gì).
    _slowNote?.text = _namedSlow(_slowTitle);
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final title = _title.text.trim();
    final amount = parseAmount(_amount.text);
    if (!validateAndReveal(_form)) {
      // Chỉ thiếu người chịu tiền: validateAndReveal đưa ĐẦU khối chọn người lên
      // gần mép trên, danh sách dài (nhiều người, chữ lớn) thì dòng báo lỗi ở
      // cuối khối vẫn khuất, bấm Lưu như không có gì xảy ra.
      if (title.isNotEmpty && amount > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _revealNoneChosen());
      }
      return;
    }
    // Phòng hờ: các ô đã kiểm ở trên, nhưng không bao giờ lưu chi phí rỗng / 0đ.
    if (title.isEmpty || amount <= 0 || (!_forAll && _selected.isEmpty)) return;
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final slow = SlowSaves.of(context);
    setState(() => _busy = true);
    _slowNote = null;
    SlowSave? note;
    try {
      // Tính tiền trên số liệu Firestore lúc lưu (máy chủ, mất mạng thì bộ nhớ
      // máy) rồi ghi một lượt, không phải giao dịch: mất mạng ở sân thì vẫn ghi
      // vào máy và tự gửi khi có mạng. Chỉ chờ máy chủ có hạn, không để nút quay
      // và khoá form mãi. Lưu lại thì ghi đè đúng chi phí này (cùng mã), không
      // trừ tiền hai lần.
      //
      // Chỉ báo "đã lưu trên máy" và đóng form khi chi phí ĐÃ vào bộ nhớ máy.
      // Sóng yếu thì việc lưu còn xếp hàng / đang đọc máy chủ, quá 8 giây mà
      // chưa ghi gì: đóng form lúc này thì danh sách chưa có chi phí (người
      // dùng nhập lại, thành hai lần trừ tiền), tắt app là mất. Nên giữ form
      // (khoá, nút quay), báo mạng yếu và chờ tiếp.
      final sent = await waitForQueuedWrite(
        store.repo.queueExpenseSave(Expense(
          id: _id,
          title: title,
          amount: amount,
          date: _date,
          playerIds: _forAll ? const [] : _selected.toList(),
          note: _note.text.trim(),
          createdAt: _createdAt,
        )),
        onSlow: () => note = _tellSlow(slow, title),
      );
      _tell(messenger, sent ? 'Đã lưu chi phí' : savedOnDevice);
      _closeIfCurrent();
    } catch (e) {
      // Báo cả khi người dùng đã rời màn: không được lỗi mà im lặng. Form còn
      // mở thì thanh báo nằm trên nút Lưu (xem [PinnedBar]): bấm lại ngay được.
      _tell(messenger, 'Không lưu được: ${friendlyError(e)}');
      if (mounted) setState(() => _busy = false);
    } finally {
      // Có kết quả rồi (đã vào máy hay hỏng): lời dặn đừng tắt app hết đúng,
      // câu báo kết quả ở trên thay nó ngay trong khung hình này.
      note?.end();
    }
  }

  /// Dặn mạng yếu, chưa lưu xong vào máy, đừng tắt app: ở dải dưới cùng màn
  /// hình (xem [SlowSaveBar]), dưới hàng nút Lưu (nút vẫn quay, không bị che),
  /// tới khi có kết quả, kể cả khi người dùng đã quay ra danh sách trong lúc
  /// chờ. Lúc đó lời dặn ghi rõ chi phí nào: ở màn khác, "mạng yếu" trơn trông
  /// như việc đang làm ở màn đó lưu chậm.
  SlowSave _tellSlow(SlowSaves slow, String title) {
    // Đã bấm quay lại trước lúc này (form đang trượt ra hay đã đóng).
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return slow.begin(_namedSlow(title));
    }
    _slowTitle = title;
    return _slowNote = slow.begin();
  }

  /// Lời dặn ghi rõ chi phí nào. Tên quá dài thì cắt bớt: dải dặn chỉ có vài
  /// dòng, tên dài đẩy mất chữ "Đừng tắt app." ở cuối.
  static String _namedSlow(String title) {
    final chars = title.characters;
    final name = chars.length > 24 ? '${chars.take(23)}…' : title;
    return 'Chi phí "$name": '
        '${savingSlowly.substring(0, 1).toLowerCase()}${savingSlowly.substring(1)}';
  }

  /// Đóng form sau khi lưu, trừ khi người dùng đã tự bấm quay lại trong lúc
  /// chờ (pop thêm lần nữa là đóng nhầm màn bên dưới).
  void _closeIfCurrent() {
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  /// Đưa dòng báo "chưa chọn ai" xuống sát mép dưới vùng cuộn: thấy cả lỗi lẫn
  /// các chip ngay phía trên nó. Dòng lỗi nằm DƯỚI các chip, nên lúc tick người
  /// cho hết lỗi thì không chip nào bị xô dịch dưới ngón tay.
  void _revealNoneChosen() {
    final error = _noneChosenError.currentContext;
    if (error == null || !error.mounted) return;
    final position = Scrollable.of(error).position;
    // Dừng lần cuộn validateAndReveal vừa bắt đầu (về đầu khối), kẻo nó chạy
    // tiếp và đẩy dòng lỗi ra khỏi màn khi chỗ cần cuộn trùng chỗ đang đứng.
    position.jumpTo(position.pixels);
    Scrollable.ensureVisible(error,
        alignment: 1, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final active = store.activePlayers;
    final activeIds = {for (final p in active) p.id};
    // Người đã ngưng (hay đã bị xoá) mà vẫn nằm trong chi phí vẫn bị trừ tiền
    // khi lưu: phải có chip để thấy và bỏ chọn được.
    final others = [
      for (final id in {..._initialIds, ..._selected})
        if (!activeIds.contains(id))
          store.playerById(id) ??
              Player(id: id, name: store.playerName(id), active: false, createdAt: DateTime(2000)),
    ];
    // Bỏ các dòng của chính chi phí này (lần lưu trước, kể cả lần lưu dở).
    final commonAvail = store.commonFundExcluding(_id);
    final noneChosen = !_forAll && _selected.isEmpty;
    final preview = Settlement.computeExpense(
      expense: Expense(
        id: _id,
        title: '',
        amount: _parsed,
        date: _date,
        playerIds: _forAll ? const [] : _selected.toList(),
        createdAt: DateTime.now(),
      ),
      allActivePlayerIds: active.map((p) => p.id).toList(),
      commonFundAvailable: commonAvail,
    );
    final perHead = preview.perPlayer.values.isEmpty
        ? 0
        : preview.perPlayer.values.reduce((a, b) => a > b ? a : b);

    return Scaffold(
      appBar: AppBar(title: Text(widget.expense == null ? 'Thêm chi phí' : 'Sửa chi phí')),
      body: Form(
        key: _form,
        // Sửa đúng rồi thì dòng báo lỗi đỏ tự mất, không phải bấm lưu lại.
        autovalidateMode: AutovalidateMode.onUserInteractionIfError,
        // Phím Tiếp đi hết các ô trong vùng này rồi mới tới nút Lưu dưới cùng.
        // Mặc định Flutter xếp theo toạ độ trên màn: chữ lớn, ô kế tiếp bị đẩy
        // xuống dưới mép nút (dòng báo lỗi, bàn phím) thì nút được chọn trước,
        // bàn phím cụp mà con trỏ không sang ô kế tiếp.
        child: FocusTraversalGroup(
          // Đang gõ Ghi chú (form cuộn tới cuối) mà chạm chip người phía trên:
          // bàn phím cất, form không bị kéo xuống dưới ngón tay.
          child: KeepScrollExtentOnGrow(
            // Không dùng ListView: danh sách người dài thì ô Tên / Số tiền bị
            // cuộn khuất, ListView huỷ chúng và Form bỏ qua → lưu chi phí rỗng.
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              // Đang lưu thì ô đang gõ thôi nhận chữ, bàn phím cất, kể cả khi
              // bấm Lưu bằng VoiceOver (không có lần chạm nào ra ngoài ô): lần
              // lưu đã lấy giá trị lúc bấm, gõ thêm là mất mà form báo đã lưu.
              child: ExcludeFocus(
                excluding: _busy,
                child: AbsorbPointer(
                  // Đang lưu thì khoá form (chỉ còn nút quay lại).
                  absorbing: _busy,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextFormField(
                        controller: _title,
                        autofocus: widget.expense == null,
                        textCapitalization: TextCapitalization.sentences,
                        // Phím Return sang ngay ô Số tiền.
                        textInputAction: TextInputAction.next,
                        decoration:
                            const InputDecoration(labelText: 'Tên chi phí * (VD: Mua bóng)'),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Nhập tên chi phí' : null,
                      ),
                      const SizedBox(height: 12),
                      AmountField(
                        controller: _amount,
                        // Sau Số tiền là các lựa chọn bấm (ngày, cách chia) và khung
                        // Dự tính: Xong để cất bàn phím cho thấy chúng, không nhảy
                        // thẳng xuống Ghi chú.
                        textInputAction: TextInputAction.done,
                        onChanged: (v) => setState(() => _parsed = v),
                      ),
                      DateTile(date: _date, onChanged: (d) => setState(() => _date = d)),
                      const SizedBox(height: 8),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                              value: true,
                              label: Text('Tất cả mọi người'),
                              icon: Icon(Icons.groups)),
                          ButtonSegment(
                              value: false,
                              label: Text('Chọn người'),
                              icon: Icon(Icons.checklist)),
                        ],
                        selected: {_forAll},
                        onSelectionChanged: (s) => setState(() => _forAll = s.first),
                      ),
                      // Từ đây xuống cuối dài ngắn theo cách chia (cả khối chip hay
                      // một dòng), khung Dự tính, dòng báo lỗi: đang cuộn xuống mà
                      // bấm "Tất cả mọi người" thì phần này không được ngắn đi ngay,
                      // kéo cả form về và nút vừa bấm trượt khỏi ngón tay.
                      KeepScrollExtent(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 8),
                            if (_forAll)
                              Text(
                                'Chia cho ${active.length} người đang hoạt động, ưu tiên trừ '
                                'quỹ chung (đang có ${vnd(commonAvail)}).',
                                style: Theme.of(context).textTheme.bodySmall,
                              )
                            else
                              // Bắt buộc chọn người: báo lỗi ngay dưới danh sách (bấm
                              // Lưu thì cuộn tới), không hiện snack đè lên nút Lưu.
                              FormField<Set<String>>(
                                validator: (_) => _selected.isEmpty
                                    ? 'Chọn ít nhất một người, hoặc chọn "Tất cả mọi người"'
                                    : null,
                                builder: (field) => Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Chip được chọn không thêm dấu ✓: dấu ✓ làm chip
                                    // rộng ra, hàng chip xếp lại, chip vừa bấm (hay các
                                    // chip sau nó) nhảy khỏi chỗ ngón tay, bấm nhanh lần
                                    // nữa là trúng người khác. Chip được chọn vẫn rõ nhờ
                                    // nền tô màu và bộ đếm n/N.
                                    ChipTheme(
                                      data:
                                          ChipTheme.of(context).copyWith(showCheckmark: false),
                                      child: PlayerMultiSelect(
                                        players: [...active, ...others],
                                        selected: _selected,
                                        balances: store.balances,
                                        onChanged: (s) {
                                          setState(() => _selected = s);
                                          field.didChange(s);
                                        },
                                      ),
                                    ),
                                    if (field.hasError)
                                      Padding(
                                        key: _noneChosenError,
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          field.errorText!,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                  color: Theme.of(context).colorScheme.error),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            const SizedBox(height: 12),
                            if (_parsed > 0)
                              Card(
                                margin: EdgeInsets.zero,
                                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text('Dự tính',
                                          style: TextStyle(fontWeight: FontWeight.bold)),
                                      // Chưa tick ai thì chưa chia được: đừng hiện số
                                      // như chia cho tất cả (bấm Lưu sẽ bị chặn).
                                      if (noneChosen)
                                        const Text('• Chưa chọn ai')
                                      else ...[
                                        if (preview.commonUsed > 0)
                                          Text('• Quỹ chung trả: ${vnd(preview.commonUsed)}'),
                                        if (preview.perPlayer.isNotEmpty)
                                          Text('• Mỗi người trừ: ~${vnd(perHead)} '
                                              '(${preview.perPlayer.length} người)'),
                                        if (preview.perPlayer.isEmpty && preview.commonUsed > 0)
                                          const Text('• Quỹ chung đủ trả, không ai bị trừ'),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _note,
                              textCapitalization: TextCapitalization.sentences,
                              textInputAction: TextInputAction.done,
                              decoration: const InputDecoration(labelText: 'Ghi chú'),
                            ),
                          ],
                        ),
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
      // Nút luôn thấy: nằm ngay trên bàn phím khi đang gõ, trên thanh Home khi không.
      // Ở thanh dưới của Scaffold: thanh báo hiện lúc form đang mở (lưu hỏng) nằm
      // trên nút, không che nút / vòng quay (xem [PinnedBar]); lời dặn mạng yếu
      // nằm ở dải dưới cùng, dưới nút (xem [SlowSaveBar]).
      bottomNavigationBar: PinnedBar(
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: _busy ? const ButtonSpinner() : const Icon(Icons.check),
              label: const Text('Lưu & trừ quỹ'),
            ),
          ),
        ),
      ),
    );
  }
}

void _tell(ScaffoldMessengerState messenger, String text) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));
