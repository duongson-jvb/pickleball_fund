import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/models.dart';
import '../../services/share_service.dart';
import '../../services/team_repository.dart';
import '../../services/team_store.dart';
import '../../services/zalo_bot_service.dart';
import '../../services/zalo_vote_sync.dart';
import '../../utils/format.dart';
import '../../utils/text.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/keyboard.dart';
import '../../widgets/slow_save_bar.dart';
import '../share/share_screen.dart';
import 'session_form_screen.dart';

/// Hàm biến đổi buổi chơi: nhận bản MỚI NHẤT, trả về bản đã sửa.
/// Dùng updater thay vì truyền thẳng Session để các thao tác liên tiếp
/// (bấm +1 nước nhiều lần, vote về từ Zalo cùng lúc...) không ghi đè nhau.
/// Màn hình cũng áp lại nó lên bản đang hiện mỗi lần vẽ, nên phải là hàm thuần.
typedef SessionUpdater = Session Function(Session latest);

/// Lưu một thay đổi của buổi. Trả về true khi đã lưu: máy chủ đã nhận, hoặc
/// quá [_offlineWait] mà lần sửa đã nằm trong bộ nhớ máy (Firestore tự gửi khi
/// có mạng; đã báo người dùng). Mạng yếu, lần sửa còn chưa vào bộ nhớ máy thì
/// chờ tiếp tới lúc đó. false khi không lưu (không mở khoá quản trị, lỗi, buổi
/// vừa đổi ở máy khác hay đã bị xoá - lỗi đã được báo). Chỉ báo "đã xong" khi
/// nhận true; [done] là câu báo đó.
typedef MutateFn = Future<bool> Function(SessionUpdater update, {String? done});

/// Chờ máy chủ xác nhận tối đa ngần này (như [waitForWrite]): mất mạng ở sân
/// thì báo "đã lưu trên máy" thay vì để người dùng chờ mãi.
const _offlineWait = Duration(seconds: 8);

/// Vote lấy từ Zalo quá [_offlineWait] mà chưa ghi xong (mất mạng, lệnh ghi chờ
/// máy chủ): app vẫn ghi tiếp khi có mạng, nhưng chỉ khi app còn chạy. Cùng câu
/// với nút "Tìm nhóm" ở màn Zalo Bot.
const _votesWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. '
    'App sẽ lưu tiếp khi có mạng (đừng tắt app).';

/// Lời dặn ở dải dưới cùng màn hình ([SlowSaves]) khi vote lấy từ Zalo quá
/// [_offlineWait] còn chưa lưu xong, cả khi màn buổi còn mở: dòng [_votesWaiting]
/// chỉ thấy được ở tab Người đi, khi thẻ bot chưa cuộn khuất và không màn nào
/// che, mà tắt app lúc này là mất vote. Cùng câu với màn Zalo Bot.
const _savingVotes = 'Mạng yếu, đang lưu vote từ Zalo… Đừng tắt app.';

/// Báo vote lấy từ Zalo không lưu được, ở thanh thông báo của app (dùng được cả
/// khi màn buổi đã đóng). Zalo không trao lại tin đã trao: câu báo nêu tên người
/// gửi để quản lý biết phải kiểm và tích tay vote của ai.
///
/// Mỗi thanh thông báo của app có một câu báo gộp: hỏng thêm lần nữa lúc câu báo
/// còn hiện thì báo lại một câu nêu cả người cũ lẫn người mới. Báo riêng thì câu
/// sau cất mất câu trước (mỗi lần báo cất câu đang hiện), mất tên người phải kiểm.
class _UnsavedVotes {
  _UnsavedVotes._();

  static final _shown = Expando<_UnsavedVotes>();

  /// Tên người gửi (bỏ trùng, theo thứ tự hỏng).
  final _senders = <String>[];

  /// Có tin không có tên người gửi.
  var _unnamed = false;

  /// Có lần hỏng mà vote trong đó có thể đã lưu được một phần (xem [report]).
  var _maybe = false;

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _bar;

  /// Báo các tin [updates] chưa lưu được vì [error]. [maybe]: tin được lưu theo
  /// từng buổi (nhiều buổi cùng mở vote, tin ghi mã buổi): buổi trước có thể đã
  /// lưu xong trước khi buổi sau hỏng, chỉ được nói "có thể chưa lưu được".
  static void report(ScaffoldMessengerState? messenger, List<ZaloUpdate> updates, Object error,
      {required bool maybe}) {
    if (messenger == null || !messenger.mounted) return;
    final report = _shown[messenger] ??= _UnsavedVotes._();
    for (final u in updates) {
      final name = u.fromName.trim();
      if (name.isEmpty) {
        report._unnamed = true;
      } else if (!report._senders.contains(name)) {
        report._senders.add(name);
      }
    }
    report._maybe |= maybe;
    messenger.hideCurrentSnackBar();
    final bar = report._bar =
        messenger.showSnackBar(SnackBar(content: Text(report._text(friendlyError(error)))));
    // Câu báo đã tắt (hết giờ, hay câu báo khác cất nó): lần hỏng sau báo riêng.
    bar.closed.whenComplete(() {
      if (identical(report._bar, bar) && identical(_shown[messenger], report)) {
        _shown[messenger] = null;
      }
    });
  }

  /// "Chưa lưu được vote trong tin Zalo của Đức, Cường: …": nhiều nhất ba tên,
  /// còn nữa thì "…"; không có tên nào thì nói chung.
  String _text(String error) {
    final head = _maybe ? 'Có thể chưa lưu được vote' : 'Chưa lưu được vote';
    if (_senders.isEmpty) return '$head trong các tin nhận từ Zalo: $error';
    final more = _senders.length > 3 || _unnamed ? '…' : '';
    return '$head trong tin Zalo của ${_senders.take(3).join(', ')}$more: $error';
  }
}

/// Tên buổi trong câu báo (như tiêu đề màn).
String _sessionName(Session? s) =>
    s == null ? 'buổi chơi' : (s.title.isEmpty ? fmtWeekday(s.date) : s.title);

/// Số tiền cùng số chữ số nhưng toàn chữ 8 (chữ số rộng nhất): dùng để chừa
/// chỗ cho số tiền sắp đổi (xem [_SteadyText]).
String _wideAmount(int amount) => vnd(amount).replaceAll(RegExp(r'\d'), '8');

/// Số đếm rộng nhất có thể sau vài lần bấm: ít nhất hai chữ số.
String _wideCount(int n) => '8' * math.max(2, '$n'.length);

/// Xong (trả null) khi mọi lần sửa buổi [id] đã vào bộ nhớ máy hoặc đã bị bỏ.
/// Lần sửa hỏng trước lúc vào máy bị bỏ ngay trước khi lỗi của nó về (cùng
/// một loạt việc nhỏ, không chờ gì bên ngoài): nhường vài lượt để kết quả hỏng
/// tới trước, người gọi không báo nhầm "đã lưu trên máy" (hay sang Tổng kết)
/// cho lần sửa không lưu được.
Future<bool?> _editsLanded(TeamStore store, String id) async {
  await store.editsSent(id);
  for (var i = 0; i < 4; i++) {
    await Future<void>.value();
  }
  return null;
}

/// Lề dưới của danh sách ở các tab: vùng thanh Home (đặt lề riêng là mất phần
/// ListView tự chừa) và chỗ cho một thông báo một dòng. Thiếu thì thông báo
/// ("Đã lưu trên máy…") che ô tích của tên cuối danh sách hay nút "Gửi tổng
/// kết lên Zalo", mà danh sách đã ở cuối, kéo cũng không lên được. Lấy vùng an
/// toàn cố định (viewPadding): bàn phím của hộp nhập lên xuống không đổi lề.
EdgeInsets _listPadding(BuildContext context) =>
    EdgeInsets.only(bottom: 24 + 48 + MediaQuery.viewPaddingOf(context).bottom);

/// Chữ đổi theo thao tác (số suất, số tiền, trạng thái...) mà không làm xê
/// dịch những gì bên dưới: chừa sẵn chỗ cho bản dài nhất trong [reserve]. Chữ
/// dài ra rồi xuống dòng thì mọi dòng bên dưới tụt xuống đúng lúc người dùng
/// bấm tiếp, lần bấm sau rơi vào dòng khác.
class _SteadyText extends StatelessWidget {
  const _SteadyText(this.text,
      {this.reserve = const [], this.style, this.end = false, this.fitReserve = false});
  final String text;
  final List<String> reserve;
  final TextStyle? style;

  /// Canh về cuối dòng (số tiền).
  final bool end;

  /// Chữ tự do (tên người vote, câu lỗi...) dài hơn chỗ đã chừa thì cắt "…",
  /// không làm khung cao lên. Được dùng hết số dòng đã chừa (bản dài nhất
  /// trong [reserve], đo ở đúng bề ngang này): cắt ở một số dòng cố định thì
  /// chữ lớn, khung chừa nhiều dòng hơn, câu bị cắt ngay trên mấy dòng trống,
  /// mất tên người vote.
  final bool fitReserve;

  /// Số dòng của bản giữ chỗ dài nhất ở bề ngang [width], đo đúng như [Text]
  /// sẽ vẽ (kiểu chữ mặc định gộp [style], cỡ chữ, chữ đậm của iOS...). Lệch
  /// một dòng là chữ cao hơn chỗ đã chừa, khung cao lên, các dòng bên dưới
  /// lại xê dịch.
  int _reserveLines(BuildContext context, double width) {
    final base = DefaultTextStyle.of(context);
    var textStyle = base.style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      textStyle = textStyle.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    var lines = 1;
    for (final r in reserve) {
      final painter = TextPainter(
        text: TextSpan(text: r, style: textStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        textHeightBehavior:
            base.textHeightBehavior ?? DefaultTextHeightBehavior.maybeOf(context),
        textWidthBasis: base.textWidthBasis,
        locale: Localizations.maybeLocaleOf(context),
        maxLines: base.maxLines,
      )..layout(maxWidth: width);
      lines = math.max(lines, painter.computeLineMetrics().length);
      painter.dispose();
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) => fitReserve
      ? LayoutBuilder(
          builder: (context, box) => _stack(_reserveLines(context, box.maxWidth)))
      : _stack(null);

  Widget _stack(int? lines) => Stack(
        alignment: end ? AlignmentDirectional.topEnd : AlignmentDirectional.topStart,
        children: [
          for (final r in reserve)
            // Chỉ chiếm chỗ: không vẽ, không bấm được, VoiceOver không đọc.
            Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: Text(r, style: style),
            ),
          // Chữ rỗng thì không vẽ: dòng chữ rỗng cao hơn dòng có chữ một chút,
          // số tiền hiện ra là thẻ lại xê dịch 1pt.
          if (text.isNotEmpty)
            Text(text,
                style: style,
                maxLines: lines,
                overflow: lines == null ? null : TextOverflow.ellipsis),
        ],
      );
}

/// Mở form sửa buổi (thông tin, tiền sân, ảnh, hạn vote). Hỏi mã quản trị
/// TRƯỚC khi mở: nhập tiền sân, chụp ảnh xong mới bị đòi mã là mất công.
Future<void> _openSessionForm(BuildContext context, Session s) async {
  if (!await requireAdmin(context) || !context.mounted) return;
  await Navigator.push(
      context, MaterialPageRoute(builder: (_) => SessionFormScreen(session: s)));
}

/// Chi tiết buổi chơi: Vote → Người chơi & tiền sân → Nước → Tổng kết.
class SessionDetailScreen extends StatefulWidget {
  const SessionDetailScreen({super.key, required this.sessionId});
  final String sessionId;

  @override
  State<SessionDetailScreen> createState() => _SessionDetailScreenState();
}

class _SessionDetailScreenState extends State<SessionDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  /// Đã báo "đã lưu trên máy" trong đợt mất mạng này: các lần bấm sau không
  /// báo lại (vạch "Đang lưu" vẫn chạy cho tới khi gửi được).
  bool _toldOffline = false;

  /// Đã báo "mạng yếu, đang lưu vào máy, đừng tắt app" mà chưa báo lần sửa đã
  /// vào máy: lúc vào máy phải báo "đã lưu trên máy", kể cả khi đợt mất mạng
  /// này đã báo một lần, không thì người dùng cứ chờ không dám tắt app.
  bool _toldSlow = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  /// Mở lại vote cho buổi đã chốt.
  Future<void> _reopen(Session s) async {
    // Hỏi mã trước mọi hộp xác nhận: bấm "Mở lại" rồi mới bị đòi mã là làm lại
    // từ đầu.
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    // Hạn vote đã qua thì vừa mở lại là app tự chốt ngay (rules cũng chặn vote
    // mới), quản lý tưởng bấm không ăn. Phải dời hạn vote trước.
    if (s.voteExpired) {
      final edit = await confirm(
        context,
        'Hạn vote đã qua',
        message: 'Hạn vote đã hết lúc ${fmtDateTime(s.effectiveVoteDeadline)} nên mở lại '
            'xong app sẽ tự chốt ngay. Dời hạn vote (không muộn hơn giờ chơi) rồi mở lại.',
        okLabel: 'Dời hạn vote',
        danger: false,
      );
      if (edit && mounted) await _openSessionForm(context, s);
      return;
    }
    final ok = await confirm(
      context,
      'Mở lại vote?',
      message: 'Tiền sân, tiền nước của buổi này được hoàn lại cho mọi người cho tới khi '
          'chốt lại, rồi trừ theo danh sách mới. Ai nhắn "0" lúc này sẽ ra khỏi danh sách.',
      okLabel: 'Mở lại',
      danger: false,
    );
    if (!ok || !mounted) return;
    // Không gộp vote từ máy chủ: gộp sẽ đưa vote của người bị cắt lúc chốt
    // quay lại (xem Session.reopened).
    await _mutate((l) => l.reopened(code: store.codeForReopen(l)), keepRemoteVotes: false);
  }

  Future<void> _delete(Session s) async {
    // Hỏi mã trước khi hỏi xác nhận: người thường xoá xong mới bị từ chối thì
    // buổi biến mất rồi hiện lại.
    if (!await requireAdmin(context) || !mounted) return;
    final ok = await confirm(context, 'Xoá buổi chơi này?',
        message: 'Tiền sân, tiền nước đã trừ sẽ được hoàn lại.');
    if (!ok || !mounted) return;
    final store = TeamScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final slowSaves = SlowSaves.of(context);
    void tell(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    // Đóng màn ngay rồi xoá ở nền: chờ máy chủ xác nhận thì màn đứng yên (mạng
    // yếu là vài giây), xong lại hiện "đã bị xoá" trống trơn. Lệnh xoá xếp sau
    // mọi lần sửa đang chờ trong hàng đợi lưu (TeamRepository): lần sửa bấm
    // trước vẫn ghi trước, không ghi lại buổi vừa xoá. Mất mạng thì xoá ngay
    // trên máy và báo sau 8 giây. Chỉ báo "đã xoá trên máy" khi lệnh xoá đã
    // vào bộ nhớ máy: mạng yếu thì nó còn xếp hàng sau các lần sửa đang đọc dữ
    // liệu, tắt app lúc đó là mất; dặn đừng tắt app (dải dưới cùng màn hình,
    // xem [SlowSaveBar]) tới khi vào máy.
    Navigator.pop(context);
    SlowSave? note;
    try {
      final acked = await waitForQueuedWrite(store.repo.queueSessionDelete(s.id),
          timeout: _offlineWait, onSlow: () => note = slowSaves.begin());
      tell(acked ? 'Đã xoá buổi chơi' : deletedOnDevice);
    } catch (e) {
      tell('Không xoá được buổi chơi: ${friendlyError(e)}');
    } finally {
      note?.end();
    }
  }

  /// Áp dụng [update] lên bản mới nhất rồi lưu + tính lại tiền (cần quản trị).
  ///
  /// Thay đổi hiện NGAY trên mọi màn (TeamStore.sessionView): lưu phải đọc
  /// máy chủ vài lượt, mạng yếu ở sân mất vài giây, người dùng tưởng chưa ăn
  /// nên bấm lại. Còn lưu thì áp đúng thao tác này lên bản MỚI NHẤT ở máy chủ,
  /// lần lượt theo thứ tự bấm, kể cả khi đã rời màn.
  Future<bool> _mutate(SessionUpdater update,
      {bool keepRemoteVotes = true, String? done}) async {
    if (!await requireAdmin(context) || !mounted) return false;
    final store = TeamScope.of(context);
    final id = widget.sessionId;
    // Lấy trước khi chờ: lưu hỏng lúc quản lý đã rời màn vẫn phải báo (ở màn
    // đang mở), và nói rõ buổi nào.
    final messenger = ScaffoldMessenger.of(context);
    final slowSaves = SlowSaves.of(context);
    final name = _sessionName(store.sessionView(id));
    void tell(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    void fail(Object? error) {
      if (mounted) {
        tell(switch (error) {
          null => 'Buổi chơi đã bị xoá ở máy khác',
          SessionChangedElsewhere() => error.toString(),
          _ => 'Không lưu được: ${friendlyError(error)}',
        });
        return;
      }
      tell('Không lưu được thay đổi của buổi "$name": ${switch (error) {
        null => 'buổi đã bị xoá',
        SessionChangedElsewhere() => 'buổi vừa được chốt hoặc mở lại ở máy khác',
        _ => friendlyError(error),
      }}');
    }

    // Không ném lỗi: lỗi tới lúc nào cũng được báo, kể cả sau khi đã báo "đã
    // lưu trên máy".
    final result = store.editSession(id, update, keepRemoteVotes: keepRemoteVotes).then(
      (saved) {
        if (!saved) fail(null);
        return saved;
      },
      onError: (Object e) {
        fail(e);
        return false;
      },
    ).whenComplete(() {
      if (!store.isSavingSession(id)) _toldOffline = _toldSlow = false;
    });
    try {
      final saved = await result.timeout(_offlineWait);
      if (saved && done != null && mounted) tell(done);
      return saved;
    } on TimeoutException {
      if (store.hasUnsentEdits(id)) {
        // Mạng yếu: lần sửa này (hay lần bấm trước nó) còn xếp hàng, hàng đợi
        // còn đọc dữ liệu từ máy chủ: chưa vào bộ nhớ máy, tắt app lúc này là
        // mất. Chưa được báo "đã lưu trên máy": dặn đừng tắt app ở dải dưới
        // cùng màn hình (xem [SlowSaveBar]; còn đó cả khi đã rời màn, lúc người
        // dùng dễ tắt app nhất), vạch "Đang lưu" vẫn chạy, chờ tới khi mọi lần
        // bấm đã vào máy (hoặc xong / hỏng trước).
        _toldSlow = true;
        final note = slowSaves.begin();
        final bool? saved;
        try {
          saved = await Future.any<bool?>([result, _editsLanded(store, id)]);
        } finally {
          note.end();
        }
        if (saved != null) {
          if (saved && done != null && mounted) tell(done);
          return saved;
        }
      }
      // Lần sửa đã nằm trong bộ nhớ máy (Firestore tự gửi khi có mạng, tắt app
      // cũng không mất), máy chủ chưa nhận. Báo một lần mỗi đợt mất mạng; vừa
      // báo mạng yếu thì báo lại để người dùng biết đã yên tâm được.
      if (_toldSlow || (mounted && (done != null || !_toldOffline))) {
        tell('${done == null ? '' : '$done. '}$savedOnDevice');
      }
      _toldOffline = true;
      _toldSlow = false;
      return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    // Bản đang hiện: bản Firestore cộng các lần sửa vừa bấm mà chưa ghi xong,
    // của màn này lẫn của lần mở màn trước (TeamStore giữ chung).
    final s = store.sessionView(widget.sessionId);
    if (s == null) {
      return Scaffold(appBar: AppBar(), body: const EmptyHint('Buổi chơi đã bị xoá'));
    }
    final saving = store.isSavingSession(widget.sessionId);
    final voting = s.status == SessionStatus.voting;
    final tabBar = TabBar(
      controller: _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      tabs: [
        Tab(text: 'Người đi (${s.seatsTaken})'),
        const Tab(text: 'Nước'),
        const Tab(text: 'Tổng kết'),
      ],
    );

    return Scaffold(
      appBar: AppBar(
        // Mã buổi hiện ở tiêu đề khi còn mở vote, để quản lý biết nhóm đang
        // nhắn "B1 1" là vote cho buổi nào.
        title: Text('${voting && s.codeLabel.isNotEmpty ? '[${s.codeLabel}] ' : ''}'
            '${s.title.isEmpty ? fmtWeekday(s.date) : s.title}'),
        // Đang lưu: vạch chạy mỏng dưới thanh tab. Vòng xoay đặt cạnh nút chia
        // sẻ chiếm chỗ của tiêu đề, tiêu đề bị cắt "…" rồi giãn lại mỗi lần bấm.
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(tabBar.preferredSize.height + 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              tabBar,
              SizedBox(
                height: 2,
                child: saving
                    ? const LinearProgressIndicator(minHeight: 2, semanticsLabel: 'Đang lưu')
                    : null,
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Chia sẻ',
            icon: const Icon(Icons.share),
            onPressed: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => ShareScreen(session: s))),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'edit':
                  _openSessionForm(context, s);
                case 'reopen':
                  _reopen(s);
                case 'delete':
                  _delete(s);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('Sửa thông tin / tiền sân / ảnh')),
              if (!voting) const PopupMenuItem(value: 'reopen', child: Text('Mở lại vote')),
              const PopupMenuItem(value: 'delete', child: Text('Xoá buổi chơi')),
            ],
          ),
        ],
      ),
      body: TabBarView(
        controller: _tabs,
        children: [
          _VoteTab(
            session: s,
            onMutate: _mutate,
            onClosed: () {
              if (mounted) _tabs.animateTo(2);
            },
          ),
          _DrinksTab(session: s, onMutate: _mutate),
          _SummaryTab(session: s),
        ],
      ),
    );
  }
}

// ============================================================== VOTE TAB
class _VoteTab extends StatefulWidget {
  const _VoteTab({required this.session, required this.onMutate, required this.onClosed});
  final Session session;
  final MutateFn onMutate;
  final VoidCallback onClosed;

  @override
  State<_VoteTab> createState() => _VoteTabState();
}

class _VoteTabState extends State<_VoteTab> with AutomaticKeepAliveClientMixin {
  Session get session => widget.session;
  MutateFn get onMutate => widget.onMutate;

  bool _polling = false;
  bool _pollCheckScheduled = false;

  /// Tab đang huỷ / đã huỷ (rời màn buổi), việc lưu vote lấy từ Zalo vẫn chạy
  /// tiếp. Trong [dispose] thì [mounted] vẫn còn đúng, nên cần cờ riêng.
  bool _disposed = false;

  /// Nút bot đang chạy ('send' / 'sync'): vòng quay hiện ở đúng nút đó.
  String? _botAction;

  /// Kết quả lần nhận vote Zalo gần nhất.
  String? _botStatus;

  /// Lỗi kết nối bot gần nhất (xoá khi hỏi lại được).
  String? _botError;

  /// Tin Zalo chờ gán đang được lưu: khoá nút của dòng đó.
  final Set<String> _assigning = {};

  /// Người đã tạm ngưng (hoặc không còn hồ sơ) từng hiện trong danh sách vì
  /// đang giữ chỗ. Bỏ tích họ xong vẫn giữ dòng tới khi rời màn: dòng biến
  /// mất thì các dòng dưới nhảy lên đúng chỗ ngón tay đang bấm.
  final Set<String> _shownInactive = {};

  /// Thứ tự các dòng tên đang hiện (id người chơi). Lần đầu xếp theo vần cho
  /// dễ tìm; ai hiện thêm sau đó (bot tự thêm người nhắn Zalo, máy khác vừa
  /// thêm, người tạm ngưng vừa giữ chỗ) xếp vào cuối, đổi tên cũng không đổi
  /// chỗ, tới khi rời màn. Chen vào giữa là mọi dòng bên dưới tụt xuống đúng
  /// lúc quản lý đang tích, lần bấm sau trúng người phía trên.
  List<String> _order = const [];

  /// Số lô tin Zalo đã lấy về mà quá [_offlineWait] chưa ghi xong (mất mạng,
  /// lệnh ghi chờ máy chủ). Còn lô nào thì dòng trạng thái và dải dưới cùng màn
  /// hình báo chưa lưu xong vote, đừng tắt app: tin đã lấy khỏi Zalo thì Zalo
  /// không trả lại nữa.
  int _slowApplies = 0;

  /// Dải dưới cùng màn hình và thanh thông báo của app, lấy sẵn từ đầu: vote
  /// lấy từ Zalo (và tin gửi lên nhóm qua bot) còn được lưu tiếp cả khi đã rời
  /// màn buổi, lúc đó không còn [context] để tìm chúng.
  SlowSaves? _slowSaves;
  ScaffoldMessengerState? _messenger;

  /// Lời dặn đừng tắt app đang ở dải dưới cùng (xem [_syncNote]).
  SlowSave? _note;

  bool get _botBusy => _botAction != null;

  // Giữ tab sống khi sang Nước / Tổng kết: huỷ tab là dừng vòng hỏi Zalo (lô
  // tin đang về bị bỏ) và danh sách cuộn về đầu.
  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slowSaves = SlowSaves.of(context);
    _messenger = ScaffoldMessenger.of(context);
    // Chạy lại mỗi khi store đổi: vừa mở khoá quản trị, vừa mở lại vote... là
    // bắt đầu hỏi Zalo luôn, không phải thoát ra vào lại.
    if (!_polling && _canPoll(TeamScope.of(context), session.id)) _schedulePollCheck();
  }

  @override
  void dispose() {
    // Rời màn lúc vote lấy từ Zalo còn chưa lưu xong: app vẫn lưu tiếp, dải dưới
    // cùng vẫn dặn đừng tắt app tới khi lưu xong / hỏng (xem [_syncNote]), cả
    // khi mở lại màn.
    _disposed = true;
    super.dispose();
  }

  /// Còn lô tin Zalo quá [_offlineWait] chưa lưu xong vote: dặn đừng tắt app ở
  /// dải dưới cùng màn hình (một lời dặn cho mọi lô của tab) tới khi các lô đó
  /// lưu xong / hỏng, dù màn buổi còn mở hay đã đóng. Dòng ⏳ của thẻ bot chỉ
  /// thấy được (và VoiceOver chỉ đọc được) khi đang ở tab Người đi, thẻ chưa cuộn
  /// khuất, không màn nào che (Chia sẻ, form sửa buổi, tự sang Tổng kết sau khi
  /// chốt): tắt app lúc không thấy lời dặn nào là mất vote.
  void _syncNote() {
    if (_slowApplies > 0) {
      _note ??= _slowSaves?.begin(_savingVotes);
    } else {
      _note?.end();
      _note = null;
    }
  }

  /// Báo [text] bằng thanh thông báo của app: dùng được cả khi đã rời màn buổi
  /// (thanh hiện ở màn đang mở), không cần [mounted].
  void _tell(String text) {
    final messenger = _messenger;
    if (messenger == null || !messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Session? _latest(TeamStore store, [String? id]) {
    final sid = id ?? session.id;
    return store.sessions.where((x) => x.id == sid).firstOrNull;
  }

  ZaloBotService _bot(TeamStore store) => ZaloBotService.forTeam(store.settings, store.repo.teamId);

  /// Máy này có nên tự hỏi Zalo cho buổi [id] không. Chỉ máy quản trị: tin đã
  /// lấy khỏi Zalo thì Zalo không trả lại lần nữa, máy người thường lấy về mà
  /// không ghi được (rules chặn) là mất vote, không ai hay.
  static bool _canPoll(TeamStore store, String id) {
    final st = store.settings;
    if (!store.isAdmin || !st.hasZaloBot || st.zaloWebhookMode) return false;
    final current = store.sessions.where((x) => x.id == id).firstOrNull;
    return current != null && current.status == SessionStatus.voting;
  }

  void _schedulePollCheck() {
    if (_pollCheckScheduled || _polling || _disposed) return;
    _pollCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pollCheckScheduled = false;
      _startPolling();
    });
  }

  /// Vòng lặp hỏi Zalo liên tục (long polling) khi buổi đang vote.
  Future<void> _startPolling() async {
    if (_polling || _disposed || !mounted) return;
    final store = TeamScope.of(context);
    final id = session.id;
    if (!_canPoll(store, id)) return;
    setState(() => _polling = true);
    while (!_disposed && _canPoll(store, id)) {
      final List<ZaloUpdate> updates;
      try {
        updates = await _bot(store).getUpdates(timeoutSeconds: 15);
      } catch (e) {
        if (_disposed || !mounted) break;
        setState(() => _botError = 'Lỗi kết nối bot: ${friendlyError(e)}');
        await Future<void>.delayed(const Duration(seconds: 10));
        continue;
      }
      if (_botError != null && mounted) setState(() => _botError = null);
      if (updates.isEmpty) continue;
      try {
        // Tin đã lấy khỏi Zalo thì Zalo không trả lại nữa: phải ghi, kể cả
        // khi màn vừa đóng.
        await _applyTracked(store, id, updates);
      } catch (e) {
        // Đã báo bằng thanh thông báo ([_applyTracked]); dòng trạng thái ghi
        // thêm cho lúc đang nhìn thẻ bot.
        if (mounted) setState(() => _botError = 'Không ghi được vote từ Zalo: ${friendlyError(e)}');
      }
    }
    _polling = false;
    if (mounted) setState(() {});
  }

  /// Ghi các tin vừa lấy từ Zalo, trả về câu tóm tắt (null nếu không có gì).
  /// Màn đã đóng thì vẫn ghi, chỉ bỏ phần vẽ lại.
  Future<String?> _applyUpdates(TeamStore store, String id, List<ZaloUpdate> updates) async {
    final current = _latest(store, id);
    // Buổi vừa bị xoá trong lúc đang hỏi Zalo: để ZaloVoteSync tự chọn buổi
    // đang mở ("B2 1" vào B2). Đưa bản cũ của buổi đã xoá vào thì vote bị bỏ
    // và nhóm nhận câu "đã chốt danh sách" sai buổi.
    final r = current == null
        ? await ZaloVoteSync.apply(store, updates)
        : await ZaloVoteSync.apply(store, updates, target: current);
    final parts = <String>[
      // Người bị từ chối vì đủ người lên đầu: dòng trạng thái có hạn, cắt "…"
      // ở cuối; vote nhận được thì đã thấy ở ô tích, người tự thêm ở cuối danh
      // sách, còn người bị từ chối thì trên màn không chỗ nào khác báo.
      if (r.fullNames.isNotEmpty) 'Đủ người, không nhận: ${r.fullNames.join(', ')}',
      if (r.appliedNames.isNotEmpty) 'Đã nhận vote: ${r.appliedNames.join(', ')}',
      if (r.createdNames.isNotEmpty) 'Tự thêm người chơi: ${r.createdNames.join(', ')}',
      if (r.drinkNotes.isNotEmpty) 'Nước: ${r.drinkNotes.join('; ')}',
      if (r.lateCount > 0) '${r.lateCount} tin sau hạn vote bị bỏ qua',
      if (r.pendingCount > 0) '${r.pendingCount} tin chưa khớp tên',
    ];
    if (parts.isEmpty) return null;
    final summary = parts.join(' · ');
    // Chỉ cập nhật dòng trạng thái của thẻ bot: hiện thông báo cho mỗi lô vote
    // là che cuối danh sách và đè mất báo lỗi đang đọc.
    if (mounted) setState(() => _botStatus = '$summary (${TimeOfDay.now().format(context)})');
    return summary;
  }

  /// Như [_applyUpdates]; quá [_offlineWait] chưa ghi xong thì tính vào
  /// [_slowApplies] (dòng trạng thái và dải dưới cùng màn hình dặn chưa lưu xong
  /// vote, xem [_syncNote]) tới khi xong.
  Future<String?> _applyTracked(TeamStore store, String id, List<ZaloUpdate> updates) {
    var slow = false;
    final timer = Timer(_offlineWait, () {
      slow = true;
      _slowApplies++;
      _syncNote();
      if (mounted) setState(() {});
    });
    final applying = _applyUpdates(store, id, updates).whenComplete(() {
      timer.cancel();
      if (!slow) return;
      _slowApplies--;
      _syncNote();
      if (mounted) setState(() {});
    });
    // Hỏng: luôn báo bằng thanh thông báo của app, đúng một lần (người gọi không
    // báo thêm), dù màn còn mở hay đã đóng, đang bị che, đang ở tab khác hay
    // đang trượt ra. Dòng trạng thái của thẻ bot không đủ: có lúc không thấy
    // được (đang dặn ⏳ cho lô khác, tab khác, màn khác che) và bị xoá ở lần hỏi
    // Zalo sau. Zalo không trao lại tin đã trao: không báo thì vote của những
    // người đó mất hẳn mà không ai biết để tích tay.
    applying.then((_) {}, onError: (Object e) {
      _UnsavedVotes.report(_messenger, updates, e,
          // Nhiều buổi cùng mở vote mà có tin ghi mã buổi ("B2 1"): tin được lưu
          // theo từng buổi, buổi trước có thể đã lưu xong trước khi buổi sau hỏng.
          maybe: ZaloVoteSync.votingSessions(store.sessions).length > 1 &&
              updates.any((u) => ZaloVoteSync.sessionCodeIn(u.text) > 0));
    });
    return applying;
  }

  Future<void> _syncNow() async {
    final store = TeamScope.of(context);
    if (store.settings.zaloWebhookMode) {
      showSnack(context,
          'Webhook đang bật: vote tự về qua Firestore. ${store.lastZaloInboxSummary ?? 'Chưa có tin mới.'}');
      return;
    }
    // Lấy tin khỏi Zalo mà không ghi được (máy chưa mở khoá) là mất vote.
    if (!await requireAdmin(context) || !mounted) return;
    final id = session.id;
    setState(() => _botAction = 'sync');
    try {
      final List<ZaloUpdate> updates;
      try {
        updates = await _bot(store).getUpdates(timeoutSeconds: 3);
      } catch (e) {
        // Chưa lấy được tin nào khỏi Zalo: bấm lại là lấy lại được.
        if (mounted) showSnack(context, 'Không đồng bộ được: ${friendlyError(e)}');
        return;
      }
      if (updates.isEmpty) {
        if (mounted) showSnack(context, 'Không có tin mới từ Zalo');
        return;
      }
      final applying = _applyTracked(store, id, updates);
      final String? summary;
      try {
        summary = await applying.timeout(_offlineWait);
      } on TimeoutException {
        // Mất mạng ngay sau khi lấy tin: lệnh ghi (nhớ nhóm, vote) chờ máy chủ
        // mãi, nút cứ quay và khoá luôn nút gửi vote. Thôi chờ: dòng trạng thái
        // và dải dưới cùng đã báo vote chưa lưu xong (đừng tắt app). Vẫn ghi tiếp
        // ở nền (không huỷ, kẻo mất vote); xong thì dòng đó đổi theo kết quả, lỗi
        // thì dòng đó ghi lỗi (thanh thông báo do [_applyTracked] báo).
        applying.then((_) {}, onError: (Object e) {
          if (!mounted) return;
          setState(() => _botError = 'Không ghi được vote từ Zalo: ${friendlyError(e)}');
        });
        return;
      } catch (_) {
        // Lưu hỏng: [_applyTracked] đã báo (vote trong tin của ai chưa lưu được).
        // Không nói "không đồng bộ được": tin đã lấy khỏi Zalo, bấm lại cũng
        // không lấy lại được, phải tích tay.
        return;
      }
      if (mounted) showSnack(context, summary ?? 'Không có vote mới từ Zalo');
    } finally {
      if (mounted) setState(() => _botAction = null);
    }
  }

  Future<void> _sendViaBot({required bool asVote}) async {
    // Gửi vote thì phải lưu mã tin vote vào buổi, việc chỉ quản trị làm được:
    // hỏi mã TRƯỚC khi gửi. Gửi trước rồi mới bị từ chối thì tin đã lên nhóm
    // mà báo lỗi, bấm lại là nhóm nhận tin trùng.
    if (asVote && (!await requireAdmin(context) || !mounted)) return;
    final store = TeamScope.of(context);
    final settings = store.settings;
    if (settings.zaloGroupId.isEmpty) {
      showSnack(context, 'Chưa chọn nhóm Zalo. Vào Cài đặt → Zalo Bot.');
      return;
    }
    final s = session;
    setState(() => _botAction = 'send');
    // Kết quả báo bằng thanh thông báo của app ([_tell]), kể cả khi đã rời màn
    // trong lúc gửi hay lúc chờ lưu mã tin vote (mạng yếu ở sân là vài giây): im
    // lặng thì không biết tin đã lên nhóm chưa, bấm lại thì nhóm nhận tin trùng.
    try {
      final String messageId;
      try {
        messageId = await _bot(store).sendMessage(settings.zaloGroupId, ShareService.voteText(store, s));
      } catch (e) {
        _tell('Không gửi được lên nhóm Zalo: ${friendlyError(e)}');
        return;
      }
      if (!asVote) {
        _tell('Đã gửi danh sách lên nhóm Zalo');
        return;
      }
      try {
        final acked = await waitForWrite(
            store.repo.updateSessionFields(s.id, {'zaloVoteMessageId': messageId}));
        _tell(acked
            ? 'Đã gửi vote lên nhóm Zalo'
            : 'Đã gửi vote lên nhóm Zalo. Mã tin vote đã lưu trên máy, sẽ gửi lên khi có mạng');
      } catch (e) {
        // Tin ĐÃ lên nhóm: báo "lỗi gửi" là người dùng bấm lại, nhóm nhận trùng.
        _tell('Đã gửi lên nhóm nhưng chưa lưu được mã tin vote: ${friendlyError(e)}');
      }
      _schedulePollCheck();
    } finally {
      if (mounted) setState(() => _botAction = null);
    }
  }

  static String _pendingKey(ZaloPendingVote p) =>
      '${p.zaloId}|${p.name}|${p.date.millisecondsSinceEpoch}';

  /// Cùng cách nhận ra một tin chờ như ZaloVoteSync (zaloId + tên).
  static bool _samePending(ZaloPendingVote a, ZaloPendingVote b) =>
      a.zaloId == b.zaloId && a.name == b.name;

  static String _pendingName(ZaloPendingVote p) => p.name.isEmpty ? '(không tên)' : p.name;

  Future<void> _assignPending(ZaloPendingVote p) async {
    // Gán là ghi vào hồ sơ người chơi + buổi (chỉ quản trị): hỏi mã trước khi
    // bắt chọn người.
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final player = await showDialog<Player>(
      context: context,
      builder: (_) => _AssignPlayerDialog(zaloName: p.name, players: store.activePlayers),
    );
    if (player == null || !mounted) return;
    var vote = p.vote;
    if (vote == null) {
      vote = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text('${player.name} nhắn "${p.text}"'),
          content: const Text('Tính là đi hay không đi?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Huỷ')),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Không đi')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Đi')),
          ],
        ),
      );
      if (vote == null || !mounted) return;
    }
    final id = session.id;
    final what = '"${_pendingName(p)}" cho ${player.name}';
    // Lấy trước khi chờ (như _mutate): gán xong quản lý hay quay ra danh sách
    // buổi, đúng lúc dễ tắt app nhất. Mạng yếu, gán hỏng vẫn phải báo ở màn
    // đang mở, và nói rõ buổi nào; im lặng thì tin chờ gán lặng lẽ quay lại
    // (hay mất hẳn khi tắt app) mà quản lý tưởng đã gán.
    final messenger = ScaffoldMessenger.of(context);
    final slowSaves = SlowSaves.of(context);
    final name = _sessionName(store.sessionView(id));
    void tell(String text) {
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }

    // Đã dặn mạng yếu (đừng tắt app): xong thì phải báo tiếp, kể cả khi đã rời
    // màn, không thì người dùng cứ chờ, không dám tắt app.
    var toldSlow = false;
    SlowSave? note;
    final key = _pendingKey(p);
    setState(() => _assigning.add(key));
    // Lần gán thấy buổi đã bị xoá (ở máy khác): không có gì được gán. Máy này
    // có khi còn chưa nhận tin buổi bị xoá, chỉ nhìn danh sách buổi trên máy
    // thì lại báo nhầm "Đã gán". Lấy từ chính lần sửa buổi, không chờ lệnh nhớ
    // Zalo id: mạng yếu thì lệnh đó còn chờ máy chủ xác nhận, lần gán đã vào
    // máy (hay đã thấy buổi bị xoá) mà còn chưa biết kết quả.
    var gone = false;
    try {
      final assigned = ZaloVoteSync.resolvePending(
              store, _latest(store) ?? session, p, player,
              voteOverride: vote, onAssigned: (ok) => gone = !ok)
          .then<void>((_) {});
      final acked = await _waitAssigned(assigned, store, id, onSlow: () {
        toldSlow = true;
        note = slowSaves.begin();
      });
      if (mounted || toldSlow) {
        // Buổi vừa bị xoá (ở máy khác) trong lúc chờ: không có gì được gán.
        tell(gone || store.sessionView(id) == null
            ? 'Không gán được $what: buổi "$name" đã bị xoá'
            : 'Đã gán $what${acked ? '' : ' trên máy, sẽ gửi lên khi có mạng'}');
      }
    } catch (e) {
      tell(mounted
          ? 'Không gán được: ${friendlyError(e)}'
          : 'Không gán được $what (buổi "$name"): ${friendlyError(e)}');
    } finally {
      // Lần gán đã vào máy (hay hỏng): hết lời dặn đừng tắt app.
      note?.end();
      if (mounted) setState(() => _assigning.remove(key));
    }
  }

  /// Chờ lần gán tin Zalo ([write]: nhớ Zalo id của người chơi, sửa buổi [id]
  /// qua hàng đợi lưu) như [waitForWrite]: true = máy chủ đã nhận; false = quá
  /// [_offlineWait] mà đã nằm trong bộ nhớ máy (mất mạng thì lệnh ghi chờ máy
  /// chủ mãi: mở khoá dòng, báo sẽ gửi khi có mạng, không để vòng quay chạy
  /// mãi). Mạng yếu mà lần sửa buổi còn chưa vào máy thì chưa được báo "trên
  /// máy": gọi [onSlow] (dặn đừng tắt app) rồi chờ tới lúc vào máy. Hỏng trước
  /// lúc đó thì ném lỗi ra như thường; hỏng về sau thì báo qua bộ báo lỗi chung.
  static Future<bool> _waitAssigned(Future<void> write, TeamStore store, String id,
      {required VoidCallback onSlow}) async {
    try {
      await write.timeout(_offlineWait);
      return true;
    } on TimeoutException {
      if (store.hasUnsentEdits(id)) {
        onSlow();
        final acked =
            await Future.any<bool?>([write.then((_) => true), _editsLanded(store, id)]);
        if (acked != null) return acked;
      }
      unawaited(write.catchError((Object e, StackTrace s) {
        FlutterError.reportError(
            FlutterErrorDetails(exception: e, stack: s, library: 'lưu dữ liệu'));
      }));
      return false;
    }
  }

  /// Bỏ một tin chờ (tin rác, tin trùng). Có "Hoàn tác": bấm nhầm là mất vote
  /// của người đó mà họ vẫn tưởng đã vote.
  Future<void> _dismissPending(ZaloPendingVote p) async {
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final s = session;
    // Chỗ của tin trên màn (bản đang hiện, gồm các lần sửa chưa lưu xong):
    // hoàn tác thì đưa về đúng chỗ người dùng vừa thấy.
    final index = s.zaloPending.indexWhere((e) => _samePending(e, p));
    final messenger = ScaffoldMessenger.of(context);
    final write = ZaloVoteSync.dismissPending(store, s, p);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('Đã bỏ qua tin của ${_pendingName(p)}'),
        // Có nút thì Flutter mặc định giữ thông báo tới khi bấm: nó che dòng
        // cuối danh sách và theo sang màn trước. Tự tắt sau 6 giây, có nút đóng.
        persist: false,
        duration: const Duration(seconds: 6),
        showCloseIcon: true,
        action: SnackBarAction(
          label: 'Hoàn tác',
          onPressed: () => _restorePending(store, s.id, p, index, messenger),
        ),
      ));
    try {
      await waitForWrite(write);
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Không bỏ qua được tin: ${friendlyError(e)}')));
    }
  }

  /// Hoàn tác bỏ qua tin: qua hàng đợi lưu như lúc bỏ qua, áp lên bản mới nhất
  /// và hiện lại ngay. Ghi thẳng cả danh sách tin chờ (đọc từ bản trên máy) thì
  /// lúc lần bỏ qua còn xếp hàng (mạng yếu) không có gì để hoàn tác, bỏ qua
  /// ghi xong là tin mất hẳn; còn lần gán đang xếp hàng thì ghi đè lên.
  static Future<void> _restorePending(TeamStore store, String sessionId, ZaloPendingVote p,
      int index, ScaffoldMessengerState messenger) async {
    try {
      await waitForWrite(ZaloVoteSync.restorePending(store, sessionId, p, index));
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Không hoàn tác được: ${friendlyError(e)}')));
    }
  }

  Future<void> _editGuests() async {
    // Hỏi mã trước khi mở hộp: gõ số xong mới bị đòi mã, huỷ là mất số.
    if (!await requireAdmin(context) || !mounted) return;
    final text = session.guestCount.toString();
    final ctrl = TextEditingController(text: text)
      // Chọn sẵn cả số cũ: gõ số mới là thay luôn. Con trỏ đứng sau số cũ thì
      // sửa 2 thành 3 lại ra 23.
      ..selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    final ok = await showDialog<bool>(
      context: context,
      // Chạm vùng tối chỉ để cất bàn phím, không mất số đang gõ; Huỷ mới đóng.
      barrierDismissible: false,
      // Co theo bàn phím ngay (xem [FollowKeyboard]): dải "đừng tắt app" hiện /
      // mất lúc đang gõ thì hộp không giật dưới ngón tay.
      builder: (ctx) => FollowKeyboard(child: AlertDialog(
        // Chữ lớn + bàn phím số: hộp cuộn được thay vì bóp ô nhập mất hẳn.
        scrollable: true,
        title: const Text('Số khách'),
        // Nhóm riêng: chuyển ô bằng bàn phím luôn đi hết các ô rồi mới tới
        // hàng nút (Flutter xếp theo toạ độ, ô khuất dưới bàn phím thua nút).
        content: FocusTraversalGroup(
          child: TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            // Hộp một ô: phím Xong (nếu bàn phím có) là lưu luôn.
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => Navigator.pop(ctx, true),
            decoration: const InputDecoration(
              labelText: 'Số khách (ngoài danh sách)',
              helperText: 'Khách chia tiền sân như người chơi nhưng trả tiền mặt, không trừ quỹ.',
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Lưu')),
        ],
      )),
    );
    if (ok != true || !mounted) return;
    final n = (int.tryParse(ctrl.text.trim()) ?? 0).clamp(0, 999);
    await onMutate((l) => l.copyWith(guestCount: n));
  }

  /// Số người đính kèm tối đa [p] được chọn: người thường chỉ trong số chỗ còn
  /// lại của buổi (như lúc lưu kiểm lại).
  int _companionLimit(TeamStore store, Session s, Player p) {
    const most = 9;
    if (store.isAdmin || s.maxPlayers == null) return most;
    final others = s.seatsTaken - (1 + s.companionsOf(p.id));
    return (s.maxPlayers! - others - 1).clamp(0, most);
  }

  /// Hộp chọn số người đính kèm của [p] (nút có số đếm ở cuối dòng tên). Chỉ
  /// lưu khi bấm Xong, một lần, và chỉ khi số trong hộp đã đổi: mở xem rồi
  /// Xong thì không ghi đè số người đó vừa nhắn qua Zalo.
  Future<void> _editCompanions(Player p) async {
    final store = TeamScope.of(context);
    final s = session;
    if (!store.isAdmin && s.voteExpired) {
      showSnack(context, 'Đã hết hạn vote');
      return;
    }
    final from = s.companionsOf(p.id);
    final to = await showDialog<int>(
      context: context,
      builder: (_) => _CompanionDialog(
          name: p.name, initial: from, limit: math.max(from, _companionLimit(store, s, p))),
    );
    if (to == null || to == from || !mounted) return;
    await _setCompanions(p, to);
  }

  /// Đặt số người đính kèm của [p] đúng bằng [count], số hộp đang hiện lúc bấm
  /// Xong. Ghi đúng số đó, không cộng phần chênh vào bản mới nhất: vote Zalo
  /// của chính người đó về trong lúc hộp đang mở (1 → 2) mà cộng thêm phần
  /// chênh của hộp (1 → 2) là thành 3, số không ai chọn, người đó bị trừ thêm
  /// một suất. Người đó vừa báo không đi thì thôi, không đính kèm cho người
  /// không đi. Tiền của người đính kèm trừ vào người vote. Người thường chỉ sửa
  /// được khi còn hạn và còn chỗ.
  Future<void> _setCompanions(Player p, int count) async {
    final store = TeamScope.of(context);
    // Quản trị xem bản đang hiện (gồm các lần sửa chưa lưu xong); người thường
    // ghi thẳng vote nên xem bản mới nhất trên máy.
    final latest = (store.isAdmin ? store.sessionView(session.id) : _latest(store)) ?? session;
    if (!latest.holdsSeat(p.id)) {
      showSnack(context, '${p.name} vừa báo không đi, số người đính kèm chưa đổi');
      return;
    }
    if (store.isAdmin) {
      await onMutate((l) {
        // Hàm thuần, áp lại mỗi lần vẽ: người đó báo không đi trước lúc lưu thì
        // giữ nguyên.
        if (!l.holdsSeat(p.id)) return l;
        final c = {...l.companions};
        if (count > 0) {
          c[p.id] = count;
        } else {
          c.remove(p.id);
        }
        return l.copyWith(companions: c);
      });
      return;
    }
    // Người thường ghi thẳng vote: kiểm hạn vote và số chỗ trên bản mới nhất.
    final s = latest;
    if (s.voteExpired) {
      showSnack(context, 'Đã hết hạn vote');
      return;
    }
    if (s.maxPlayers != null) {
      final others = s.seatsTaken - (1 + s.companionsOf(p.id));
      if (others + 1 + count > s.maxPlayers!) {
        showSnack(context, 'Không đủ chỗ: chỉ còn ${s.maxPlayers! - others - 1} suất đính kèm');
        return;
      }
    }
    try {
      await store.repo.setVote(s.id, p.id, true, companions: count);
    } catch (e) {
      if (!mounted) return;
      showSnack(
          context,
          _denied(e)
              ? _voteRefused(store, 'số người đính kèm')
              : 'Không lưu được: ${friendlyError(e)}');
    }
  }

  /// Rules của Firestore từ chối lệnh ghi.
  static bool _denied(Object e) => e is FirebaseException && e.code == 'permission-denied';

  /// Câu báo khi rules từ chối lệnh ghi vote của người thường: buổi vừa chốt
  /// hoặc đã hết hạn vote theo giờ máy chủ (máy này có thể chưa kịp thấy, nên
  /// không đoán được thì nói cả hai). Vote không bao giờ cần mã quản trị:
  /// friendlyError đọc lỗi này thành "Cần mã bảo mật quản trị để sửa", bảo
  /// người ta đi xin mã mới vote được. [what] là thứ chưa được ghi.
  String _voteRefused(TeamStore store, String what) {
    final s = _latest(store);
    final ask = '$what chưa được ghi. Nhờ quản lý sửa giúp nhé';
    if (s != null && s.status != SessionStatus.voting) return 'Đã chốt danh sách, $ask';
    if (s != null && s.voteExpired) {
      return 'Đã hết hạn vote (${fmtDateTime(s.effectiveVoteDeadline)}), $ask';
    }
    return 'Buổi vừa chốt hoặc đã hết hạn vote, $ask';
  }

  /// Bấm vào tên: đi / không đi.
  Future<void> _answer(TeamStore store, Session s, Player p, bool vote, bool voting) async {
    if (store.isAdmin) {
      // Một danh sách duy nhất (xem Session.withAdminAnswer). Giữ đúng giá trị
      // ô tích vừa bấm, không đảo theo bản mới nhất.
      final at = DateTime.now();
      await onMutate((l) => l.withAdminAnswer(p.id, vote, at));
      return;
    }
    if (!voting) {
      showSnack(context, 'Đã chốt danh sách, nhờ quản lý sửa giúp nhé');
      return;
    }
    // Người thường: tôn trọng hạn vote và giới hạn số người.
    if (s.voteExpired) {
      showSnack(context, 'Đã hết hạn vote (${fmtDateTime(s.effectiveVoteDeadline)})');
      return;
    }
    // Người đã giữ chỗ (đã vote đi, hoặc quản lý đã thêm vào danh sách) thì
    // vote "đi" không thêm suất nào → đừng chặn.
    if (vote && s.isFull && !s.seatHolders.contains(p.id)) {
      showSnack(context, 'Đã đủ ${s.maxPlayers} người, không nhận thêm');
      return;
    }
    try {
      await store.repo.setVote(s.id, p.id, vote);
    } catch (e) {
      // Bắt hết ở đây: để lọt ra bộ báo lỗi chung cũng là câu đòi mã.
      if (!mounted) return;
      showSnack(context,
          _denied(e) ? _voteRefused(store, 'vote') : 'Không vote được: ${friendlyError(e)}');
    }
  }

  Future<void> _importFromZalo() async {
    // Hỏi mã trước khi mở hộp dán: dán xong mới bị đòi mã là mất công.
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      // Co theo bàn phím ngay (xem [FollowKeyboard]): dải "đừng tắt app" hiện /
      // mất lúc đang dán thì hộp không giật, bàn phím trượt lên thì nút "Khớp
      // tên" không nằm dưới bàn phím.
      builder: (ctx) => FollowKeyboard(child: AlertDialog(
        // Cuộn được: bàn phím chiếm gần nửa iPhone SE, ô nhập cao 8 dòng không
        // còn chỗ, phần dưới chui ra ngoài hộp.
        scrollable: true,
        title: const Text('Nhập kết quả vote từ Zalo'),
        content: FocusTraversalGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Vào Zalo → mở bình chọn → sao chép danh sách người đã vote '
                '(hoặc chụp tên) rồi dán vào đây. App sẽ tự khớp tên với người chơi.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                // Thấp lúc trống, dán nhiều tên thì cao dần tới 8 dòng rồi cuộn.
                minLines: 3,
                maxLines: 8,
                autofocus: true,
                keyboardType: TextInputType.multiline,
                decoration: const InputDecoration(hintText: 'Dán danh sách tên vào đây...'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Khớp tên')),
        ],
      )),
    );
    if (ok != true || !mounted) return;
    final matched = ShareService.parseZaloVote(store, ctrl.text);
    if (matched.isEmpty) {
      showSnack(context, 'Không khớp được tên nào');
      return;
    }
    // Chưa lưu (huỷ nhập mã, lỗi) thì không được báo "đã đánh dấu": câu báo
    // chỉ hiện khi lưu xong (hoặc đã lưu trên máy lúc mất mạng).
    await onMutate((l) {
      final votes = {...l.votes};
      for (final id in matched) {
        votes[id] = true;
      }
      // Đã chốt thì danh sách người đi là danh sách chơi: chỉ đánh dấu vote
      // thì không ai được thêm vào và bấm "Khớp tên" như không có tác dụng.
      final ids = [...l.playerIds];
      if (l.status == SessionStatus.closed) {
        for (final id in matched) {
          if (!ids.contains(id)) ids.add(id);
        }
      }
      return l.copyWith(votes: votes, playerIds: ids);
    },
        done: 'Đã đánh dấu ${matched.length} người: '
            '${matched.map(store.playerName).join(', ')}');
  }

  Future<void> _closeVote() async {
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final s = session;
    // Người vote trước được ưu tiên khi phải cắt theo giới hạn (tính cả đính
    // kèm) - cùng phép tính với số dự kiến đã hiện trong lúc vote. Nói rõ ai
    // bị cắt: quản lý bấm chốt 18 suất mà ra 16 thì phải biết trước.
    final billed = s.asClosed();
    final cut = [
      for (final id in s.seatHolders)
        if (!billed.seatHolders.contains(id)) id,
    ];
    final reduced = [
      for (final id in billed.seatHolders)
        if (billed.companionsOf(id) < s.companionsOf(id)) id,
    ];
    final over = s.seatsTaken - billed.seatsTaken;
    final message = [
      if (over > 0) ...[
        'Đang có ${s.seatsTaken} suất, giới hạn ${s.maxPlayers}. Khi chốt sẽ cắt người vote sau cùng:',
        for (final id in cut)
          '• ${store.playerName(id)}'
              '${s.companionsOf(id) > 0 ? ' (+${s.companionsOf(id)} đính kèm)' : ''}',
        for (final id in reduced)
          '• ${store.playerName(id)}: chỉ còn kèm ${billed.companionsOf(id)} '
              '(đăng ký kèm ${s.companionsOf(id)})',
        '',
      ],
      'Tiền sân, tiền nước được trừ vào quỹ khi chốt. Bạn vẫn có thể '
          'thêm/bớt người sau khi chốt, tiền sẽ được tính lại.',
    ].join('\n');
    final ok = await confirm(
      context,
      'Chốt danh sách ${billed.seatsTaken} suất (${billed.seatHolders.length} người đi)?',
      message: message,
      okLabel: 'Chốt',
      danger: false,
    );
    if (!ok || !mounted) return;
    // Chỉ sang Tổng kết khi đã chốt thật (huỷ nhập mã / lỗi lưu thì ở lại).
    if (await onMutate((l) => l.asClosed()) && mounted) widget.onClosed();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final store = TeamScope.of(context);
    final s = session;
    final voting = s.status == SessionStatus.voting;
    // Người giữ chỗ đã bị tạm ngưng (hoặc không còn hồ sơ) vẫn bị đếm và tính
    // tiền: phải hiện để quản lý thấy và bỏ tích.
    final active = store.activePlayers;
    final activeIds = {for (final p in active) p.id};
    _shownInactive.addAll(s.seatHolders.where((id) => !activeIds.contains(id)));
    final listed = <String, Player>{
      for (final p in active) p.id: p,
      for (final id in _shownInactive)
        if (!activeIds.contains(id))
          id: store.playerById(id) ??
              Player(id: id, name: store.playerName(id), active: false, createdAt: s.createdAt),
    };
    // Xếp theo vần để dễ tìm tên; người mới hiện thêm vào cuối (xem _order).
    final known = _order.toSet();
    final added = sortedVi([
      for (final e in listed.entries)
        if (!known.contains(e.key)) e.value,
    ], (p) => p.name);
    _order = [
      for (final id in _order)
        if (listed.containsKey(id)) id,
      for (final p in added) p.id,
    ];
    final players = [for (final id in _order) listed[id]!];
    // Tính trực tiếp theo danh sách hiện tại: vote qua Zalo về mà không ai
    // lưu lại buổi nên số đã lưu trong buổi có thể cũ. Buổi đã chốt còn lần
    // sửa chưa lưu xong thì kho tính lại, cùng phép tính với tin tổng kết gửi
    // Zalo. `billed` là danh sách sẽ bị tính tiền (đang vote: như thể chốt
    // ngay, đã cắt theo giới hạn).
    final st = store.settlementOf(s);
    final billed = s.asClosed();
    final courtCharged = st.courtPerPlayer.values.fold(0, (a, b) => a + b);
    final perSeat = billed.seatsTaken == 0
        ? 0
        : (courtCharged + billed.seatsTaken - 1) ~/ billed.seatsTaken;
    // Mọi dòng phía trên danh sách tên đều giữ nguyên chiều cao khi tích /
    // bỏ tích (xem _SteadyText): chữ đổi theo số người thì chừa chỗ cho số
    // dài nhất, dòng nào chỉ hiện khi có đính kèm / vượt giới hạn thì luôn hiện.
    final wideFee = _wideAmount(s.courtFee);
    final fund = vnd(store.commonFundFor(s));
    final max = s.maxPlayers;
    final over = s.seatsTaken - billed.seatsTaken;
    final guests = s.guestCount > 0 ? ' + ${s.guestCount} khách' : '';

    // Chữ rất lớn: nút "Nhập / sửa" xuống dòng riêng. Đứng cạnh nhau thì chỗ
    // cho chữ hẹp hơn cả con số, "450.000đ" bị bẻ thành "450.00" / "0đ", đọc
    // nhầm thành 450đ.
    final feeTitle = Text('Tiền sân: ${s.courtFee == 0 ? 'chưa nhập' : vnd(s.courtFee)}',
        style: const TextStyle(fontWeight: FontWeight.bold));
    final feeEdit = TextButton(
      onPressed: () => _openSessionForm(context, s),
      child: const Text('Nhập / sửa'),
    );
    final feeOwnLine = stackListAmount(context);

    final list = ListView(
      key: const PageStorageKey('tab-nguoi-di'),
      padding: _listPadding(context),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Wrap thay Row: máy nhỏ / chữ lớn thì số suất xuống dòng thay vì
                // tràn qua mép thẻ.
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                            voting
                                ? (s.voteExpired ? Icons.timer_off_outlined : Icons.how_to_vote)
                                : Icons.lock,
                            size: 20),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                              !voting
                                  ? 'Đã chốt danh sách'
                                  : s.voteExpired
                                      ? 'Hết hạn vote (sẽ tự chốt)'
                                      : 'Đang vote',
                              style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    // Đếm SUẤT (người vote + đính kèm), không đếm số người bấm vote.
                    // Bề ngang cố định: "· đủ người" hiện ra không đẩy số suất
                    // xuống dòng mới.
                    _SteadyText(
                      '${s.seatsTaken}${max != null ? '/$max' : ''} suất'
                      '${s.isFull ? ' · đủ người' : ''}',
                      reserve: [
                        '${_wideCount(s.seatsTaken)}${max != null ? '/$max suất · đủ người' : ' suất'}',
                      ],
                      end: true,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (s.createdByName.isNotEmpty) 'Người tạo: ${s.createdByName}',
                    'Hạn vote: ${fmtDateTime(s.effectiveVoteDeadline)}',
                    s.maxPlayers == null ? 'Không giới hạn số người' : 'Giới hạn ${s.maxPlayers} người',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => ShareService.shareText(
                          context, ShareService.voteText(store, s)),
                      icon: const Icon(Icons.campaign),
                      label: const Text('Tạo vote lên Zalo'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _importFromZalo,
                      icon: const Icon(Icons.download),
                      label: const Text('Dán kết quả từ Zalo'),
                    ),
                    if (voting)
                      FilledButton.icon(
                        onPressed: s.seatHolders.isEmpty ? null : _closeVote,
                        icon: const Icon(Icons.check_circle),
                        label: const Text('Chốt danh sách'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (store.settings.hasZaloBot) _botCard(context, store, s, voting),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.sports_tennis, size: 20),
                    const SizedBox(width: 8),
                    // Chữ lớn thì số tiền xuống dòng, nút "Nhập / sửa" vẫn nằm
                    // trong thẻ và bấm được.
                    Expanded(child: feeTitle),
                    if (!feeOwnLine) feeEdit,
                  ],
                ),
                if (feeOwnLine) Align(alignment: AlignmentDirectional.centerEnd, child: feeEdit),
                if (s.courtFee > 0) ...[
                  _SteadyText(
                    '• ${st.participants} người (${billed.seatHolders.length} người đi + '
                    '${billed.totalCompanions} đính kèm$guests) → ${vnd(st.perHead)}/người',
                    reserve: [
                      '• ${_wideCount(st.participants)} người (${_wideCount(billed.seatHolders.length)} '
                          'người đi + ${_wideCount(billed.totalCompanions)} đính kèm$guests) '
                          '→ $wideFee/người',
                    ],
                  ),
                  _SteadyText(
                    '• Quỹ chung trả: ${vnd(st.commonUsed)} (quỹ chung có $fund)',
                    reserve: ['• Quỹ chung trả: $wideFee (quỹ chung có $fund)'],
                  ),
                  if (st.guestCash > 0)
                    _SteadyText('• Khách trả tiền mặt: ${vnd(st.guestCash)}',
                        reserve: ['• Khách trả tiền mặt: $wideFee']),
                  // Theo SUẤT: người kèm N người trả N+1 suất. Lấy số lớn nhất của
                  // từng người thì ra số của người có đính kèm, đọc như mọi người
                  // đều bị trừ gấp đôi.
                  _SteadyText(
                    '• Mỗi suất bị trừ: ${vnd(perSeat)} (đi kèm N người thì trả N+1 suất)',
                    reserve: ['• Mỗi suất bị trừ: $wideFee (đi kèm N người thì trả N+1 suất)'],
                  ),
                  // Có giới hạn thì luôn có dòng này (đổi chữ khi vượt), không
                  // để nó hiện ra lúc tích quá giới hạn.
                  if (voting && max != null)
                    _SteadyText(
                      over > 0
                          ? '• Vượt giới hạn $over suất: người vote sau cùng sẽ bị cắt khi '
                              'chốt nên chưa tính tiền'
                          : '• Quá $max suất thì người vote sau cùng sẽ bị cắt khi chốt, '
                              'không tính tiền',
                      reserve: [
                        '• Vượt giới hạn ${_wideCount(over)} suất: người vote sau cùng sẽ bị '
                            'cắt khi chốt nên chưa tính tiền',
                        '• Quá $max suất thì người vote sau cùng sẽ bị cắt khi chốt, '
                            'không tính tiền',
                      ],
                    ),
                  if (voting)
                    const Text('• Đang vote: số dự kiến, trừ vào quỹ khi chốt danh sách',
                        style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic)),
                ],
                if (s.courtImageBase64 != null) ...[
                  const SizedBox(height: 8),
                  Base64Image(s.courtImageBase64!, height: 160),
                ],
              ],
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.person_add_alt),
          title: const Text('Khách (ngoài danh sách)'),
          subtitle: Text('${s.guestCount} người · chia tiền sân, trả tiền mặt'),
          trailing: const Icon(Icons.edit),
          onTap: _editGuests,
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Bấm vào tên để đánh dấu đi / không đi · tiền tự tính lại',
              style: TextStyle(fontSize: 12)),
        ),
        for (final p in players) _playerTile(store, s, p, voting),
        KeepScrollExtentOnGrow.end,
      ],
    );
    // Dải "đừng tắt app" (vote Zalo chưa lưu xong, lần sửa chậm...) mất đi lúc
    // đang cuộn sát cuối danh sách: khung nhìn cao thêm mà bên dưới hết dòng,
    // iOS kéo cả danh sách xuống đúng lúc quản lý đang tích tên, chạm tiếp trúng
    // người phía trên. Giữ chỗ trống tới khi người dùng cuộn lên.
    return KeepScrollExtentOnGrow(child: list);
  }

  Widget _botCard(BuildContext context, TeamStore store, Session s, bool voting) {
    final settings = store.settings;
    final String? statusLine;
    if (voting && settings.zaloWebhookMode) {
      statusLine = 'Webhook đang bật: vote từ Zalo tự về, không cần giữ màn hình này.';
    } else if (voting && !store.isAdmin) {
      // Chỉ máy quản trị lấy tin từ Zalo (xem _canPoll).
      statusLine = 'Vote Zalo do máy quản trị xử lý.';
    } else if (_slowApplies > 0) {
      statusLine = _votesWaiting;
    } else {
      statusLine = _botError ?? _botStatus ?? (_polling ? 'Đang chờ vote từ Zalo...' : null);
    }
    // Máy này tự hỏi Zalo cho buổi đang vote: dòng trạng thái đổi theo tin về
    // trong nền (đang chờ, đã nhận vote, lỗi kết nối, chưa lưu xong...) ngay
    // trên danh sách tên. Giữ nó cao cố định: đủ cho câu "chưa lưu xong" (không
    // cắt mất "đừng tắt app") và ít nhất hai dòng; câu tự do (tên người vote,
    // câu lỗi) dùng hết số dòng đó rồi mới cắt "…". Cao lên thấp xuống là mọi
    // dòng tên tụt theo đúng lúc quản lý đang tích, lần chạm sau trúng người
    // khác.
    final steadyStatus = voting && store.isAdmin && !settings.zaloWebhookMode;
    const statusStyle = TextStyle(fontSize: 12);
    return Card(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.smart_toy_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Zalo Bot: ${settings.zaloBotName}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            if (steadyStatus)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _SteadyText(statusLine ?? '',
                    reserve: const ['\n', _votesWaiting],
                    fitReserve: statusLine != _votesWaiting,
                    style: statusStyle),
              )
            else if (statusLine != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(statusLine, style: statusStyle),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (voting)
                  FilledButton.icon(
                    onPressed: _botBusy ? null : () => _sendViaBot(asVote: true),
                    icon: _botAction == 'send' ? const ButtonSpinner() : const Icon(Icons.send),
                    // Chừa sẵn bề ngang của nhãn dài: gửi xong nhãn dài ra thì
                    // hàng nút xếp lại, "Đồng bộ ngay" rớt xuống dòng, thẻ tiền
                    // sân và mọi dòng tên bên dưới tụt theo.
                    label: _SteadyText(
                        s.zaloVoteMessageId.isEmpty ? 'Gửi vote qua bot' : 'Gửi lại vote qua bot',
                        reserve: const ['Gửi lại vote qua bot']),
                  ),
                if (!voting)
                  FilledButton.tonalIcon(
                    onPressed: _botBusy ? null : () => _sendViaBot(asVote: false),
                    icon: _botAction == 'send' ? const ButtonSpinner() : const Icon(Icons.send),
                    label: const Text('Gửi danh sách qua bot'),
                  ),
                OutlinedButton.icon(
                  onPressed: _botBusy ? null : _syncNow,
                  icon: _botAction == 'sync' ? const ButtonSpinner() : const Icon(Icons.sync),
                  label: const Text('Đồng bộ ngay'),
                ),
              ],
            ),
            if (s.zaloPending.isNotEmpty) ...[
              const Divider(),
              const Text('Tin chưa khớp được tên (bấm Gán để chọn người):',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              for (final p in s.zaloPending) _pendingTile(p),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pendingTile(ZaloPendingVote p) {
    final busy = _assigning.contains(_pendingKey(p));
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        p.vote == null
            ? Icons.help_outline
            : (p.vote! ? Icons.thumb_up_alt_outlined : Icons.thumb_down_alt_outlined),
        size: 20,
      ),
      title: Text(_pendingName(p)),
      subtitle: Text('"${p.text}"', maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: busy
          ? const Padding(padding: EdgeInsets.all(12), child: ButtonSpinner())
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(onPressed: () => _assignPending(p), child: const Text('Gán')),
                // Tách xa nút Gán: chạm trượt sang là bỏ mất vote của người đó.
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Bỏ qua tin này',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => _dismissPending(p),
                ),
              ],
            ),
    );
  }

  /// Mọi câu trạng thái một dòng tên có thể đổi qua khi chạm: dòng phụ luôn
  /// cao bằng câu dài nhất, tích / bỏ tích hay thêm người đính kèm không làm
  /// dòng cao lên thấp xuống.
  static const _statuses = ['Chưa trả lời', 'Không đi', 'Đi · kèm 9 người', 'Vote đi · hết chỗ'];

  /// Lề phải của dòng tên: ô tích nằm đúng chỗ cũ (thẳng cột với trước đây).
  static const _rowEnd = 20.0;

  /// Bề ngang ô tích, và của chỗ chừa cho nút người đính kèm (vùng chạm 48pt).
  static const _slot = 48.0;

  /// Một dòng người chơi: chạm vào dòng (tên, ô tích, chỗ trống) là đi /
  /// không đi. Bên trái ô tích luôn chừa sẵn chỗ cho nút người đính kèm: tích
  /// xong nút hiện ngay trong dòng đó, không chèn thêm hàng nào nên các dòng
  /// dưới không xê dịch. Trước đây tích tên là chèn hàng bộ đếm, nút "+" rơi
  /// đúng chỗ ô tích của người kế tiếp: bấm tiếp là thêm người đính kèm (mất
  /// thêm một suất tiền) thay vì tích người đó.
  Widget _playerTile(TeamStore store, Session s, Player p, bool voting) {
    final going = s.seatHolders.contains(p.id);
    final n = s.companionsOf(p.id);
    final String status;
    if (going) {
      status = n > 0 ? 'Đi · kèm $n người' : 'Đi';
    } else if (s.votes.containsKey(p.id)) {
      // Đã chốt mà vote "đi" vẫn không có tên: bị cắt vì hết chỗ lúc chốt.
      // Ghi "Không đi" thì người xem tưởng họ tự rút.
      status = !voting && s.votes[p.id] == true ? 'Vote đi · hết chỗ' : 'Không đi';
    } else {
      status = 'Chưa trả lời';
    }
    // Vote không cần mã bảo mật: người thường ghi thẳng trường votes (rules
    // chỉ cho đổi votes của buổi đang mở vote).
    void answer(bool v) => _answer(store, s, p, v, voting);
    return Stack(
      // Theo người, không theo chỗ trong danh sách (xem _order).
      key: ValueKey('nguoi-${p.id}'),
      children: [
        // Cả dòng là MỘT ô tích với VoiceOver (tên, trạng thái, đã tích chưa),
        // như CheckboxListTile; nút người đính kèm nằm ngoài để được đọc và
        // bấm riêng. Chạm do InkWell nhận: ListTile.onTap còn gắn thêm nhãn
        // "nút" cho cả dòng.
        MergeSemantics(
          child: InkWell(
            onTap: () => answer(!going),
            child: ListTile(
              contentPadding: const EdgeInsetsDirectional.only(start: 16, end: _rowEnd),
              // Khe hẹp hơn mặc định một chút: đã chừa chỗ nút người đính kèm,
              // bớt khe để tên dài ít phải xuống dòng.
              horizontalTitleGap: 12,
              leading: CircleAvatar(radius: 16, child: Text(initialOf(p.name))),
              title: Text(p.active ? p.name : '${p.name} · đã tạm ngưng'),
              subtitle: _SteadyText(status, reserve: _statuses),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(width: _slot),
                  SizedBox.square(
                    dimension: _slot,
                    child: Center(
                      child: Checkbox(value: going, onChanged: (v) => answer(v ?? false)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (going && (voting || store.isAdmin))
          PositionedDirectional(
            top: 0,
            bottom: 0,
            end: _rowEnd + _slot,
            width: _slot,
            // Cả cột cao bằng dòng thuộc về nút: chạm lệch lên / xuống một
            // chút vẫn mở hộp người đính kèm, không bỏ tích nhầm (bỏ tích là
            // mất luôn người đính kèm).
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: () => _editCompanions(p),
              child: Center(
                child: IconButton(
                  tooltip: 'Người đính kèm của ${p.name}',
                  onPressed: () => _editCompanions(p),
                  icon: Badge(
                    isLabelVisible: n > 0,
                    label: Text('$n'),
                    child: const Icon(Icons.person_add_alt_1_outlined),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Chọn số người đính kèm (đi cùng, tiền sân / tiền nước trừ vào người vote).
/// Nút −/+ đủ lớn, "−" tắt ở 0; chỉ lưu khi bấm Xong, chạm nhầm thì Huỷ.
class _CompanionDialog extends StatefulWidget {
  const _CompanionDialog({required this.name, required this.initial, required this.limit});
  final String name;
  final int initial;

  /// Nhiều nhất được chọn (người thường: theo số chỗ còn lại).
  final int limit;

  @override
  State<_CompanionDialog> createState() => _CompanionDialogState();
}

class _CompanionDialogState extends State<_CompanionDialog> {
  late int _n = widget.initial;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final big = IconButton.styleFrom(minimumSize: const Size.square(48));
    return AlertDialog(
      // Chữ lớn trên máy nhỏ: cuộn được, không bóp mất hàng nút.
      scrollable: true,
      // Tiêu đề ngắn, hàng −/+ (thứ duy nhất để bấm) đứng đầu, tên chỉ nói một
      // lần ở dưới nó. Chữ lớn trên máy nhỏ mà tên dài ở cả tiêu đề lẫn lời
      // giải thích thì hàng −/+ bị đẩy xuống sau hàng Huỷ / Xong lúc hộp vừa
      // mở, chạm chỗ "+" lấp ló là trúng Xong. VoiceOver vẫn đọc đủ tên.
      title: Text('Người đính kèm', semanticsLabel: 'Người đính kèm của ${widget.name}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                style: big,
                tooltip: 'Bớt 1 người đính kèm',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: _n > 0 ? () => setState(() => _n--) : null,
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 56),
                child: Text('$_n',
                    textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
              ),
              IconButton(
                style: big,
                tooltip: 'Thêm 1 người đính kèm',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: _n < widget.limit ? () => setState(() => _n++) : null,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('Đi cùng ${widget.name}. Tiền sân, tiền nước của người đính kèm trừ vào '
              'người này.'),
          // Luôn hiện (không hiện ra lúc chạm tới giới hạn): hộp không đổi cỡ
          // dưới ngón tay đang bấm "+".
          if (widget.limit < 9) Text('Buổi còn chỗ cho tối đa ${widget.limit} người đính kèm.'),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Huỷ')),
        FilledButton(onPressed: () => Navigator.pop(context, _n), child: const Text('Xong')),
      ],
    );
  }
}

/// Chọn người chơi cho một tin Zalo chưa khớp tên: người có tên gần giống tên
/// Zalo lên đầu, còn lại xếp theo vần; đông người thì có ô tìm. Chọn nhầm là
/// vote Zalo của người đó về sau đổ cho người khác, nên dòng phải đủ cao và
/// có nút Huỷ rõ ràng.
class _AssignPlayerDialog extends StatefulWidget {
  const _AssignPlayerDialog({required this.zaloName, required this.players});
  final String zaloName;
  final List<Player> players;

  @override
  State<_AssignPlayerDialog> createState() => _AssignPlayerDialogState();
}

class _AssignPlayerDialogState extends State<_AssignPlayerDialog> {
  /// Đông hơn ngần này thì hiện ô tìm.
  static const _searchFrom = 9;

  /// Bàn phím đã che thêm ngần này (so với lúc cất) thì hộp gọn hẳn. Nhỏ hơn
  /// phần bàn phím nhỏ nhất (216pt) còn che thêm khi có dải "đừng tắt app" cao
  /// nhất nằm sau nó: bàn phím mở hẳn thì hộp luôn gọn hẳn, dải hiện / mất cũng
  /// không đổi gì. Đủ lớn để nút Huỷ vẫn đi lên cùng bàn phím (lề và khoảng đệm
  /// dưới nó bớt tổng cộng 32pt, chậm hơn bàn phím lên).
  static const _compactAt = 100.0;

  /// Ô tìm giữ nguyên (con trỏ, chữ đang gõ) khi xoay máy đổi bố cục hộp.
  final _searchKey = GlobalKey();

  final _query = TextEditingController();
  late final List<Player> _sorted;
  late final List<Player> _close;

  /// Các chữ của tên (bỏ dấu, viết thường), bỏ emoji / ký hiệu.
  static Set<String> _words(String name) => {
        for (final w in normalizeVi(name).split(' '))
          if (w.length >= 2 && RegExp('[a-z0-9]').hasMatch(w)) w,
      };

  @override
  void initState() {
    super.initState();
    _sorted = sortedVi(widget.players, (p) => p.name);
    final zalo = _words(widget.zaloName);
    final shared = {for (final p in _sorted) p: _words(p.name).intersection(zalo).length};
    // Trùng nhiều chữ hơn đứng trước; cùng số chữ thì giữ thứ tự vần.
    _close = [
      for (var k = zalo.length; k >= 1; k--)
        for (final p in _sorted)
          if (shared[p] == k) p,
    ].take(5).toList();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Widget _tile(Player p) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 24),
        title: Text(p.name),
        onTap: () => Navigator.pop(context, p),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
          child: Text(text,
              style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
        );
    final q = normalizeVi(_query.text);
    final found = [
      for (final p in _sorted)
        if (normalizeVi(p.name).contains(q)) p,
    ];
    // Bàn phím tìm tên đang mở: hộp dùng gần hết phần màn còn lại (lề nhỏ,
    // tiêu đề một dòng). Chữ lớn trên iPhone SE mà để như thường thì tiêu đề,
    // ô tìm và nút Huỷ chiếm hết chỗ, gõ xong không thấy tên nào để chọn.
    //
    // Gọn dần theo phần màn hình bàn phím đã che thêm (ngoài vùng thanh Home),
    // ngay trong từng khung hình. Đổi một lần ở khung đầu / cuối của lần bàn phím
    // trượt thì khoảng đệm nhảy ngay mà lề ngoài hộp lại trượt 100ms (hiệu ứng
    // của Dialog): bàn phím lên mà nút Huỷ tụt xuống, cất bàn phím rồi mà hộp còn
    // trôi thêm vài khung, chạm tên ngay lúc đó trúng người khác. Đo ở đây, ngoài
    // [FollowKeyboard] (bọc bên dưới bỏ bàn phím khỏi MediaQuery của hộp).
    final covered = MediaQuery.paddingOf(context).bottom +
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.viewPaddingOf(context).bottom;
    final f = (covered / _compactAt).clamp(0.0, 1.0);
    double lerp(double from, double to) => from + (to - from) * f;
    // Tiêu đề thành một dòng (hay ngược lại) đúng một lần, giữa lúc bàn phím
    // đang trượt.
    final oneLine = f >= 0.5;
    // Xoay ngang: màn thấp, bàn phím che quá nửa, riêng tiêu đề + ô tìm + nút Huỷ
    // đã cao hơn phần còn lại. Tiêu đề, ô tìm và các tên cuộn chung (nút Huỷ vẫn
    // ghim dưới) thay vì để hộp tràn, mất ô tìm hay hàng nút.
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final names = <Widget>[
      if (q.isNotEmpty) ...[
        for (final p in found) _tile(p),
        if (found.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Không có ai tên như vậy'),
          ),
      ] else ...[
        if (_close.isNotEmpty) ...[
          header('Gần giống tên Zalo'),
          for (final p in _close) _tile(p),
          header('Những người khác (A–Z)'),
        ],
        for (final p in _sorted)
          if (!_close.contains(p)) _tile(p),
      ],
    ];
    final dialog = AlertDialog(
      // Lề quanh hộp do Padding bên ngoài lo, đổi ngay trong khung hình (Dialog
      // tự lo thì trượt 100ms mỗi lần lề đổi).
      insetPadding: EdgeInsets.zero,
      scrollable: landscape,
      titlePadding: EdgeInsets.fromLTRB(24, lerp(24, 12), 24, 0),
      title: Text('"${widget.zaloName.isEmpty ? '(không tên)' : widget.zaloName}" là ai?',
          maxLines: oneLine ? 1 : null, overflow: oneLine ? TextOverflow.ellipsis : null),
      contentPadding: EdgeInsets.only(top: lerp(12, 8)),
      actionsPadding: EdgeInsets.fromLTRB(24, 0, 24, lerp(24, 8)),
      // Rộng hết hộp: danh sách cuộn không đo được bề rộng tự nhiên.
      content: SizedBox(
        width: double.maxFinite,
        child: FocusTraversalGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.players.length >= _searchFrom)
                Padding(
                  key: _searchKey,
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: TextField(
                    controller: _query,
                    autocorrect: false,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.search,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Tìm tên',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              if (landscape)
                ...names
              else
                Flexible(child: ListView(shrinkWrap: true, children: names)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Huỷ')),
      ],
    );
    // Co theo bàn phím ngay trong cùng khung hình (xem [FollowKeyboard]): hộp
    // Material tự co theo bàn phím nhưng trễ 100ms, nên lúc đang gõ tìm tên mà
    // dải "đừng tắt app" hiện ra / mất đi (một lần lưu khác vừa chậm / vừa xong)
    // là cả hộp giật lên xuống, chạm Huỷ hay chọn tên trúng chỗ khác; bàn phím
    // trượt lên thì nút Huỷ nằm dưới bàn phím mấy khung hình. Bọc ở đây, không ở
    // builder của showDialog: [covered] phải thấy bàn phím.
    return FollowKeyboard(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: lerp(40, 16), vertical: lerp(24, 8)),
        child: dialog,
      ),
    );
  }
}

// ============================================================ DRINKS TAB
class _DrinksTab extends StatefulWidget {
  const _DrinksTab({required this.session, required this.onMutate});
  final Session session;
  final MutateFn onMutate;

  @override
  State<_DrinksTab> createState() => _DrinksTabState();
}

class _DrinksTabState extends State<_DrinksTab> {
  /// Thứ tự các thẻ đang hiện. Thẻ đã hiện giữ nguyên chỗ cho tới khi rời
  /// tab: bớt chai cuối của người không còn trong danh sách là thẻ biến mất,
  /// vote mới về là thẻ chen vào giữa, các thẻ dưới xê dịch đúng lúc đang bấm.
  List<String> _order = const [];

  Session get session => widget.session;

  Future<void> _editPrice(BuildContext context, DrinkType t, int current) async {
    // Hỏi mã trước khi mở hộp: gõ giá xong mới bị từ chối là mất giá vừa gõ.
    if (!await requireAdmin(context) || !context.mounted) return;
    final store = TeamScope.of(context);
    final text = current.toString();
    // Chọn sẵn giá cũ: gõ giá mới là thay luôn, không dính vào sau số cũ.
    final ctrl = TextEditingController(text: text)
      ..selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    var applyGlobally = true;
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      // Chạm vùng tối chỉ để cất bàn phím, không mất giá đang gõ; Huỷ mới đóng.
      barrierDismissible: false,
      // Co theo bàn phím ngay (xem [FollowKeyboard]): dải "đừng tắt app" hiện /
      // mất lúc đang gõ giá thì hộp không giật, bàn phím trượt lên thì nút Lưu
      // không nằm dưới bàn phím.
      builder: (ctx) => FollowKeyboard(child: StatefulBuilder(
        builder: (ctx, setState) {
          void submit() {
            if (form.currentState!.validate()) Navigator.pop(ctx, true);
          }

          return AlertDialog(
            // Cuộn được: chữ lớn + bàn phím trên iPhone SE không còn đủ chỗ,
            // dòng tích đè lên nút Huỷ / Lưu.
            scrollable: true,
            title: Text('Giá ${t.name} buổi này'),
            content: Form(
              key: form,
              child: FocusTraversalGroup(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Phím Xong chỉ cất bàn phím: dưới ô giá còn ô "giá mặc
                    // định" có thể muốn bỏ tích. Chỉ nút Lưu mới lưu.
                    AmountField(controller: ctrl, label: 'Giá', autofocus: true),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: applyGlobally,
                      onChanged: (v) => setState(() => applyGlobally = v ?? true),
                      title: const Text('Lưu làm giá mặc định từ ngày này'),
                      subtitle: const Text('Các buổi sau sẽ dùng giá này nếu không sửa'),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
              FilledButton(onPressed: submit, child: const Text('Lưu')),
            ],
          );
        },
      )),
    );
    if (ok != true || !context.mounted) return;
    final price = parseAmount(ctrl.text);
    // Giá của buổi hiện ngay (hàng đợi lưu chung); giá mặc định lưu riêng,
    // hỏng thì báo chứ không im lặng.
    final saving =
        widget.onMutate((l) => l.copyWith(drinkPrices: {...l.drinkPrices, t.id: price}));
    if (applyGlobally) {
      try {
        final acked = await waitForWrite(
            store.repo.setDrinkPrice(store.drinkTypeById(t.id) ?? t, session.date, price));
        if (!acked && context.mounted) {
          showSnack(context, 'Giá mặc định đã lưu trên máy, sẽ gửi lên khi có mạng');
        }
      } catch (e) {
        if (context.mounted) showSnack(context, 'Không lưu được giá mặc định: ${friendlyError(e)}');
      }
    }
    await saving;
  }

  /// Cộng/trừ số lượng nước, đồng thời "đóng băng" giá của loại nước vào buổi
  /// nếu chưa có (để sau này đổi giá mặc định không ảnh hưởng buổi đã tính).
  Future<void> _changeQty(String pid, DrinkType t, int delta, int fallbackPrice) =>
      widget.onMutate((l) {
        final drinks = {for (final e in l.drinks.entries) e.key: {...e.value}};
        final m = drinks.putIfAbsent(pid, () => {});
        final qty = (m[t.id] ?? 0) + delta;
        if (qty <= 0) {
          m.remove(t.id);
        } else {
          m[t.id] = qty;
        }
        if (m.isEmpty) drinks.remove(pid);
        final prices = l.drinkPrices.containsKey(t.id)
            ? l.drinkPrices
            : {...l.drinkPrices, t.id: fallbackPrice};
        return l.copyWith(drinks: drinks, drinkPrices: prices);
      });

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final s = session;
    final types = store.drinkTypes.where((t) => t.active).toList();
    // Buổi đã chốt còn lần sửa chưa lưu xong thì kho tính lại theo số chai
    // đang hiện (cùng phép tính với tin tổng kết gửi Zalo).
    final st = store.settlementOf(s);
    // Giá của buổi: ưu tiên giá đã lưu trong buổi, không có thì lấy theo ngày.
    int priceOf(DrinkType t) => s.drinkPrices[t.id] ?? t.priceOn(s.date);

    if (types.isEmpty) {
      return const EmptyHint('Chưa có loại nước.\nThêm ở Cài đặt → Loại nước & giá.',
          icon: Icons.local_drink_outlined);
    }
    if (s.seatHolders.isEmpty) {
      return const EmptyHint('Chưa có ai đi buổi này.\nTích tên ở tab Người đi trước.',
          icon: Icons.people_outline);
    }

    // Cùng một danh sách với tab Người đi: ai đang giữ chỗ (kể cả người vote
    // qua Zalo chưa được tích tay) đều ghi nước được. Người đính kèm đứng ngay
    // sau người đi cùng họ, không dồn xuống cuối danh sách.
    final wanted = <String>{
      for (final id in s.seatHolders) ...[
        id,
        for (var n = 1; n <= s.companionsOf(id); n++) Session.companionId(id, n),
      ],
      ...s.drinks.keys,
    };
    // Thẻ đang hiện giữ chỗ (thẻ người đính kèm thì chỉ khi họ còn đi), thẻ
    // mới thêm vào cuối.
    final ids = _order = [
      for (final id in _order)
        if (wanted.contains(id) || !Session.isCompanionId(id)) id,
      for (final id in wanted)
        if (!_order.contains(id)) id,
    ];
    final error = Theme.of(context).colorScheme.error;
    // Ô số chai rộng đủ hai chữ số ở mọi cỡ chữ: chật quá thì "10" xuống
    // thành hai dòng, thẻ cao lên dưới ngón tay đang bấm "+".
    final qtyWidth = math.max(28.0, MediaQuery.textScalerOf(context).scale(20) + 8);
    final total = st.totalDrinks;
    // Chữ trợ năng rất lớn: số tiền xuống dưới tên, nhãn loại nước lên trên
    // hàng −/n/+. Đứng chung một hàng thì phần chừa cho số tiền và các nút lấy
    // gần hết bề ngang, tên và giá bị bẻ giữa chữ ("Nguy|ễn", "(12.00|0đ)").
    // Cỡ chữ thường vẫn chung hàng như cũ.
    final stack = stackListAmount(context);

    Widget drinkRow(String pid, DrinkType t) {
      final label = Text('${t.name} (${vnd(priceOf(t))})');
      final controls = <Widget>[
        // Nút đủ lớn (48pt) và có nhãn cho VoiceOver: thao tác lặp nhiều nhất
        // của tab này.
        IconButton(
          tooltip: 'Bớt 1 ${t.name} của ${store.playerName(pid)}',
          icon: const Icon(Icons.remove_circle_outline),
          onPressed:
              s.drinkQty(pid, t.id) == 0 ? null : () => _changeQty(pid, t, -1, priceOf(t)),
        ),
        SizedBox(
          width: qtyWidth,
          child: Text('${s.drinkQty(pid, t.id)}',
              textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        IconButton(
          tooltip: 'Thêm 1 ${t.name} cho ${store.playerName(pid)}',
          icon: const Icon(Icons.add_circle_outline),
          onPressed: () => _changeQty(pid, t, 1, priceOf(t)),
        ),
      ];
      if (!stack) return Row(children: [Expanded(child: label), ...controls]);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(right: 8), child: label),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Row(mainAxisSize: MainAxisSize.min, children: controls),
          ),
        ],
      );
    }

    final list = ListView(
      key: const PageStorageKey('tab-nuoc'),
      padding: _listPadding(context),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Giá nước buổi này (bấm để sửa)',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final t in types)
                      ActionChip(
                        avatar: const Icon(Icons.local_drink, size: 16),
                        label: Text('${t.name}: ${vnd(priceOf(t))}'),
                        onPressed: () => _editPrice(context, t, priceOf(t)),
                      ),
                  ],
                ),
                // Luôn hiện, kể cả 0đ, và chừa chỗ cho số tiền dài nhất: dòng
                // này hiện ra lúc ghi chai đầu tiên là mọi thẻ tụt xuống, bấm
                // "+" lần hai rơi vào loại nước khác.
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _SteadyText('Tổng tiền nước: ${vnd(total)}',
                      reserve: ['Tổng tiền nước: ${_wideAmount(math.max(total, 1000000))}'],
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        ),
        for (final pid in ids)
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _nameAndAmount(
                      Text(store.playerName(pid),
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      // Chừa sẵn chỗ cho số tiền: tên không bị bóp lại (xuống
                      // dòng, thẻ cao lên) lúc ghi chai đầu tiên.
                      _SteadyText(
                        (st.drinkPerPlayer[pid] ?? 0) == 0
                            ? ''
                            : '-${vnd(st.drinkPerPlayer[pid]!)}',
                        reserve: [
                          '-${_wideAmount(math.max(st.drinkPerPlayer[pid] ?? 0, 100000))}',
                        ],
                        end: !stack,
                        style: TextStyle(color: error, fontWeight: FontWeight.bold),
                      ),
                      stack: stack,
                    ),
                  ),
                  for (final t in types) drinkRow(pid, t),
                ],
              ),
            ),
          ),
        KeepScrollExtentOnGrow.end,
      ],
    );
    // Dải "đừng tắt app" mất đi lúc đang cuộn sát cuối: không kéo các thẻ xuống
    // dưới ngón tay đang bấm "+" (xem tab Người đi).
    return KeepScrollExtentOnGrow(child: list);
  }

  /// Tên người và số tiền nước: cuối dòng như thường, chữ rất lớn thì số tiền
  /// xuống dưới tên ([stack]).
  static Widget _nameAndAmount(Widget name, Widget amount, {required bool stack}) => stack
      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, amount])
      : Row(children: [Expanded(child: name), amount]);
}

// =========================================================== SUMMARY TAB
class _SummaryTab extends StatelessWidget {
  const _SummaryTab({required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final s = session;
    // Cùng chỗ tính với tin "Gửi tổng kết lên Zalo" (ShareService đọc TeamStore):
    // buổi đã chốt còn lần sửa chưa lưu xong thì kho tính lại theo bản đang
    // hiện. Tính riêng ở đây là tab một số, tin gửi cả nhóm một số.
    final st = store.settlementOf(s);
    int balanceAfter(String pid) => store.balanceAfter(s, pid);
    final voting = s.status == SessionStatus.voting;
    // Người bị tính tiền: đang vote thì như thể chốt ngay (đã cắt theo giới hạn).
    final billed = s.asClosed();
    final low = billed.seatHolders
        .where((pid) => balanceAfter(pid) < store.settings.lowBalanceThreshold)
        .toList();
    final error = Theme.of(context).colorScheme.error;
    // Chữ trợ năng rất lớn: số tiền bị trừ xuống dưới tên như các danh sách
    // khác. Đứng cuối dòng thì dòng phụ còn chưa tới nửa bề ngang, số dư bị bẻ
    // giữa số ("2.2" / "18.334đ", đọc thành số khác).
    final stack = stackListAmount(context);

    Widget personTile(String pid) {
      final court = st.courtPerPlayer[pid] ?? 0;
      final drinks = st.drinkPerPlayer[pid] ?? 0;
      // Số bị trừ là con số quan trọng nhất: chữ đậm, không nhỏ hơn tên. Chữ
      // trợ năng rất lớn thì không phóng quá cỡ ListTrailing, kẻo tên bị bóp
      // còn mỗi dòng một chữ.
      final amount = ListTrailing(Text(
        '-${vnd(court + drinks)}',
        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: error),
      ));
      final charges = [
        if (court > 0) 'Sân ${vnd(court)}',
        if (drinks > 0) 'Nước ${vnd(drinks)}',
      ];
      // Số dư còn lại ở dòng phụ: ở cột phải nó chen với số bị trừ, cả hai bị
      // thu nhỏ còn 11–12pt. Mỗi khoản là một khối (như dòng tiền ở danh sách
      // buổi): hết chỗ thì cả "còn 2.218.334đ" xuống dòng, chữ "còn" không rời
      // số dư của nó.
      final details = Wrap(
        children: [
          for (var i = 0; i < charges.length; i++)
            Text('${charges[i]}${i < charges.length - 1 ? ' + ' : ' · '}'),
          Text('còn ${vnd(balanceAfter(pid))}'),
        ],
      );
      return ListTile(
        title: Text(billed.companionsOf(pid) > 0
            ? '${store.playerName(pid)} (+${billed.companionsOf(pid)} đính kèm)'
            : store.playerName(pid)),
        subtitle: stack
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [AmountUnderTitle(amount), details],
              )
            : details,
        trailing: stack ? null : amount,
      );
    }

    final list = ListView(
      key: const PageStorageKey('tab-tong-ket'),
      padding: _listPadding(context),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.title.isEmpty ? 'Buổi chơi' : s.title,
                    style: Theme.of(context).textTheme.titleMedium),
                Text(fmtWeekday(s.date)),
                if (s.location.isNotEmpty) Text('📍 ${s.location}'),
                if (voting)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text('Đang vote: số dự kiến, trừ vào quỹ khi chốt danh sách',
                        style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic)),
                  ),
                const Divider(),
                _row('Tiền sân', vnd(s.courtFee)),
                _row('Số người tính tiền', '${st.participants}'),
                _row('Mỗi đầu người', vnd(st.perHead)),
                _row('Quỹ chung trả', vnd(st.commonUsed)),
                if (st.guestCash > 0) _row('Khách trả tiền mặt', vnd(st.guestCash)),
                _row('Tổng tiền nước', vnd(st.totalDrinks)),
                if (s.note.isNotEmpty) ...[const Divider(), Text('📝 ${s.note}')],
                if (s.courtImageBase64 != null) ...[
                  const SizedBox(height: 8),
                  Base64Image(s.courtImageBase64!, height: 180),
                ],
              ],
            ),
          ),
        ),
        if (low.isNotEmpty)
          Card(
            color: Colors.orange.shade50,
            child: ListTile(
              leading: Icon(Icons.warning_amber, color: Colors.orange.shade800),
              title: const Text('Sắp hết quỹ sau buổi này'),
              subtitle: Text(low
                  .map((pid) => '${store.playerName(pid)} (${vnd(balanceAfter(pid))})')
                  .join(', ')),
            ),
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Từng người', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
        // Người đính kèm đã gộp tiền vào người vote → chỉ liệt kê người thật.
        for (final pid in {...billed.seatHolders, ...s.drinks.keys}.where((k) => !Session.isCompanionId(k)))
          personTile(pid),
        Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton.icon(
            onPressed: () =>
                ShareService.shareText(context, ShareService.sessionReport(store, s)),
            icon: const Icon(Icons.share),
            label: const Text('Gửi tổng kết lên Zalo'),
          ),
        ),
        KeepScrollExtentOnGrow.end,
      ],
    );
    // Dải "đừng tắt app" mất đi lúc đang cuộn sát cuối: nút "Gửi tổng kết lên
    // Zalo" không tụt xuống dưới ngón tay (xem tab Người đi).
    return KeepScrollExtentOnGrow(child: list);
  }

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(k)),
            Text(v, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );
}
