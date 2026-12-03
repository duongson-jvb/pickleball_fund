import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../services/team_store.dart';
import '../../services/zalo_bot_service.dart';
import '../../services/zalo_vote_sync.dart';
import '../../utils/text.dart';
import '../../widgets/admin_gate.dart';
import '../../widgets/common.dart';
import '../../widgets/slow_save_bar.dart';
import 'settings_screen.dart' show OneFieldDialog;

const _savedOffline = 'Đã lưu trên máy, sẽ gửi lên khi có mạng';

/// Vote lấy từ Zalo chưa lưu xong sau 8 giây (mất mạng): app vẫn lưu tiếp
/// khi có mạng, nhưng chỉ khi app còn chạy.
const _votesWaiting =
    '⏳ Mạng chậm, chưa lưu xong vote trong các tin này. App sẽ lưu tiếp khi có mạng (đừng tắt app).';

/// Như [_votesWaiting], cho tin của các lần "Tìm nhóm" trước, khi lần này đã
/// lưu xong, không nhận được tin nào, không gọi được Zalo hoặc còn đang nghe.
const _earlierWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin nhận trước đó. App sẽ '
    'lưu tiếp khi có mạng (đừng tắt app).';

/// Cả tin lần này lẫn tin các lần trước chưa lưu xong. Câu dài nhất: về sau
/// còn chờ bên nào thì đổi sang câu ngắn hơn của bên đó, dòng không cao lên.
const _bothWaiting = '⏳ Mạng chậm, chưa lưu xong vote trong các tin này và các tin nhận trước '
    'đó. App sẽ lưu tiếp khi có mạng (đừng tắt app).';

/// Thay câu [_votesWaiting] khi về sau vote đã lưu xong.
const _votesSaved = '✅ Đã lưu xong vote trong các tin này.';

/// Thay câu [_earlierWaiting] khi về sau vote đã lưu xong.
const _earlierSaved = '✅ Đã lưu xong vote trong các tin nhận trước đó.';

/// Thay câu [_bothWaiting] khi về sau vote của cả hai bên đã lưu xong.
const _bothSaved = '✅ Đã lưu xong vote trong các tin này và các tin nhận trước đó.';

/// Thay câu ⏳ ngay tại chỗ khi về sau lưu vote hỏng. Câu ngắn, cố định, không
/// bao giờ cao hơn câu ⏳ nó thay: câu kèm lỗi (vd. "Không kết nối được máy chủ,
/// kiểm tra mạng rồi thử lại") cao hơn câu ⏳ một dòng ở nhiều cỡ chữ, dòng
/// trạng thái cao lên là các thẻ nhóm bên dưới bị đẩy xuống dưới ngón tay. Lỗi
/// cụ thể báo bằng thanh thông báo, ngay lúc hỏng.
const _votesFailed = '❌ Chưa lưu được vote trong các tin này.';
const _earlierFailed = '❌ Chưa lưu được vote trong các tin nhận trước đó.';
const _bothFailed = '❌ Chưa lưu được vote trong các tin này và các tin nhận trước đó.';

/// Lời dặn ở dải dưới cùng màn hình ([SlowSaves]) khi còn vote lấy từ Zalo chưa
/// lưu xong mà dòng trạng thái không dặn nữa: đã rời màn Zalo Bot, hay dòng
/// trạng thái đang báo việc khác ("Kiểm tra & lưu", bật / tắt webhook).
const _savingVotes = 'Mạng yếu, đang lưu vote từ Zalo… Đừng tắt app.';

/// Dòng trạng thái của một lần bấm "Tìm nhóm", từ lúc lắng nghe tới khi có
/// kết quả, kèm việc lưu vote của các lần quá 8 giây chưa lưu xong.
class _RunLine {
  _RunLine(this.run, this.head);

  /// Lần bấm thứ mấy: kết quả lưu vote về muộn nhận ra lần của nó bằng số
  /// này, không so chữ (hai lần nhận cùng số tin thì chữ giống hệt nhau).
  final int run;

  /// "Đang lắng nghe…", rồi "Nhận được N tin…" (kèm lỗi lưu vote trong 8 giây
  /// đầu) hoặc lỗi gọi Zalo.
  String head;

  /// Vote của chính lần này quá 8 giây chưa lưu xong.
  bool late = false;

  /// Lúc có kết quả, vote của các lần trước còn chưa lưu xong: dòng này đã
  /// dặn đừng tắt app vì chúng, lưu xong thì báo lại.
  bool earlierLate = false;

  /// Lưu vote về muộn bị hỏng: của chính lần này / của các lần trước (dòng chỉ
  /// báo câu ngắn, lỗi cụ thể đã báo bằng thanh thông báo lúc hỏng).
  bool failed = false, earlierFailed = false;
}

/// Cài đặt Zalo Bot: token, nhóm nhận vote, kiểm tra kết nối, người đã liên kết.
class ZaloBotScreen extends StatefulWidget {
  const ZaloBotScreen({super.key});

  @override
  State<ZaloBotScreen> createState() => _ZaloBotScreenState();
}

class _ZaloBotScreenState extends State<ZaloBotScreen> {
  final _token = TextEditingController();
  bool _busy = false;
  bool _listening = false;
  String? _statusText;
  final List<ZaloUpdate> _seen = [];

  /// Dòng trạng thái. Đặt chữ mới (việc khác, hay "Tìm nhóm" lần nữa) là dòng
  /// cũ của "Tìm nhóm" không còn trên màn: thôi giữ chỗ cho nó, kết quả lưu
  /// vote về muộn không sửa vào chữ mới (xem [_lateResult]), và vote còn chưa
  /// lưu xong thì dặn đừng tắt app ở dải dưới cùng (xem [_syncNote]).
  String? get _status => _statusText;
  set _status(String? text) {
    _statusText = text;
    _line = null;
    _reserve = const [];
    _syncNote();
  }

  /// Số lần đã bấm "Tìm nhóm" (xem [_RunLine.run]).
  int _runs = 0;

  /// Các lần "Tìm nhóm" quá 8 giây vẫn chưa lưu xong vote (chưa xong, chưa
  /// hỏng). Còn lần nào thì dòng của "Tìm nhóm" còn dặn đừng tắt app, kể cả
  /// khi lần mới nhất đã xong hay không nhận được tin nào; dòng không còn (đã
  /// rời màn, dòng đang báo việc khác) thì dải dưới cùng dặn thay.
  final _unsaved = <int>{};

  /// Dải dưới cùng màn hình và thanh thông báo của app, lấy sẵn từ đầu: vote
  /// còn lưu tiếp cả khi màn đã đóng, lúc đó không còn [context] để tìm chúng.
  SlowSaves? _slowSaves;
  ScaffoldMessengerState? _messenger;

  /// Lời dặn đừng tắt app đang ở dải dưới cùng (xem [_syncNote]).
  SlowSave? _note;

  /// Màn đang đóng / đã đóng (rời màn Zalo Bot), việc lưu vote vẫn chạy tiếp.
  /// Trong [dispose] thì [mounted] vẫn còn đúng, nên cần cờ riêng.
  bool _gone = false;

  /// Dòng của "Tìm nhóm" đang hiện ở dòng trạng thái; null khi dòng trạng thái
  /// đang báo việc khác.
  _RunLine? _line;

  /// Bản ẩn các chữ cũ của dòng trạng thái, khi dòng đổi ngay tại chỗ vì kết
  /// quả lưu vote về muộn: câu kết quả thường ngắn hơn câu ⏳, dòng trạng thái
  /// thấp đi là các thẻ nhóm bên dưới trượt lên dưới ngón tay.
  List<String> _reserve = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final s = TeamScope.of(context).settings;
      _token.text = s.zaloBotToken;
      _webhookUrl.text = s.zaloWebhookUrl;
      _webhookSecret.text = s.zaloWebhookSecret.isEmpty ? _randomSecret() : s.zaloWebhookSecret;
      setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slowSaves = SlowSaves.of(context);
    _messenger = ScaffoldMessenger.of(context);
  }

  @override
  void dispose() {
    // Rời màn lúc vote lấy từ Zalo còn chưa lưu xong: dòng trạng thái mất theo
    // màn mà app vẫn lưu tiếp (tắt app là mất vote), nên dặn tiếp ở dải dưới
    // cùng tới khi lưu xong / hỏng. Mở lại màn thì dải vẫn dặn.
    _gone = true;
    _syncNote();
    _token.dispose();
    _webhookUrl.dispose();
    _webhookSecret.dispose();
    _secretFocus.dispose();
    super.dispose();
  }

  /// Còn lần "Tìm nhóm" chưa lưu xong vote mà dòng trạng thái không dặn đừng
  /// tắt app (màn đã đóng, hay dòng đang báo việc khác): dặn ở dải dưới cùng
  /// màn hình, tới khi các lần đó lưu xong / hỏng, hoặc dòng của "Tìm nhóm" hiện
  /// lại (dòng đó tự dặn cho mọi lần chưa lưu: không dặn hai chỗ cùng lúc).
  void _syncNote() {
    if (_unsaved.isNotEmpty && (_gone || _line == null)) {
      _note ??= _slowSaves?.begin(_savingVotes);
    } else {
      _note?.end();
      _note = null;
    }
  }

  /// Báo [text] bằng thanh thông báo của app: dùng được cả khi màn đã đóng
  /// (thanh hiện ở màn đang mở).
  void _tell(String text) {
    final messenger = _messenger;
    if (messenger == null || !messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _saveToken() async {
    final store = TeamScope.of(context);
    final token = _token.text.trim();
    if (token.isEmpty) {
      showSnack(context, 'Dán Bot Token vào trước');
      return;
    }
    if (!await requireAdmin(context) || !mounted) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final info = await _bot(store, token: token).getMe();
      // Mất mạng thì lệnh ghi chờ mãi, các nút cứ xám: quá 8 giây thì thôi đợi,
      // báo đã lưu trên máy (Firestore tự gửi khi có mạng).
      final acked = await waitForWrite(store.repo.updateSettings({
        'zaloBotToken': token,
        'zaloBotName': info.displayName,
      }));
      if (!mounted) return;
      setState(() => _status =
          '✅ Kết nối OK: ${info.displayName}${info.canJoinGroups ? ' · được phép vào nhóm' : ' · KHÔNG được vào nhóm'}');
      if (!acked) showSnack(context, _savedOffline);
    } catch (e) {
      if (mounted) setState(() => _status = '❌ ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Gỡ bot khỏi app. Hỏi mã quản trị TRƯỚC khi hỏi "Gỡ bot?": người thường
  /// bấm Gỡ xong mới bị máy chủ từ chối thì tưởng đã gỡ rồi lại thấy bot hiện lại.
  Future<void> _removeBot() async {
    final store = TeamScope.of(context);
    if (!await requireAdmin(context) || !mounted) return;
    if (!await confirm(context, 'Gỡ bot khỏi app?', okLabel: 'Gỡ') || !mounted) return;
    setState(() => _busy = true);
    try {
      final acked = await waitForWrite(store.repo.updateSettings({
        'zaloBotToken': '',
        'zaloBotName': '',
        'zaloGroupId': '',
        'zaloGroupName': '',
      }));
      if (!mounted) return;
      _token.clear();
      showSnack(context, acked ? 'Đã gỡ bot' : _savedOffline);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ------------------------------------------------------------- webhook
  final _webhookUrl = TextEditingController();
  final _webhookSecret = TextEditingController();
  final _secretFocus = FocusNode();

  /// Client Zalo theo cấu hình nhóm. Trên web dùng Worker làm proxy, lấy
  /// URL/secret đang gõ trong form (để dùng được ngay cả khi chưa bật webhook).
  ZaloBotService _bot(TeamStore store, {String? token, String? workerUrl, String? secret}) {
    final s = store.settings;
    final base = token == null
        ? s
        : TeamSettings(
            id: s.id,
            name: s.name,
            zaloBotToken: token,
            zaloWebhookUrl: s.zaloWebhookUrl,
            zaloWebhookSecret: s.zaloWebhookSecret,
          );
    return ZaloBotService.forTeam(
      base,
      store.repo.teamId,
      workerUrl: workerUrl ?? _webhookUrl.text.trim(),
      secret: secret ?? _webhookSecret.text.trim(),
    );
  }

  String _randomSecret() => randomSecret();

  Future<void> _enableWebhook() async {
    final store = TeamScope.of(context);
    var url = _webhookUrl.text.trim();
    final secret = _webhookSecret.text.trim();
    if (url.isEmpty || !url.startsWith('https://')) {
      showSnack(context, 'Nhập URL webhook dạng https://pickleball-zalo-webhook.vercel.app');
      return;
    }
    if (secret.length < 8) {
      showSnack(context, 'Secret cần ít nhất 8 ký tự (trùng với ZALO_SECRET trên Vercel)');
      return;
    }
    // Tự thêm /<mã nhóm> nếu người dùng chỉ dán URL gốc.
    final base = url.replaceAll(RegExp(r'/+$'), '');
    if (!base.endsWith('/${store.repo.teamId}')) url = '$base/${store.repo.teamId}';
    if (!await requireAdmin(context) || !mounted) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final msg = await _bot(store, workerUrl: url, secret: secret).setWebhook(url, secret);
      final verified = msg.startsWith('✅') || msg.startsWith('Đã');
      final acked = await waitForWrite(store.repo.updateSettings({
        'zaloWebhookUrl': url,
        'zaloWebhookSecret': secret,
        // Chỉ chuyển sang chế độ webhook khi Zalo xác minh thành công;
        // nếu không, app vẫn tự hỏi Zalo qua proxy để không mất vote.
        'zaloWebhookEnabled': verified,
      }));
      if (!verified) {
        // Zalo chặn getUpdates khi còn webhook → gỡ để app tự hỏi được.
        try {
          await _bot(store, workerUrl: url, secret: secret).deleteWebhook();
        } catch (_) {}
      }
      if (!mounted) return;
      _webhookUrl.text = url;
      setState(() => _status = verified
          ? 'Webhook: $msg'
          : 'Webhook chưa dùng được: $msg\nApp tiếp tục tự hỏi Zalo qua proxy (đã lưu URL/secret).');
      // Thanh thông báo: dòng trạng thái ở tận đầu màn, có thể đang khuất.
      if (!acked) showSnack(context, _savedOffline);
    } catch (e) {
      if (mounted) setState(() => _status = '❌ ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disableWebhook() async {
    final store = TeamScope.of(context);
    if (!await requireAdmin(context) || !mounted) return;
    setState(() => _busy = true);
    try {
      await _bot(store).deleteWebhook();
      // Giữ URL/secret để bản web vẫn dùng Worker làm proxy khi tự hỏi Zalo.
      final acked = await waitForWrite(store.repo.updateSettings({'zaloWebhookEnabled': false}));
      if (!mounted) return;
      setState(() => _status = 'Đã tắt webhook, app quay lại tự hỏi Zalo (getUpdates).');
      if (!acked) showSnack(context, _savedOffline);
    } catch (e) {
      if (mounted) setState(() => _status = '❌ ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Lắng nghe tin mới trong ~25 giây để tìm chat id của nhóm.
  Future<void> _listen() async {
    final store = TeamScope.of(context);
    final token = store.settings.zaloBotToken;
    if (token.isEmpty) {
      showSnack(context, 'Lưu Bot Token trước');
      return;
    }
    final webhook = store.settings.zaloWebhookMode;
    // Tự hỏi Zalo thì tin lấy về được ghi ngay (nhớ nhóm, áp vote): người thường
    // bị máy chủ từ chối và mất luôn vote trong các tin đó → hỏi mã trước.
    // Chế độ webhook chỉ đợi rồi đọc, không ghi gì nên ai cũng bấm được.
    if (!webhook && (!await requireAdmin(context) || !mounted)) return;
    final run = ++_runs;
    final line = _RunLine(run,
        'Đang lắng nghe 25 giây... Hãy vào nhóm Zalo, gõ @${store.settings.zaloBotName} và gửi.');
    setState(() {
      _listening = true;
      _showLine(line);
    });
    try {
      if (webhook) {
        // Webhook đang bật: tin về qua Firestore, chỉ cần đợi rồi đọc zaloChats.
        await Future.delayed(const Duration(seconds: 25));
        if (!mounted) return;
        final n = TeamScope.of(context).settings.zaloChats.length;
        setState(() => _showResult(line, n == 0
            ? 'Chưa thấy tin nào qua webhook. Kiểm tra Logs trên Vercel và bot đã trong nhóm chưa.'
            : 'Đã có $n chat. Chọn nhóm bên dưới.'));
        return;
      }
      final updates = await _bot(store).getUpdates(timeoutSeconds: 25);
      final received = updates.isEmpty
          ? 'Không nhận được tin nào. Kiểm tra bot đã được mời vào nhóm và thử lại.'
          : 'Nhận được ${updates.length} tin. Chọn nhóm bên dưới.';
      // Tin nào là vote thì áp dụng luôn, không bỏ phí (kể cả khi đã rời màn
      // hình: Zalo đã trao tin thì lần hỏi sau có thể không còn).
      String? failure;
      var finished = false;
      final applied = ZaloVoteSync.apply(store, updates).then<void>((_) {
        finished = true;
        _lateResult(run, null);
      }, onError: (Object e) {
        finished = true;
        failure = friendlyError(e);
        _lateResult(run, failure);
      });
      // Mất mạng thì lệnh ghi chờ mãi, nút cứ quay: quá 8 giây thì thôi đợi và
      // nói rõ là vote còn đang chờ mạng.
      await applied.timeout(const Duration(seconds: 8), onTimeout: () {});
      final error = failure;
      if (!finished) _unsaved.add(run);
      if (!mounted) {
        // Đã rời màn trong lúc chờ: chưa lưu xong thì dặn đừng tắt app ở dải
        // dưới cùng; hỏng thì báo ở màn đang mở, không thì không ai biết.
        _syncNote();
        if (error != null) _tell('Chưa lưu được vote trong các tin nhận từ Zalo: $error');
        return;
      }
      // Danh sách nhóm và dòng trạng thái hiện cùng một lúc: dòng trạng thái
      // nằm trên danh sách, thêm dòng lỗi sau đó là danh sách nhảy đúng lúc
      // người dùng đang chạm chọn nhóm.
      setState(() {
        for (final u in updates) {
          _seen.removeWhere((s) => s.chatId == u.chatId);
          _seen.insert(0, u);
        }
        line.late = !finished;
        // Giữ dòng "Nhận được N tin" để còn chọn nhóm, chỉ nói thêm phần lỗi.
        _showResult(line, [
          received,
          if (error != null) '❌ Chưa áp được vote trong các tin này: $error',
        ].join('\n'));
      });
    } catch (e) {
      if (mounted) setState(() => _showResult(line, '❌ ${friendlyError(e)}'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  /// Hiện dòng [line] của "Tìm nhóm" ở dòng trạng thái (dòng tự dặn đừng tắt
  /// app cho mọi lần chưa lưu xong: dải dưới cùng thôi dặn).
  void _showLine(_RunLine line) {
    _statusText = _lineText(line);
    _line = line;
    _reserve = const [];
    _syncNote();
  }

  /// Lần "Tìm nhóm" của [line] có kết quả: [head] ("Nhận được N tin…", lỗi…).
  void _showResult(_RunLine line, String head) {
    line
      ..head = head
      ..earlierLate = _unsaved.any((r) => r != line.run);
    _showLine(line);
  }

  /// Chữ của dòng [line]: phần đầu, rồi MỘT câu về việc lưu vote (thêm câu là
  /// dòng cao lên, thẻ nhóm bên dưới bị đẩy xuống). Còn lần nào chưa lưu xong
  /// thì dặn đừng tắt app; hết chờ thì báo kết quả, có lần hỏng thì báo hỏng
  /// bằng câu ngắn cố định (lỗi cụ thể đã báo bằng thanh thông báo lúc hỏng).
  String _lineText(_RunLine line) {
    final String? votes;
    if (_unsaved.contains(line.run)) {
      votes = _unsaved.length > 1 ? _bothWaiting : _votesWaiting;
    } else if (_unsaved.isNotEmpty) {
      votes = _earlierWaiting;
    } else if (line.failed) {
      votes = line.earlierFailed ? _bothFailed : _votesFailed;
    } else if (line.earlierFailed) {
      votes = _earlierFailed;
    } else if (line.late) {
      votes = line.earlierLate ? _bothSaved : _votesSaved;
    } else {
      votes = line.earlierLate ? _earlierSaved : null;
    }
    return [line.head, ?votes].join('\n');
  }

  /// Lần "Tìm nhóm" thứ [run] quá 8 giây chưa lưu xong vote, giờ mới lưu xong
  /// ([error] null) hoặc hỏng: sửa dòng của "Tìm nhóm" ngay tại chỗ, giữ chiều
  /// cao cũ. Có kết quả trong 8 giây đầu thì thôi: mốc 8 giây báo luôn.
  ///
  /// Chạy cả khi màn đã đóng (việc lưu vote chạy tiếp): lúc đó chỉ dùng dải
  /// dưới cùng và thanh thông báo đã lấy sẵn, không đụng tới màn đã đóng.
  void _lateResult(int run, String? error) {
    if (!_unsaved.remove(run)) return;
    if (!mounted) {
      // Hết lần chưa lưu thì dải dưới cùng thôi dặn; hỏng thì báo ở màn đang
      // mở (không thì không ai biết vote trong các tin đó chưa được tính).
      _syncNote();
      if (error != null) _tell('Chưa lưu được vote trong các tin nhận từ Zalo: $error');
      return;
    }
    final line = _line;
    if (line == null) {
      // Dòng trạng thái đang báo việc khác: không đè lên; hết lần chưa lưu thì
      // dải dưới cùng thôi dặn; lỗi thì báo riêng.
      _syncNote();
      if (error != null) _tell('Chưa lưu được vote trong các tin nhận trước đó: $error');
      return;
    }
    final own = run == line.run;
    if (error != null) {
      if (own) {
        line.failed = true;
      } else {
        line.earlierFailed = true;
      }
      // Dòng chỉ báo câu ngắn (ngay, hay khi các lần khác hết chờ): lỗi cụ thể
      // báo ngay bằng thanh thông báo.
      _tell('Chưa lưu được vote trong các tin ${own ? 'vừa nhận' : 'nhận trước đó'}: $error');
    }
    final before = _status!;
    if (_lineText(line) == before) return;
    final reserve = [..._reserve, before];
    setState(() {
      _showLine(line);
      _reserve = reserve;
    });
  }

  /// Nhập tay chat_id nhóm. Hỏi mã TRƯỚC khi mở hộp nhập, không để gõ xong
  /// mới bị từ chối và mất chữ đã gõ.
  Future<void> _manualGroupId() async {
    if (!await requireAdmin(context) || !mounted) return;
    final store = TeamScope.of(context);
    final acked = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => OneFieldDialog(
        title: 'Nhập chat_id nhóm',
        initial: store.settings.zaloGroupId,
        field: (ctrl, focus, submit) => TextFormField(
          controller: ctrl,
          focusNode: focus,
          autofocus: true,
          // Mã kỹ thuật: không tự sửa chính tả, không viết hoa, không gợi ý từ.
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: 'chat_id',
            helperText: 'Để trống = nhận vote từ mọi chat',
          ),
          onFieldSubmitted: (_) => submit(),
        ),
        save: (text) {
          final id = text.trim();
          return store.repo.updateSettings({
            'zaloGroupId': id,
            'zaloGroupName': id.isEmpty ? '' : 'Nhóm $id',
          });
        },
      ),
    );
    if (acked == false && mounted) showSnack(context, _savedOffline);
  }

  /// Chọn nhóm nhận vote từ danh sách nhóm phát hiện được.
  Future<void> _pickGroup(ZaloChat c) async {
    final store = TeamScope.of(context);
    // Hỏi mã trước: người thường chạm vào thì dấu tích hiện lên rồi tắt, không hiểu vì sao.
    if (!await requireAdmin(context) || !mounted) return;
    try {
      final acked = await waitForWrite(store.repo.updateSettings({
        'zaloGroupId': c.chatId,
        'zaloGroupName': 'Nhóm Zalo (${c.lastFromName} đã @bot)',
      }));
      if (!acked && mounted) showSnack(context, _savedOffline);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    }
  }

  /// Gỡ liên kết Zalo của một người chơi.
  Future<void> _unlink(Player p) async {
    final store = TeamScope.of(context);
    if (!await requireAdmin(context) || !mounted) return;
    if (!await confirm(context, 'Gỡ liên kết Zalo của ${p.name}?',
            message: 'Gỡ xong có thể gán lại ở tab Vote.', okLabel: 'Gỡ') ||
        !mounted) {
      return;
    }
    try {
      final acked =
          await waitForWrite(store.repo.updatePlayer(p.id, {'zaloId': '', 'zaloName': ''}));
      if (mounted) showSnack(context, acked ? 'Đã gỡ liên kết Zalo của ${p.name}' : _savedOffline);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    }
  }

  Future<void> _sendTest() async {
    final store = TeamScope.of(context);
    final s = store.settings;
    if (s.zaloGroupId.isEmpty) {
      showSnack(context, 'Chưa chọn nhóm');
      return;
    }
    setState(() => _busy = true);
    try {
      await _bot(store).sendMessage(
        s.zaloGroupId,
        '🏓 ${s.name}: bot đã kết nối với app Quỹ Pickleball. '
        'Khi có vote, hãy Reply tin của bot: 1 = đi, 0 = không đi.',
      );
      if (mounted) showSnack(context, 'Đã gửi tin thử vào nhóm');
    } catch (e) {
      if (mounted) showSnack(context, 'Gửi tin thử không được: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TeamScope.of(context);
    final s = store.settings;
    final linked = store.players.where((p) => p.zaloId.isNotEmpty).toList();
    // Gộp chat phát hiện trong phiên này với chat đã lưu trên Firestore.
    final chatMap = <String, ZaloChat>{...s.zaloChats};
    for (final u in _seen) {
      chatMap[u.chatId] = ZaloChat(
        chatId: u.chatId,
        isGroup: u.isGroup,
        lastFromName: u.fromName,
        lastText: u.text,
        lastDate: u.date,
      );
    }
    final chats = chatMap.values.toList()
      ..sort((a, b) => b.lastDate.compareTo(a.lastDate));
    final groups = chats.where((c) => c.isGroup).toList();
    final privates = chats.where((c) => !c.isGroup).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Zalo Bot')),
      body: ListView(
        // Đặt padding riêng là ListView bỏ phần chừa sẵn cho thanh Home: cộng
        // lại, không thì cuối danh sách cuộn hết vẫn nằm dưới thanh Home.
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          const Text(
            '1. Trong Zalo, nhắn cho OA "Zalo Bot Manager" → Tạo bot → nhận Bot Token.\n'
            '2. Dán token vào đây và bấm Kiểm tra & lưu.\n'
            '3. Mở Bot Creator → "Mời Bot vào nhóm" → gửi link vào nhóm, trưởng nhóm bấm link.\n'
            '4. Bấm "Tìm nhóm", rồi vào nhóm gõ @tên bot để app nhận ra nhóm.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _token,
            // Token là chuỗi kỹ thuật: bàn phím chữ không tự sửa, không gợi ý từ.
            // Đặt rõ phím Xong: ô 2 dòng mặc định là phím xuống dòng, chèn
            // dấu xuống dòng vào token và không cất được bàn phím.
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Bot Token',
              helperText: s.zaloBotName.isEmpty ? null : 'Đang dùng: ${s.zaloBotName}',
              suffixIcon: IconButton(
                // Nhãn cho VoiceOver: không có thì chỉ đọc "nút".
                tooltip: 'Xoá token',
                icon: const Icon(Icons.clear),
                onPressed: () => _token.clear(),
              ),
            ),
            maxLines: 2,
            minLines: 1,
          ),
          const SizedBox(height: 8),
          // Wrap: chữ rất lớn thì "Gỡ bot" xuống dòng thay vì tràn ra mép màn hình.
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _saveToken,
                icon: const Icon(Icons.verified),
                label: const Text('Kiểm tra & lưu'),
              ),
              if (s.hasZaloBot)
                TextButton(
                  onPressed: _busy ? null : _removeBot,
                  child: const Text('Gỡ bot'),
                ),
            ],
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _reserve.isNotEmpty
                  ? Stack(
                      children: [
                        // Chỉ chiếm chỗ: không vẽ, không bấm được, VoiceOver không đọc.
                        for (final reserve in _reserve)
                          Visibility(
                            visible: false,
                            maintainSize: true,
                            maintainAnimation: true,
                            maintainState: true,
                            child: Text(reserve),
                          ),
                        Text(_status!),
                      ],
                    )
                  : Text(_status!),
            ),
          const Divider(height: 32),
          Text('Nhóm nhận vote', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: (_listening || !s.hasZaloBot) ? null : _listen,
                icon: _listening ? const ButtonSpinner() : const Icon(Icons.hearing),
                label: Text(_listening ? 'Đang lắng nghe...' : 'Tìm nhóm'),
              ),
              OutlinedButton.icon(
                onPressed: (_busy || s.zaloGroupId.isEmpty) ? null : _sendTest,
                icon: const Icon(Icons.send),
                label: const Text('Gửi tin thử'),
              ),
            ],
          ),
          if (groups.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('Nhóm phát hiện được (bấm để chọn):'),
            for (final c in groups)
              Card(
                margin: const EdgeInsets.symmetric(vertical: 4),
                child: ListTile(
                  leading: Icon(Icons.group,
                      color: c.chatId == s.zaloGroupId ? Theme.of(context).colorScheme.primary : null),
                  title: Text('Nhóm · tin gần nhất từ ${c.lastFromName}'),
                  subtitle: Text('${c.lastText}\nchat_id: ${c.chatId}'),
                  isThreeLine: true,
                  selected: c.chatId == s.zaloGroupId,
                  // Thẻ nào cũng có ô chọn ở cuối: dấu tích chuyển thẻ thì bề
                  // ngang tiêu đề không đổi, thẻ không cao / thấp đi làm các
                  // thẻ bên dưới nhảy.
                  trailing: Icon(c.chatId == s.zaloGroupId
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked),
                  onTap: () => _pickGroup(c),
                ),
              ),
          ],
          if (privates.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
                'Tin nhắn riêng: ${privates.map((c) => '${c.lastFromName}: "${c.lastText}"').join(' · ')}',
                style: Theme.of(context).textTheme.bodySmall),
          ],
          // Nhóm đang chọn nằm SAU danh sách nhóm phát hiện được: chọn nhóm là
          // dòng này đổi chữ, cao / thấp đi; đặt trên danh sách thì cả danh sách
          // nhảy dưới ngón tay ngay lúc chạm.
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.groups),
            title: Text(s.zaloGroupId.isEmpty ? 'Chưa chọn nhóm' : s.zaloGroupName),
            subtitle: Text(s.zaloGroupId.isEmpty
                ? 'Chưa chọn thì app nhận vote từ mọi chat (kể cả nhắn riêng cho bot)'
                : 'chat_id: ${s.zaloGroupId}'),
            trailing: IconButton(
              tooltip: 'Nhập tay chat_id',
              icon: const Icon(Icons.edit),
              onPressed: _manualGroupId,
            ),
          ),
          const Divider(height: 32),
          Text('Webhook (Vercel) – nhận vote mọi lúc, trả lời @bot help',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            s.zaloWebhookMode
                ? '✅ Đang bật. Zalo đẩy tin về webhook → Firestore, app tự xử lý khi mở. '
                    'Chế độ tự hỏi Zalo (getUpdates) bị tắt.'
                : 'Chưa bật. Hiện app chỉ nhận vote khi đang mở tab Vote. '
                    'Xem hướng dẫn deploy trong thư mục webhook/ của dự án.',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _webhookUrl,
            // Bàn phím URL có sẵn ":" "/" "."; không tự sửa chữ trong địa chỉ.
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            // Phím Tiếp: sang ô Secret ngay bên dưới.
            onEditingComplete: _secretFocus.requestFocus,
            decoration: InputDecoration(
              labelText: 'URL webhook (Vercel)',
              hintText: 'https://pickleball-zalo-webhook.vercel.app',
              helperText: 'App tự thêm /${store.repo.teamId} vào cuối',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _webhookSecret,
            focusNode: _secretFocus,
            keyboardType: TextInputType.visiblePassword,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'Secret (ZALO_SECRET trên Vercel)',
              suffixIcon: IconButton(
                tooltip: 'Tạo chuỗi mới',
                icon: const Icon(Icons.casino_outlined),
                onPressed: () => setState(() => _webhookSecret.text = _randomSecret()),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.icon(
                onPressed: (_busy || !s.hasZaloBot) ? null : _enableWebhook,
                icon: const Icon(Icons.cloud_upload_outlined),
                label: Text(s.zaloWebhookMode ? 'Cập nhật webhook' : 'Bật webhook'),
              ),
              if (s.zaloWebhookMode)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _disableWebhook,
                  icon: const Icon(Icons.cloud_off_outlined),
                  label: const Text('Tắt webhook'),
                ),
            ],
          ),
          const Divider(height: 32),
          Text('Người chơi đã liên kết Zalo (${linked.length})',
              style: Theme.of(context).textTheme.titleMedium),
          const Text(
            'Lần đầu bot khớp theo tên hiển thị Zalo, sau đó nhớ Zalo id. '
            'Nếu khớp sai, bấm gỡ liên kết rồi gán lại ở tab Vote.',
            style: TextStyle(fontSize: 12),
          ),
          for (final p in linked)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.link),
              title: Text(p.name),
              subtitle: Text('Zalo: ${p.zaloName.isEmpty ? p.zaloId : p.zaloName}'),
              trailing: IconButton(
                tooltip: 'Gỡ liên kết',
                icon: const Icon(Icons.link_off),
                onPressed: () => _unlink(p),
              ),
            ),
          const SizedBox(height: 16),
          Card(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            margin: EdgeInsets.zero,
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Lưu ý: bot chỉ nhận được tin khi thành viên Reply tin của bot hoặc @mention bot. '
                'App lấy tin bằng cách hỏi Zalo (getUpdates) khi bạn mở tab Vote hoặc bấm Đồng bộ, '
                'nên hãy mở app sau khi mọi người vote. Token được lưu trong dữ liệu nhóm trên Firebase.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
