import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/models.dart';
import '../../services/share_service.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/common.dart';

/// Chọn thông tin muốn chia sẻ lên Zalo, xem trước rồi gửi.
class ShareScreen extends StatefulWidget {
  const ShareScreen({super.key, this.session});
  final Session? session;

  @override
  State<ShareScreen> createState() => _ShareScreenState();
}

class _ShareScreenState extends State<ShareScreen> {
  bool _balances = true;
  bool _low = true;
  bool _common = true;
  bool _session = false;
  bool _bank = true;
  bool _qrImage = false;
  String? _sessionId;
  final _extra = TextEditingController();

  /// Số buổi gần nhất hiện trong ô chọn buổi.
  static const _recentSessions = 20;

  static const _balancesIncludes = 'Gồm cả danh sách sắp hết quỹ và quỹ chung';

  @override
  void initState() {
    super.initState();
    if (widget.session != null) {
      _session = true;
      _sessionId = widget.session!.id;
      _balances = false;
      _low = false;
      _common = false;
    }
  }

  @override
  void dispose() {
    _extra.dispose();
    super.dispose();
  }

  /// Buổi chọn sẵn khi tích "Tổng kết buổi chơi": buổi ĐÃ CHỐT gần nhất, tức
  /// buổi vừa chơi xong. Buổi mới nhất thường là buổi sắp tới còn đang vote,
  /// tổng kết của nó chỉ là số dự kiến.
  static Session? _defaultSession(List<Session> all) =>
      all.where((s) => s.status == SessionStatus.closed).firstOrNull ?? all.firstOrNull;

  /// Buổi đang chọn. Buổi đã bị xoá (ở máy khác) thì quay về buổi chọn sẵn.
  Session? _selectedSession(List<Session> all) =>
      all.where((s) => s.id == _sessionId).firstOrNull ?? _defaultSession(all);

  /// Báo cáo số dư / nhắc nạp quỹ tự ghi số tài khoản ngay dưới danh sách cần
  /// nạp thêm khi có người thiếu quỹ (xem ShareService), thêm mục chuyển
  /// khoản nữa là lặp.
  bool _bankInReport(TeamStore store) =>
      (_balances || _low) &&
      store.lowBalancePlayers.isNotEmpty &&
      store.settings.bankInfo.trim().isNotEmpty;

  String _build(TeamStore store, Session? session) {
    final parts = <String>[];
    if (_extra.text.trim().isNotEmpty) parts.add(_extra.text.trim());
    if (_session && session != null) parts.add(ShareService.sessionReport(store, session));
    if (_balances) {
      // Đã gồm quỹ chung và danh sách cần nạp thêm: không thêm hai mục đó nữa,
      // tin gửi lên nhóm khỏi lặp lại.
      parts.add(ShareService.balanceReport(store));
    } else {
      if (_low) parts.add(ShareService.lowBalanceReport(store));
      if (_common) parts.add(ShareService.commonFundReport(store));
    }
    if (_bank && !_bankInReport(store)) {
      final b = ShareService.bankInfo(store);
      if (b.isNotEmpty) parts.add(b);
    }
    return parts.join('\n\n');
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    // Thanh báo thường: hàng nút ở thanh dưới (xem [PinnedBar]) nên thanh báo
    // nằm trên hàng nút, bấm Chia sẻ ngay sau đó vẫn trúng nút.
    showSnack(context, 'Đã sao chép, dán vào Zalo');
  }

  /// Nhãn một buổi trong ô chọn: đủ để phân biệt hai buổi cùng ngày hay hai
  /// buổi cùng mở vote ("[B1] Thứ năm 03/12 18:00 · Sân Cầu Giấy").
  static String _sessionLabel(Session s) {
    final tag = s.status == SessionStatus.voting && s.codeLabel.isNotEmpty
        ? '[${s.codeLabel}] '
        : '';
    final hm = '${s.date.hour.toString().padLeft(2, '0')}:'
        '${s.date.minute.toString().padLeft(2, '0')}';
    final what = s.title.isNotEmpty ? s.title : s.location;
    return '$tag${fmtWeekday(s.date)} $hm${what.isEmpty ? '' : ' · $what'}';
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final all = store.sessions;
    // Bản đang hiện ở màn chi tiết (gồm lần sửa chưa lưu xong): tin gửi đi và
    // bản xem trước khớp với tab Tổng kết.
    final picked = _selectedSession(all);
    final selected = picked == null ? null : store.sessionView(picked.id) ?? picked;
    final text = _build(store, selected);
    // Buổi đang chọn luôn có trong danh sách, kể cả buổi cũ ngoài 20 buổi gần
    // nhất (mở Chia sẻ từ một buổi cũ): không thì ô chọn trống trơn.
    final sessions = all.take(_recentSessions).toList();
    if (selected != null && !sessions.any((s) => s.id == selected.id)) {
      sessions.add(selected);
    }
    final bank = store.settings.bankInfo.trim();
    final bankInReport = _bankInReport(store);

    return Scaffold(
      appBar: AppBar(title: const Text('Chia sẻ lên Zalo')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          // Dòng phụ của mọi mục ghi cố định, không hiện / ẩn theo mục
          // khác: chữ hiện ra hay mất đi làm các mục dưới nhảy chỗ (chữ lớn
          // nhảy cả trăm điểm), chạm tiếp là trúng nhầm mục khác.
          CheckboxListTile(
            value: _balances,
            onChanged: (v) => setState(() => _balances = v!),
            title: const Text('Số dư tất cả người chơi'),
            // Cũng là lý do hai mục ngay dưới bị khoá khi tích mục này.
            subtitle: const Text(_balancesIncludes),
          ),
          // Hai mục dưới đã nằm sẵn trong báo cáo số dư: hiện tích sẵn và
          // khoá lại để nội dung không lặp.
          CheckboxListTile(
            value: _balances || _low,
            onChanged: _balances ? null : (v) => setState(() => _low = v!),
            title: Text('Danh sách sắp hết quỹ (${store.lowBalancePlayers.length})'),
          ),
          CheckboxListTile(
            value: _balances || _common,
            onChanged: _balances ? null : (v) => setState(() => _common = v!),
            title: Text('Quỹ chung (${vnd(store.commonFund)})'),
          ),
          CheckboxListTile(
            value: _session && selected != null,
            onChanged: all.isEmpty
                ? null
                : (v) => setState(() {
                      _session = v!;
                      _sessionId ??= _defaultSession(all)?.id;
                    }),
            title: const Text('Tổng kết buổi chơi'),
            // Ô chọn buổi luôn nằm sẵn: chưa tích thì mờ, chạm vào là tích
            // luôn mục này.
            subtitle: selected == null
                ? null
                : DropdownButton<String>(
                    isExpanded: true,
                    value: selected.id,
                    items: [
                      for (final s in sessions)
                        DropdownMenuItem(
                          value: s.id,
                          child: Text(_sessionLabel(s),
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: _session ? (v) => setState(() => _sessionId = v) : null,
                  ),
          ),
          CheckboxListTile(
            value: bank.isNotEmpty && (_bank || bankInReport),
            onChanged: bank.isEmpty || bankInReport
                ? null
                : (v) => setState(() => _bank = v!),
            title: const Text('Thông tin chuyển khoản'),
            subtitle: Text(bank.isEmpty
                ? 'Chưa có, nhập ở Cài đặt › QR & thông tin chuyển khoản'
                : 'Tự kèm dưới danh sách cần nạp thêm khi có người thiếu quỹ'),
          ),
          CheckboxListTile(
            value: _qrImage,
            onChanged: store.settings.qrImageBase64 == null
                ? null
                : (v) => setState(() => _qrImage = v!),
            title: const Text('Đính kèm ảnh QR'),
            subtitle: store.settings.qrImageBase64 == null
                ? const Text('Chưa có ảnh QR')
                : null,
          ),
          // Bản xem trước (và ô lời nhắn) dài ngắn theo các mục tích ở trên:
          // đang cuộn xuống đọc mà bỏ tích một mục thì nó không được ngắn đi
          // ngay dưới ngón tay, kéo cả danh sách về.
          KeepScrollExtent(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: TextField(
                    controller: _extra,
                    textCapitalization: TextCapitalization.sentences,
                    minLines: 1,
                    maxLines: 4,
                    decoration:
                        const InputDecoration(labelText: 'Lời nhắn thêm (tuỳ chọn)'),
                    // Lúc gõ, cuộn tới mức thấy luôn tiêu đề "Xem trước" và
                    // một, hai dòng đầu bản xem trước (dòng đầu chính là lời
                    // nhắn đang gõ). Mặc định chỉ cuộn vừa đủ ô nhập: phần đổi
                    // theo chữ gõ nằm khuất dưới thanh nút và bàn phím. Máy
                    // nhỏ chữ lớn không đủ chỗ thì ô nhập lên sát mép trên,
                    // nhường chỗ cho bản xem trước.
                    scrollPadding: EdgeInsets.fromLTRB(
                        20, 16, 20, 48 + MediaQuery.textScalerOf(context).scale(60)),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child:
                      Text('Xem trước', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(text.isEmpty ? '(Chưa chọn nội dung)' : text),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      // Nút chính luôn thấy được: bản xem trước có khi dài vài màn hình, và lúc
      // gõ lời nhắn thì thanh nút nằm ngay trên bàn phím. Ở thanh dưới của
      // Scaffold (xem [PinnedBar]): mọi thanh báo hiện lúc màn này đang mở (của
      // màn này, kết quả về muộn của việc khác) nằm trên hàng nút, không che nút.
      bottomNavigationBar: PinnedBar(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(height: 1),
            SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: text.isEmpty ? null : () => _copy(text),
                      icon: const Icon(Icons.copy),
                      label: const Text('Sao chép'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: text.isEmpty && !_qrImage
                          ? null
                          : () {
                              if (_qrImage && store.settings.qrImageBase64 != null) {
                                ShareService.shareImageBase64(
                                  context,
                                  store.settings.qrImageBase64!,
                                  fileName: 'qr-quy-pickleball.jpg',
                                  text: text,
                                );
                              } else {
                                ShareService.shareText(context, text);
                              }
                            },
                      icon: const Icon(Icons.share),
                      label: const Text('Chia sẻ'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
