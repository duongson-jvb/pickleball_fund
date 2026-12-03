import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';
import 'screens/home_screen.dart';
import 'screens/team_gate_screen.dart';
import 'services/auth_service.dart';
import 'services/team_repository.dart';
import 'services/team_store.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/keyboard.dart';
import 'widgets/slow_save_bar.dart';

const _prefTeamId = 'teamId';

final _messengerKey = GlobalKey<ScaffoldMessengerState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  if (kIsWeb) enableWebPersistence(FirebaseFirestore.instance);
  await initializeDateFormatting('vi_VN');
  final auth = AuthService();
  try {
    // Đăng nhập ẩn danh để xem & vote (Firestore rules yêu cầu có auth khi ghi).
    await auth.ensureSignedIn();
  } catch (_) {
    // Không có mạng / chưa bật Auth: vẫn vào app để xem, báo lỗi khi ghi.
  }
  final prefs = await SharedPreferences.getInstance();

  // Lỗi "permission-denied" (chưa mở khoá quản trị) → báo gọn thay vì im lặng.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    _reportIfPermission(details.exception);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _reportIfPermission(error);
    return true;
  };

  runApp(PickleballFundApp(auth: auth, initialTeamId: prefs.getString(_prefTeamId)));
}

/// Bản web mặc định giữ lệnh ghi chờ gửi chỉ trong bộ nhớ trang: đóng / tải
/// lại trang lúc mất mạng là mất, trong khi app báo "đã lưu trên máy". Bật lưu
/// vào máy (IndexedDB), nhiều thẻ cùng mở dùng chung. Phải gọi trước lần dùng
/// Firestore đầu tiên.
@visibleForTesting
void enableWebPersistence(FirebaseFirestore db) {
  try {
    db.settings = const Settings(
      persistenceEnabled: true,
      webPersistentTabManager: WebPersistentMultipleTabManager(),
    );
  } catch (_) {
    // Trình duyệt không cho (vd. chế độ riêng tư): vẫn chạy, chỉ giữ trong trang.
  }
}

void _reportIfPermission(Object error) {
  final s = error.toString();
  if (s.contains('permission-denied') || s.contains('PERMISSION_DENIED')) {
    _messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('Cần mã bảo mật quản trị để sửa. Bấm biểu tượng ổ khoá ở Tổng quan.'),
      ));
  }
}

class PickleballFundApp extends StatefulWidget {
  const PickleballFundApp({
    super.key,
    required this.auth,
    this.initialTeamId,
    this.repositoryFor = _firestoreRepository,
  });
  final AuthService auth;
  final String? initialTeamId;

  /// Mở dữ liệu của một nhóm. Mặc định là Firestore thật; test truyền Firestore
  /// giả để chạy đúng luồng vào nhóm của app.
  final TeamRepository Function(String teamId) repositoryFor;

  static TeamRepository _firestoreRepository(String teamId) => TeamRepository(teamId);

  @override
  State<PickleballFundApp> createState() => _PickleballFundAppState();
}

class _PickleballFundAppState extends State<PickleballFundApp> {
  String? _teamId;
  TeamStore? _store;

  @override
  void initState() {
    super.initState();
    _teamId = widget.initialTeamId;
    if (_teamId != null) {
      _store = TeamStore(widget.repositoryFor(_teamId!), auth: widget.auth);
    }
  }

  @override
  void dispose() {
    _store?.dispose();
    super.dispose();
  }

  Future<void> _joinTeam(String teamId, String teamName) async {
    // Lúc mở app mà mất mạng thì chưa đăng nhập được, tới đây mới đăng nhập:
    // sóng yếu thì báo mạng chậm như bước kiểm tra mã, không quay mãi.
    await widget.auth.ensureSignedIn().timeout(const Duration(seconds: 15));
    final repo = widget.repositoryFor(teamId);
    // Tạo nhóm mới là một lệnh ghi: Firestore ghi vào bộ nhớ máy ngay nhưng chỉ
    // báo xong khi máy chủ nhận, mạng rớt đúng lúc bấm "Tạo nhóm mới" là nút
    // "Vào nhóm" quay mãi. Quá hạn thì vào luôn, Firestore tự gửi lên khi có
    // mạng. Lỗi tới trước lúc đó (vd. mất mạng khi đọc nhóm) vẫn báo như cũ.
    final acked = await waitForWrite(repo.ensureTeam(teamName));
    // Quá hạn mà máy vẫn chưa có nhóm: lệnh còn kẹt ở bước đọc nhóm, chưa ghi
    // được gì. Vào lúc này là vào một nhóm trống chưa chắc được tạo, nên báo
    // mạng chậm để thử lại.
    if (!acked && !await _teamOnDevice(repo)) throw TimeoutException(null);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefTeamId, teamId);
    if (!mounted) return;
    _store?.dispose();
    setState(() {
      _teamId = teamId;
      _store = TeamStore(repo, auth: widget.auth);
    });
    if (!acked) {
      _messengerKey.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Đã lưu trên máy, sẽ gửi lên khi có mạng')));
    }
  }

  /// Nhóm đã nằm trong bộ nhớ máy chưa (kể cả lệnh tạo nhóm đang chờ gửi).
  static Future<bool> _teamOnDevice(TeamRepository repo) async {
    try {
      return (await repo.teamDoc.get(const GetOptions(source: Source.cache))).exists;
    } on FirebaseException {
      return false; // máy chưa từng đọc / ghi nhóm này
    }
  }

  /// Gõ nhầm mã thì màn vào nhóm hỏi lại, thay vì lẳng lặng tạo một nhóm mới
  /// trống. Đọc nhóm không cần đăng nhập (xem firestore.rules).
  Future<bool> _teamExists(String teamId) async =>
      (await widget.repositoryFor(teamId).teamDoc.get()).exists;

  Future<void> _leaveTeam() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefTeamId);
    _store?.dispose();
    setState(() {
      _teamId = null;
      _store = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    // TeamScope phải nằm TRÊN MaterialApp (tức trên Navigator) để mọi màn hình
    // mở bằng Navigator.push cũng đọc được store.
    final app = MaterialApp(
      title: 'Quỹ Pickleball',
      scaffoldMessengerKey: _messengerKey,
      debugShowCheckedModeBanner: false,
      // Chạm ra ngoài ô nhập là cất bàn phím (iPhone mặc định không cất).
      actions: appActions(),
      // Lời dặn "Mạng yếu… Đừng tắt app." nằm ở dải dưới cùng, ngoài mọi màn:
      // không che ô đang gõ, nút hay dòng cuối danh sách (xem [SlowSaveBar]).
      builder: SlowSaveBar.builder,
      locale: const Locale('vi', 'VN'),
      supportedLocales: const [Locale('vi', 'VN'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: buildAppTheme(),
      home: _store == null
          ? TeamGateScreen(onJoin: _joinTeam, teamExists: _teamExists)
          : HomeScreen(teamId: _teamId!, onLeaveTeam: _leaveTeam),
    );
    if (_store == null) return app;
    return TeamScope(store: _store!, child: app);
  }
}
