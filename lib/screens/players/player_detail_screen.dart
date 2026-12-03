import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/share_service.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';
import '../../widgets/slow_save_bar.dart';
import '../dashboard_screen.dart';
import '../fund/deposit_screen.dart';
import 'players_screen.dart';

/// Chi tiết một người chơi: số dư, lịch sử, nộp quỹ, điều chỉnh, xoá.
class PlayerDetailScreen extends StatelessWidget {
  const PlayerDetailScreen({super.key, required this.playerId});
  final String playerId;

  /// Người đang được xoá (việc xoá vẫn chạy khi đã ẩn hộp chờ): không cho xoá
  /// lần hai trong lúc lần đầu chưa xong.
  static final Set<String> _deleting = {};

  Future<void> _adjust(BuildContext context) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    final store = TeamScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final who = store.playerById(playerId);
    final amount = TextEditingController();
    final note = TextEditingController();
    var minus = false;
    var busy = false;
    String? error;
    final form = GlobalKey<FormState>();
    await showDialog<void>(
      context: context,
      // Chạm vùng tối để cất bàn phím không được đóng mất hộp thoại: số tiền
      // đang gõ sẽ bị bỏ mà không báo gì.
      barrierDismissible: false,
      builder: (ctx) => keyboardAwareDialog(ctx, StatefulBuilder(
        builder: (ctx, setState) {
          Future<void> save() async {
            if (busy || !validateAndReveal(form)) return;
            // Chụp lại lúc bấm Lưu: số ghi vào sổ quỹ và câu báo phải cùng một
            // dấu, không đọc lại nút Cộng / Trừ sau khi chờ mạng.
            final v = parseAmount(amount.text);
            final subtract = minus;
            setState(() {
              busy = true;
              error = null;
            });
            try {
              final sent = await waitForWrite(store.repo.adjust(
                playerId: playerId,
                amount: subtract ? -v : v,
                note: note.text.trim(),
              ));
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              _snack(
                  messenger,
                  !sent
                      ? 'Đã lưu trên máy, sẽ gửi lên khi có mạng'
                      : subtract
                          ? 'Đã trừ ${vnd(v)} khỏi số dư${who == null ? '' : ' của ${who.name}'}'
                          : 'Đã cộng ${vnd(v)} vào số dư${who == null ? '' : ' của ${who.name}'}');
            } catch (e) {
              // Báo ngay trong hộp thoại và giữ số đã gõ để thử lại.
              if (ctx.mounted) {
                setState(() {
                  busy = false;
                  error = friendlyError(e);
                });
              }
            }
          }

          return PopScope(
            canPop: !busy,
            child: AlertDialog(
              // Cuộn được: lúc ô "Lý do" mở bàn phím chữ, iPhone SE không còn
              // đủ chỗ, ô bị đè dưới hàng nút.
              scrollable: true,
              title: const Text('Điều chỉnh số dư'),
              content: Form(
                key: form,
                autovalidateMode: AutovalidateMode.onUserInteractionIfError,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (who != null) ...[
                      // Tên đầy đủ: thanh tiêu đề trang chi tiết thường đã cắt
                      // mất phần tên cuối.
                      Text('${who.name} · đang có ${vnd(store.balanceOf(playerId))}'),
                      const SizedBox(height: 12),
                    ],
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('Cộng (+)')),
                        ButtonSegment(value: true, label: Text('Trừ (−)')),
                      ],
                      selected: {minus},
                      // Đang lưu thì khoá mọi ô: đổi lúc này không được gửi đi
                      // mà hộp thoại vẫn đóng như đã lưu.
                      onSelectionChanged: busy ? null : (s) => setState(() => minus = s.first),
                    ),
                    const SizedBox(height: 12),
                    AmountField(
                      controller: amount,
                      autofocus: true,
                      enabled: !busy,
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: note,
                      enabled: !busy,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(labelText: 'Lý do'),
                      // Phím Xong ở ô cuối (dưới nó không còn gì để chọn) lưu luôn,
                      // như bấm "Lưu".
                      onFieldSubmitted: (_) => save(),
                    ),
                    if (error != null) DialogError(error!),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.pop(ctx),
                  child: const Text('Huỷ'),
                ),
                FilledButton(
                  onPressed: busy ? null : save,
                  child: busy ? const ButtonSpinner() : const Text('Lưu'),
                ),
              ],
            ),
          );
        },
      )),
    );
  }

  /// Xoá người chơi. Việc này còn tính lại mọi buổi / chi phí có tên người đó,
  /// có thể mất vài giây tới cả phút (mạng yếu ở sân), nên hiện hộp chờ không
  /// tắt được để không ai tưởng đã xong rồi bấm xoá lần nữa.
  ///
  /// Như mọi lệnh xoá khác: máy chủ nhận trong 8 giây thì báo đã xoá; quá 8
  /// giây mà mọi bước đã vào bộ nhớ máy (mất mạng) thì đóng hộp, báo "đã xoá
  /// trên máy"; còn chưa vào máy (sóng yếu) thì dặn đừng tắt app (trong hộp
  /// chờ, ẩn hộp rồi thì ở dải dưới cùng màn hình, xem [SlowSaveBar]), chờ tiếp.
  Future<void> _delete(BuildContext context, Player player) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    final ok = await confirm(
      context,
      'Xoá ${player.name}?',
      message: 'Toàn bộ lịch sử giao dịch của người này sẽ bị xoá. '
          'Nếu chỉ tạm nghỉ, hãy tắt "Đang hoạt động" thay vì xoá.',
    );
    if (!ok || !context.mounted) return;
    if (!_deleting.add(player.id)) {
      // Thanh báo thường: lời dặn đừng tắt app của lần xoá đầu (nếu đang dặn)
      // nằm ở dải dưới cùng, câu này không cất mất nó.
      showSnack(context, 'Đang xoá ${player.name}, chờ xong đã');
      return;
    }
    final repo = TeamScope.of(context).repo;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final slowSaves = SlowSaves.of(context);
    final page = ModalRoute.of(context);
    late final DialogRoute<void> progress;
    var left = false; // đã rời trang chi tiết (ẩn hộp chờ hoặc xoá xong)
    // Quá 8 giây mà các bước xoá còn chưa vào máy, chưa có kết quả: dặn đừng
    // tắt app. Hộp chờ còn mở thì hộp tự dặn (chỗ chừa sẵn, nút "Ẩn đi" đứng
    // yên); dải dưới cùng màn hình chỉ hiện khi đã ẩn hộp: hiện lúc hộp còn mở
    // là cả phần màn hình của hộp ngắn lại, hộp nhảy lên dưới ngón tay.
    var unsaved = false;
    SlowSave? note;

    // Đóng đúng route của mình, không phải route nào đang nằm trên cùng.
    void close(Route<dynamic>? route) {
      if (route == null) return;
      if (route.isCurrent) {
        nav.pop();
      } else if (route.isActive) {
        nav.removeRoute(route);
      }
    }

    // Rời trang chi tiết (người đã xoá thì trang không còn gì để xem).
    void leave() {
      if (left) return;
      left = true;
      close(progress);
      close(page);
      if (unsaved) note ??= slowSaves.begin();
    }

    // Xong khi quá 8 giây mà các bước xoá còn chưa vào bộ nhớ máy.
    final slow = Completer<void>();
    progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      // "Ẩn đi": về danh sách, việc xoá vẫn chạy tiếp và báo khi xong.
      builder: (_) => _DeletingDialog(onHide: leave, slow: slow.future),
    );
    unawaited(nav.push(progress));

    // Lỗi (trước hay sau khi đã báo "trên máy"): báo rõ, cho xoá lại. Người
    // chơi chưa bị xoá (Firestore trả lại khi máy chủ từ chối) thì còn xoá lại.
    void failed(Object e) {
      _deleting.remove(player.id);
      _snack(messenger, 'Xoá ${player.name} chưa xong: ${friendlyError(e)}');
    }

    // Mọi bước (xoá người, gỡ khỏi các buổi / chi phí rồi tính lại) đi qua hàng
    // đợi lưu: mất mạng thì chỉ vài giây là đã nằm hết trong bộ nhớ máy, tắt
    // app cũng không mất, chỉ máy chủ là chưa nhận.
    final sent = repo.queuePlayerDelete(player.id);
    try {
      final acked = await waitForQueuedWrite(sent, onSlow: () {
        slow.complete();
        unsaved = true;
        // Đã bấm "Ẩn đi": dặn ở dải dưới cùng màn hình tới khi mọi bước xoá đã
        // vào máy; câu báo khác (vd. "Đang xoá X" khi bấm xoá lại) không cất nó.
        if (left) note ??= slowSaves.begin();
      });
      unsaved = false;
      leave();
      if (acked) {
        _deleting.remove(player.id);
        _snack(messenger, 'Đã xoá ${player.name} và tính lại tiền các buổi liên quan');
        return;
      }
      _snack(messenger, 'Đã xoá ${player.name} trên máy, sẽ gửi lên khi có mạng');
      // Máy chủ nhận hay từ chối về sau: tới lúc đó mới cho xoá lại người này;
      // từ chối thì vẫn báo (bộ báo lỗi chung chỉ báo lỗi thiếu quyền).
      unawaited(sent.acked.then<void>((_) {
        _deleting.remove(player.id);
      }, onError: failed));
    } catch (e) {
      unsaved = false;
      // Ở lại trang: nếu người chơi chưa bị xoá thì còn xoá lại được.
      if (!left) close(progress);
      failed(e);
    } finally {
      // Lệnh xoá đã có kết quả (vào máy hay hỏng): hết lời dặn đừng tắt app.
      note?.end();
    }
  }

  Future<void> _deposit(BuildContext context) async {
    // Hỏi mã quản trị TRƯỚC khi mở form: người thường không phải gõ xong số
    // tiền, ghi chú rồi mới biết là không lưu được.
    if (!await requireAdmin(context) || !context.mounted) return;
    unawaited(Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DepositScreen(initialPlayerId: playerId)),
    ));
  }

  Future<void> _deleteEntry(BuildContext context, LedgerEntry e) async {
    if (!await requireAdmin(context) || !context.mounted) return;
    if (!await confirm(context, 'Xoá giao dịch này?') || !context.mounted) return;
    final repo = TeamScope.of(context).repo;
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (!await waitForWrite(repo.deleteLedgerEntry(e.id))) {
        _snack(messenger, 'Đã xoá trên máy, sẽ gửi lên khi có mạng');
      }
    } catch (err) {
      _snack(messenger, 'Chưa xoá được: ${friendlyError(err)}');
    }
  }

  /// Xem trọn một giao dịch: dòng trong lịch sử chỉ đủ chỗ cho một dòng ghi
  /// chú, lý do điều chỉnh dài bị cắt "…".
  void _showEntry(BuildContext context, LedgerEntry e) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(e.type.label),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: MoneyText(e.amount,
                  signed: true,
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 8),
            Text(fmtDate(e.date)),
            if (e.note.isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(e.note),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Đóng')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final player = store.playerById(playerId);
    if (player == null) {
      return Scaffold(appBar: AppBar(), body: const EmptyHint('Người chơi đã bị xoá'));
    }
    final entries = store.ledgerOf(playerId);
    final bal = store.balanceOf(playerId);
    final deposited = entries
        .where((e) => e.amount > 0)
        .fold(0, (a, e) => a + e.amount);
    final spent = entries
        .where((e) => e.amount < 0)
        .fold(0, (a, e) => a + e.amount);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(player.name),
        actions: [
          IconButton(
            tooltip: 'Chia sẻ số dư',
            icon: const Icon(Icons.share),
            onPressed: () => ShareService.shareText(
              context,
              '💰 ${player.name}: số dư quỹ ${vnd(bal)}'
              '${bal < store.settings.lowBalanceThreshold ? ' ⚠️ sắp hết, nộp thêm nhé!' : ''}'
              '${store.settings.bankInfo.isNotEmpty ? '\n🏦 ${store.settings.bankInfo}' : ''}',
            ),
          ),
          IconButton(
            tooltip: 'Sửa',
            icon: const Icon(Icons.edit),
            onPressed: () => showPlayerForm(context, player: player),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'adjust') {
                await _adjust(context);
              } else if (v == 'delete') {
                await _delete(context, player);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'adjust', child: Text('Điều chỉnh số dư')),
              PopupMenuItem(value: 'delete', child: Text('Xoá người chơi')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _deposit(context),
        icon: const Icon(Icons.add_card),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Nộp quỹ'),
      ),
      body: ListView(
        // Chừa chỗ cho nút "Nộp quỹ" (cộng cả vùng thanh Home): nút không che
        // dòng cuối và nút xoá của dòng cuối.
        padding: EdgeInsets.only(bottom: 88 + MediaQuery.paddingOf(context).bottom),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  // Tên đầy đủ: trên thanh tiêu đề tên dài bị cắt mất phần cuối,
                  // đúng phần để phân biệt người này với người khác. Không giới
                  // hạn số dòng: chữ rất lớn thì xuống thêm dòng (trang cuộn
                  // được) chứ không cắt "…" mất phần cuối lần nữa.
                  Text(player.name, style: textTheme.titleLarge, textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  const Text('Số dư hiện tại'),
                  // Chữ rất lớn: thu nhỏ số cho vừa một dòng chứ không bẻ đôi
                  // con số.
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: MoneyText(bal,
                        warnBelow: store.settings.lowBalanceThreshold,
                        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold)),
                  ),
                  if (bal < store.settings.lowBalanceThreshold)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('⚠️ Dưới ${vnd(store.settings.lowBalanceThreshold)}, cần nộp thêm',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.orange.shade800)),
                    ),
                  const Divider(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: _Total(
                          label: 'Đã nộp',
                          value: vnd(deposited),
                          color: Colors.green.shade700,
                        ),
                      ),
                      Expanded(
                        child: _Total(
                          label: 'Đã chi',
                          value: vnd(-spent),
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ),
                  if (player.phone.isNotEmpty || player.note.isNotEmpty) ...[
                    const Divider(height: 24),
                    Text([player.phone, player.note].where((s) => s.isNotEmpty).join(' · '),
                        textAlign: TextAlign.center),
                  ],
                ],
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Lịch sử giao dịch', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          if (entries.isEmpty) const EmptyHint('Chưa có giao dịch'),
          for (final e in entries)
            // Chạm một dòng để xem trọn ghi chú / lý do (trong dòng chỉ hiện
            // một dòng, phần dài bị cắt).
            InkWell(
              onTap: () => _showEntry(context, e),
              child: LedgerTile(
                entry: e,
                showPlayer: false,
                onDelete: e.refId == null ? () => _deleteEntry(context, e) : null,
              ),
            ),
        ],
      ),
    );
  }
}

/// Một ô tổng (Đã nộp / Đã chi) trong thẻ số dư.
class _Total extends StatelessWidget {
  const _Total({required this.label, required this.value, required this.color});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 12), textAlign: TextAlign.center),
          // Chữ rất lớn: số dài thu nhỏ cho vừa nửa thẻ thay vì tràn ra mép.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(value, style: TextStyle(fontWeight: FontWeight.bold, color: color)),
          ),
        ],
      );
}

/// Hộp chờ lúc xoá người chơi. Không tắt được bằng chạm ra ngoài hay nút quay
/// lại; nếu lâu (người có mặt ở nhiều buổi, mạng yếu) thì hiện nút "Ẩn đi" để
/// không bị kẹt, việc xoá vẫn chạy tiếp.
class _DeletingDialog extends StatefulWidget {
  const _DeletingDialog({required this.onHide, required this.slow});
  final VoidCallback onHide;

  /// Xong khi quá 8 giây mà các bước xoá còn chưa vào bộ nhớ máy (sóng yếu,
  /// hàng đợi còn đang đọc máy chủ): chỉ lúc đó tắt app mới mất lần xoá.
  final Future<void> slow;

  @override
  State<_DeletingDialog> createState() => _DeletingDialogState();
}

class _DeletingDialogState extends State<_DeletingDialog> {
  static const _slowAfter = Duration(seconds: 6);
  Timer? _timer;
  bool _slow = false;

  /// Đã quá 8 giây mà chưa vào máy: hiện lời dặn đừng tắt app.
  bool _unsaved = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_slowAfter, () {
      if (mounted) setState(() => _slow = true);
    });
    widget.slow.then((_) {
      if (mounted) setState(() => _slow = _unsaved = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: AlertDialog(
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  SizedBox.square(
                      dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
                  SizedBox(width: 16),
                  Expanded(child: Text('Đang xoá và tính lại các buổi chơi…')),
                ],
              ),
              if (_slow) ...[
                const SizedBox(height: 16),
                const Text('Người này có mặt ở nhiều buổi, hoặc mạng đang chậm, nên cần '
                    'thêm thời gian. Có thể bấm "Ẩn đi" để làm việc khác, app vẫn xoá '
                    'tiếp và báo khi xong.'),
                const SizedBox(height: 8),
                // Chỗ chừa sẵn từ lúc hiện "Ẩn đi": lời dặn hiện ra sau (quá 8
                // giây) thì nút không nhảy dưới ngón tay. Lệnh xoá đã vào máy thì
                // hộp tự đóng, báo "đã xoá trên máy", không dặn gì.
                Visibility(
                  visible: _unsaved,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  // VoiceOver đọc ngay khi lời dặn hiện ra.
                  child: Semantics(liveRegion: true, child: const Text(savingSlowly)),
                ),
              ],
            ],
          ),
          actions: _slow
              ? [TextButton(onPressed: widget.onHide, child: const Text('Ẩn đi'))]
              : null,
        ),
      );
}

void _snack(ScaffoldMessengerState messenger, String text) {
  // Lệnh xoá / ghi xong muộn (mạng yếu): lúc đó app có thể đã đóng màn hình.
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
