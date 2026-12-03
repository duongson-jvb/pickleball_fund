import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/models.dart';
import '../../services/team_store.dart';
import '../../utils/format.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import 'session_detail_screen.dart';
import 'session_form_screen.dart';

/// Danh sách buổi chơi.
class SessionsScreen extends StatelessWidget {
  const SessionsScreen({super.key});

  /// Nút "Tạo buổi / vote". Ở tab của màn chính thì màn chính giữ nút (xem
  /// [HomeTab]).
  static Widget fab(BuildContext context) => FloatingActionButton.extended(
        heroTag: 'fab-sessions',
        onPressed: () async {
          if (!await requireAdmin(context) || !context.mounted) return;
          Navigator.push(
              context, MaterialPageRoute(builder: (_) => const SessionFormScreen()));
        },
        icon: const Icon(Icons.add),
        // Chữ rất lớn trên máy nhỏ: nút không lòi ra ngoài mép trái (xem [fabLabel]).
        label: fabLabel(context, 'Tạo buổi / vote'),
      );

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final sessions = store.sessions;
    // Chừa chỗ cho nút "Tạo buổi / vote" và thanh Home: cuộn hết thì thẻ cuối
    // (hay dòng cuối câu hướng dẫn, chữ rất lớn) nằm trên nút, không bị nút che.
    final bottomGap = 88 + MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(title: const Text('Buổi chơi')),
      floatingActionButton: HomeTab.contains(context) ? null : fab(context),
      body: sessions.isEmpty
          ? EmptyHint(
              'Chưa có buổi chơi.\nTạo buổi mới để vote người chơi, nhập tiền sân và tiền nước.',
              icon: Icons.sports_tennis_outlined,
              bottomGap: bottomGap)
          : ListView.builder(
              padding: EdgeInsets.only(bottom: bottomGap),
              itemCount: sessions.length,
              // Như màn chi tiết: thấy ngay những gì vừa sửa mà còn đang lưu (mạng
              // yếu: vài giây), không tưởng lần sửa bị mất rồi nhập lại lần nữa.
              itemBuilder: (context, i) =>
                  _SessionTile(session: store.sessionView(sessions[i].id) ?? sessions[i]),
            ),
    );
  }
}

final _timeFmt = DateFormat('HH:mm');
final _dayFmt = DateFormat('dd/MM');

/// Dấu cách không ngắt dòng: chữ lớn phải xuống dòng thì không tách "hạn"
/// khỏi giờ, hay số khỏi chữ "suất".
final _nb = String.fromCharCode(0xA0);

class _SessionTile extends StatelessWidget {
  const _SessionTile({required this.session});
  final Session session;

  /// Dòng trạng thái, điều cần thấy đầu tiên. Gọn để vừa một dòng trên iPhone
  /// SE: có giới hạn thì "5/8" (bỏ chữ "suất"), hạn vote cùng ngày chơi thì
  /// chỉ ghi giờ (ngày đã có ở tiêu đề / dòng dưới).
  static String statusLine(Session s) {
    if (s.status == SessionStatus.closed) {
      // Đếm suất (có cả người đính kèm), khớp "Người đi (N)" ở màn chi tiết.
      return 'Đã chốt ${s.seatsTaken}${_nb}suất'
          '${s.guestCount > 0 ? ' + ${s.guestCount}${_nb}khách' : ''}';
    }
    final seats = s.maxPlayers != null
        ? 'Đang vote ${s.seatsTaken}/${s.maxPlayers}'
        : 'Đang vote ${s.seatsTaken}${_nb}suất';
    if (s.voteExpired) return '$seats · hết${_nb}hạn';
    final dl = s.effectiveVoteDeadline;
    final day = DateUtils.isSameDay(dl, s.date) ? '' : '$_nb${_dayFmt.format(dl)}';
    return '$seats · hạn$_nb${_timeFmt.format(dl)}$day';
  }

  @override
  Widget build(BuildContext context) {
    final s = session;
    final voting = s.status == SessionStatus.voting;
    final st = TeamScope.of(context).settlementOf(s);
    final hasTitle = s.title.trim().isNotEmpty;
    final creator = s.createdByName.trim();
    final details = [
      // Buổi không đặt tên thì tiêu đề đã là ngày: không lặp lại.
      if (hasTitle) fmtWeekday(s.date),
      if (s.location.trim().isNotEmpty) s.location.trim(),
      if (creator.isNotEmpty) 'Tạo${_nb}bởi $creator',
    ].join(' · ');
    final money = [
      if (s.courtFee > 0) 'Sân ${vnd(s.courtFee)}',
      if (st.totalDrinks > 0) 'Nước ${vnd(st.totalDrinks)}',
    ];
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: voting ? Colors.orange.shade100 : Colors.teal.shade100,
          child: Icon(voting ? Icons.how_to_vote : Icons.sports_tennis,
              color: voting ? Colors.orange.shade800 : Colors.teal.shade800),
        ),
        // Tên buổi không cắt "…" (như dòng ngày · sân · người tạo): đây là chỗ
        // chính đọc được trọn tên (tiêu đề màn chi tiết chỉ một dòng). Chữ lớn
        // hay tên dài thì thẻ cao thêm; giới hạn cố định nào cũng cắt mất tên
        // ở một cỡ chữ nào đó.
        title: Text(
          '${voting && s.codeLabel.isNotEmpty ? '[${s.codeLabel}] ' : ''}'
          '${hasTitle ? s.title.trim() : fmtWeekday(s.date)}',
        ),
        // Ba phần: trạng thái; ngày · sân · người tạo; tiền. Trước đây là một
        // đoạn dài 4-5 dòng, trạng thái và hạn vote chìm giữa đoạn. Mỗi phần
        // xuống dòng riêng: trạng thái dài (chữ lớn, máy nhỏ) cũng không đẩy
        // mất ngày chơi, chỗ DUY NHẤT có ngày của buổi có tiêu đề; địa điểm
        // dài cũng không đẩy mất tiền. Trạng thái vốn ngắn: chữ trợ năng lớn
        // nhất cần tới 4 dòng thì cho đủ. Dòng ngày · sân · người tạo không cắt
        // "…": địa điểm dài thì thẻ cao thêm (chữ lớn cần gấp 3-4 lần số dòng).
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(statusLine(s), maxLines: 4, overflow: TextOverflow.ellipsis),
            if (details.isNotEmpty) Text(details),
            // Tiền sân / tiền nước: dòng riêng, không bao giờ bị cắt "…". Mỗi
            // khoản là một khối: hết chỗ thì cả "Nước 39.000đ" xuống dòng, chữ
            // "Nước" không bị tách khỏi số tiền của nó (trừ khi một khoản dài
            // hơn cả dòng, ở cỡ chữ trợ năng lớn nhất).
            if (money.isNotEmpty)
              Wrap(
                children: [
                  for (var i = 0; i < money.length; i++)
                    Text(i < money.length - 1 ? '${money[i]} · ' : money[i]),
                ],
              ),
          ],
        ),
        isThreeLine: true,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (s.courtImageBase64 != null) const Icon(Icons.image, size: 18),
            const Icon(Icons.chevron_right),
          ],
        ),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => SessionDetailScreen(sessionId: s.id)),
        ),
      ),
    );
  }
}
