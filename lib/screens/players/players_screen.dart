import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/team_store.dart';
import '../../utils/text.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';
import 'player_detail_screen.dart';

/// Danh sách người chơi: thêm / sửa / xoá.
class PlayersScreen extends StatelessWidget {
  const PlayersScreen({super.key});

  /// Nút "Thêm". Ở tab của màn chính thì màn chính giữ nút (xem [HomeTab]).
  static Widget fab(BuildContext context) => FloatingActionButton.extended(
        heroTag: 'fab-players',
        onPressed: () => showPlayerForm(context),
        icon: const Icon(Icons.person_add),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Thêm'),
      );

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final players = _sortedForList(store.players);
    // Như Tổng quan: chữ rất lớn thì số dư xuống dòng dưới tên, đứng cuối dòng
    // thì tên dài bị bẻ giữa chữ ("Hoàng" thành "Hoà" / "ng").
    final stacked = stackListAmount(context);
    // Chừa chỗ cho nút "Thêm" (cộng cả vùng thanh Home) để nút không che dòng
    // cuối (cả dòng cuối câu hướng dẫn khi chưa có ai, chữ rất lớn).
    final bottomGap = 88 + MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      appBar: AppBar(title: Text('Người chơi (${store.activePlayers.length})')),
      floatingActionButton: HomeTab.contains(context) ? null : fab(context),
      body: players.isEmpty
          ? EmptyHint('Chưa có người chơi.\nBấm "Thêm" để tạo thành viên đầu tiên.',
              icon: Icons.people_outline, bottomGap: bottomGap)
          : ListView.builder(
              padding: EdgeInsets.only(bottom: bottomGap),
              itemCount: players.length,
              itemBuilder: (context, i) {
                final p = players[i];
                final bal = store.balanceOf(p.id);
                final sub = [
                  if (p.phone.isNotEmpty) p.phone,
                  if (!p.active) 'Ngưng hoạt động',
                  if (p.note.isNotEmpty) p.note,
                ].join(' · ');
                final detail =
                    sub.isEmpty ? null : Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis);
                final balance =
                    ListTrailing(MoneyText(bal, warnBelow: store.settings.lowBalanceThreshold));
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: p.active ? null : Colors.grey.shade300,
                    child: Text(initialOf(p.name)),
                  ),
                  title: Text(p.name,
                      style: p.active
                          ? null
                          : const TextStyle(decoration: TextDecoration.lineThrough)),
                  // Không có gì để ghi thì bỏ hẳn dòng phụ: dòng phụ rỗng vẫn làm
                  // dòng cao gấp rưỡi, tên bị đẩy lên lệch khỏi ảnh đại diện.
                  subtitle: stacked
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [AmountUnderTitle(balance), ?detail],
                        )
                      : detail,
                  trailing: stacked ? null : balance,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => PlayerDetailScreen(playerId: p.id)),
                  ),
                );
              },
            ),
    );
  }
}

/// Thứ tự trong danh sách người chơi: người đang hoạt động trước, người đã
/// ngưng xuống cuối; trong mỗi nhóm xếp theo vần tên, bỏ dấu (Đức cạnh Dũng,
/// Ánh cạnh An, không bị đẩy xuống sau Z). Emoji / ký hiệu đầu tên không tính
/// ("🌸 Lan" nằm ở vần L, đúng chữ hiện trong ảnh đại diện).
List<Player> _sortedForList(Iterable<Player> players) {
  final lead = RegExp(r'^[^\p{L}\p{N}]+', unicode: true);
  final list = sortedVi(players, (p) => p.name.replaceFirst(lead, ''));
  return [...list.where((p) => p.active), ...list.where((p) => !p.active)];
}

/// Form thêm / sửa người chơi.
Future<void> showPlayerForm(BuildContext context, {Player? player}) async {
  if (!await requireAdmin(context) || !context.mounted) return;
  final store = TeamScope.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final name = TextEditingController(text: player?.name ?? '');
  final phone = TextEditingController(text: player?.phone ?? '');
  final note = TextEditingController(text: player?.note ?? '');
  var active = player?.active ?? true;
  final form = GlobalKey<FormState>();
  var busy = false;
  String? error;

  await showDialog<void>(
    context: context,
    // Chạm vùng tối quanh hộp thoại (thói quen để cất bàn phím) chỉ cất bàn
    // phím, không đóng hộp thoại làm mất chữ đã gõ. Muốn bỏ thì bấm Huỷ.
    barrierDismissible: false,
    builder: (ctx) => keyboardAwareDialog(ctx, StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> save() async {
          if (busy || !validateAndReveal(form)) return;
          // Câu báo nói đúng tên đã gửi đi lúc bấm Lưu, không đọc lại ô nhập
          // sau khi chờ mạng.
          final saved = name.text.trim();
          setState(() {
            busy = true;
            error = null;
          });
          try {
            final sent = await waitForWrite(player == null
                ? store.repo.addPlayer(saved, phone: phone.text, note: note.text)
                : store.repo.updatePlayer(player.id, {
                    'name': saved,
                    'phone': phone.text.trim(),
                    'note': note.text.trim(),
                    'active': active,
                  }));
            if (!ctx.mounted) return;
            Navigator.pop(ctx);
            _snack(
                messenger,
                !sent
                    ? 'Đã lưu trên máy, sẽ gửi lên khi có mạng'
                    : player == null
                        ? 'Đã thêm $saved'
                        : 'Đã lưu $saved');
          } catch (e) {
            // Báo ngay trong hộp thoại (thông báo dưới đáy màn hình bị lớp tối
            // che) và giữ nguyên chữ đã gõ để thử lại.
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
            // Cuộn được: bàn phím chiếm gần nửa màn iPhone SE, các ô không bị
            // dồn xuống nằm dưới hàng nút Huỷ / Lưu.
            scrollable: true,
            title: Text(player == null ? 'Thêm người chơi' : 'Sửa người chơi'),
            content: Form(
              key: form,
              autovalidateMode: AutovalidateMode.onUserInteractionIfError,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Hay mở hộp thoại này chỉ để cho một người tạm nghỉ, nên
                  // công tắc nằm ngay trên cùng.
                  if (player != null) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Đang hoạt động'),
                      subtitle: const Text('Tắt nếu tạm nghỉ, sẽ không bị chia tiền chung'),
                      value: active,
                      // Đang lưu thì khoá mọi ô: sửa lúc này không được gửi đi
                      // mà hộp thoại vẫn đóng như đã lưu.
                      onChanged: busy ? null : (v) => setState(() => active = v),
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextFormField(
                    controller: name,
                    enabled: !busy,
                    // Thêm mới thì gõ tên luôn; sửa thì không bật sẵn bàn phím
                    // che mất công tắc và các ô khác.
                    autofocus: player == null,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Tên *'),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Nhập tên' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: phone,
                    enabled: !busy,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'Số điện thoại / Zalo'),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: note,
                    enabled: !busy,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(labelText: 'Ghi chú'),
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

void _snack(ScaffoldMessengerState messenger, String text) {
  // Lệnh ghi xong muộn (mạng yếu): lúc đó app có thể đã đóng màn hình.
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
