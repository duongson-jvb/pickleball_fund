// Bộ dựng dùng chung cho test MÀN HÌNH: Firestore giả có sẵn dữ liệu mẫu,
// TeamStore thật, giả lập iPhone SE / iPhone 15, bàn phím và cỡ chữ lớn.
//
// Cách dùng (xem test/ui_harness_test.dart):
//   final team = await FakeTeam.create(t);           // admin mặc định
//   await t.pumpWidget(team.app(const SessionsScreen()));
//   await team.settle(t);
import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pickleball_fund/models/models.dart';
import 'package:pickleball_fund/services/auth_service.dart';
import 'package:pickleball_fund/services/team_repository.dart';
import 'package:pickleball_fund/services/team_store.dart';
import 'package:pickleball_fund/theme.dart';
import 'package:pickleball_fund/widgets/keyboard.dart';
import 'package:pickleball_fund/widgets/slow_save_bar.dart';

/// uid tài khoản quản trị trong dữ liệu mẫu.
const kAdminUid = 'admin-uid';

/// Mã bảo mật đúng của [FakeAuth].
const kAdminPin = '123456';

/// Giả lập iPhone (chạy với `variant: ios` để Flutter coi là iOS).
final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

/// Khổ máy: kích thước theo điểm (pt), vùng tai thỏ / thanh Home, bàn phím chữ.
class Device {
  const Device(this.name, this.size, this.top, this.bottom, this.keyboard);
  final String name;
  final Size size;
  final double top;
  final double bottom;

  /// Chiều cao bàn phím chữ có thanh gợi ý (pt).
  final double keyboard;

  static const se = Device('iPhone SE', Size(375, 667), 20, 0, 260);
  static const iphone15 = Device('iPhone 15', Size(393, 852), 59, 34, 336);
}

/// Đặt khổ màn hình và cỡ chữ (1.0 mặc định; 1.35 ≈ chữ lớn nhất không trợ năng;
/// 2.0 ≈ AX3). Tự trả lại sau test.
void useDevice(WidgetTester t, Device d, {double textScale = 1}) {
  const dpr = 3.0;
  t.view.devicePixelRatio = dpr;
  t.view.physicalSize = d.size * dpr;
  t.view.padding = FakeViewPadding(top: d.top * dpr, bottom: d.bottom * dpr);
  t.view.viewPadding = FakeViewPadding(top: d.top * dpr, bottom: d.bottom * dpr);
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Bàn phím hiện lên cao [height] pt (0 = cất). Như iOS: lúc bàn phím mở thì
/// vùng an toàn dưới đáy bằng 0.
Future<void> setKeyboard(WidgetTester t, double height) async {
  final dpr = t.view.devicePixelRatio;
  t.view.viewInsets = FakeViewPadding(bottom: height * dpr);
  final bottom = t.view.viewPadding.bottom;
  t.view.padding = FakeViewPadding(
      top: t.view.padding.top, bottom: height > 0 ? 0 : bottom);
  await t.pump();
}

/// Nạp font Roboto có sẵn trong Flutter SDK làm font hệ thống của test (iOS
/// lẫn Android), để bề rộng chữ gần với máy thật. Font test mặc định vẽ mỗi
/// chữ là một ô vuông rộng 1em, gấp đôi chữ thật, đo tràn sẽ sai. Không tìm
/// thấy SDK thì bỏ qua (test vẫn chạy với font mặc định).
Future<void> loadAppFonts() async {
  final dir = _materialFontsDir();
  if (dir == null) return;
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File('${dir.path}/$f');
      if (file.existsSync()) {
        loader.addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
      }
    }
    await loader.load();
  }

  const files = ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf'];
  for (final family in ['Roboto', 'CupertinoSystemText', 'CupertinoSystemDisplay']) {
    await load(family, files);
  }
  if (File('${dir.path}/MaterialIcons-Regular.otf').existsSync()) {
    await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
  }
}

Directory? _materialFontsDir() {
  final candidates = <String>[?Platform.environment['FLUTTER_ROOT']];
  // flutter_tester nằm trong <SDK>/bin/cache/artifacts/engine/<nền tảng>/.
  var d = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    candidates.add(d.path);
    d = d.parent;
  }
  for (final c in candidates) {
    for (final sub in ['bin/cache/artifacts/material_fonts', 'artifacts/material_fonts', 'material_fonts']) {
      final dir = Directory('$c/$sub');
      if (dir.existsSync()) return dir;
    }
  }
  return null;
}

/// Đăng nhập giả: bật / tắt quyền quản trị, mã đúng là [kAdminPin].
class FakeAuth extends AuthService {
  FakeAuth({this.admin = true}) : super.none();

  bool admin;
  String pin = kAdminPin;
  int unlockCalls = 0;
  int changePinCalls = 0;

  /// Đặt > 0 để giả lập mạng chậm khi mở khoá / đổi mã.
  Duration delay = Duration.zero;

  final _changes = StreamController<User?>.broadcast();

  @override
  Stream<User?> get changes => _changes.stream;

  @override
  bool isAdminOf(String adminUid) => admin;

  void setAdmin(bool v) {
    admin = v;
    _changes.add(null);
  }

  @override
  Future<String> unlock(String teamId, String pin) async {
    unlockCalls++;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (pin != this.pin) throw FirebaseAuthException(code: 'wrong-password');
    setAdmin(true);
    return kAdminUid;
  }

  @override
  Future<String> createAdmin(String teamId, String pin) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (pin.length < 6) throw FirebaseAuthException(code: 'weak-password');
    this.pin = pin;
    setAdmin(true);
    return kAdminUid;
  }

  @override
  Future<void> changePin(String teamId, String currentPin, String newPin) async {
    changePinCalls++;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (currentPin != pin) throw FirebaseAuthException(code: 'wrong-password');
    if (newPin.length < 6) throw FirebaseAuthException(code: 'weak-password');
    pin = newPin;
  }

  @override
  Future<void> lock() async => setAdmin(false);
}

/// Tên người chơi mẫu: có tên dài, tên bắt đầu bằng Đ / nguyên âm có dấu, tên
/// có emoji (người bot tự thêm từ tên Zalo) để thử xếp vần và tràn chữ.
const kPlayerNames = [
  'An', // p0
  'Bình', // p1
  'Cường', // p2
  'Nguyễn Thị Phương Thảo', // p3 (số dư thấp)
  'Trần Đức Minh Khôi', // p4
  'Đức', // p5
  'Ánh', // p6
  'Lê Văn Tám', // p7
  'Phạm Hoàng Long', // p8
  '🌸 Lan', // p9
];

/// Một nhóm mẫu trong Firestore giả.
///
/// - Người chơi p0..p9 theo [kPlayerNames], mỗi người nộp 500.000đ (p3 chỉ
///   40.000đ), p7 đã ngưng hoạt động. Quỹ chung 300.000đ.
/// - Nước d1 Revive 12.000đ, d2 Nước suối 8.000đ, d3 Bò húc 15.000đ.
/// - Buổi s1 (B1, đang vote, giới hạn 8, tiền sân 450.000đ): p0, p1 (+1 đính
///   kèm), p3, p4 đi; p2 không đi. Buổi s2 (B2, đang vote). Buổi s0 đã chốt và
///   đã trừ tiền (p0..p5, có nước).
class FakeTeam {
  FakeTeam._(this.db, this.repo, this.store, this.auth);

  final FakeFirebaseFirestore db;
  final TeamRepository repo;
  final TeamStore store;
  final FakeAuth auth;

  static const teamId = 'demo';

  DocumentReference<Map<String, dynamic>> get teamDoc => db.collection('teams').doc(teamId);

  /// Tạo nhóm mẫu. [admin]: máy này đang mở khoá quản trị chưa. [hasAdminPin]:
  /// nhóm đã đặt mã bảo mật chưa. [extra] chạy thêm để sửa dữ liệu mẫu trước
  /// khi TeamStore đọc.
  static Future<FakeTeam> create(
    WidgetTester t, {
    bool admin = true,
    bool hasAdminPin = true,
    Map<String, dynamic> settings = const {},
    Future<void> Function(FakeFirebaseFirestore db, DocumentReference<Map<String, dynamic>> team)?
        extra,
  }) async {
    late FakeTeam team;
    await t.runAsync(() async {
      await initializeDateFormatting('vi_VN');
      final db = FakeFirebaseFirestore();
      final teamDoc = db.collection('teams').doc(teamId);
      await _seed(teamDoc, hasAdminPin: hasAdminPin, settings: settings);
      if (extra != null) await extra(db, teamDoc);
      final repo = TeamRepository(teamId, firestore: db)..sendBatch = fakeSend;
      final s0 = Session.fromDoc(await teamDoc.collection('sessions').doc('s0').get());
      await repo.saveAndSettleSession(s0);
      final auth = FakeAuth(admin: admin);
      final store = TeamStore(repo, auth: auth);
      team = FakeTeam._(db, repo, store, auth);
      // Chờ TeamStore đọc xong lần đầu.
      for (var i = 0; i < 50 && (store.players.isEmpty || store.sessions.isEmpty); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    addTearDown(team.store.dispose);
    return team;
  }

  /// Firestore giả ghi từng lệnh của batch qua nhiều nhịp: hàng đợi lưu phải
  /// chờ ghi xong mới chạy việc sau (Firestore thật ghi cả batch một lần ngay
  /// lúc gửi). Máy chủ "xác nhận" ngay khi ghi xong.
  static SentWrite fakeSend(WriteBatch batch) {
    final applied = batch.commit();
    return (applied: applied, acked: applied);
  }

  final _heldAcks = <Completer<void>>[];

  /// Giả mất mạng: lệnh ghi vẫn vào Firestore giả (bộ nhớ máy) nhưng máy chủ
  /// chưa xác nhận, như Firestore thật lúc mất mạng. Chỉ áp cho các lệnh ghi
  /// đi qua hàng đợi lưu (sửa buổi, chi phí, xoá buổi).
  void goOffline() {
    repo.sendBatch = (batch) {
      final applied = batch.commit();
      final ack = Completer<void>();
      _heldAcks.add(ack);
      return (applied: applied, acked: applied.then((_) => ack.future));
    };
  }

  /// Có mạng lại: máy chủ xác nhận các lệnh đang chờ.
  void goOnline() {
    repo.sendBatch = fakeSend;
    for (final ack in _heldAcks) {
      if (!ack.isCompleted) ack.complete();
    }
    _heldAcks.clear();
  }

  /// Ứng dụng giống lib/main.dart (theme, chạm ra ngoài cất bàn phím, tiếng Việt,
  /// dải dặn đừng tắt app dưới cùng) với [home] là màn hình cần thử.
  Widget app(Widget home) => TeamScope(
        store: store,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          actions: appActions(),
          builder: SlowSaveBar.builder,
          theme: buildAppTheme(),
          locale: const Locale('vi', 'VN'),
          supportedLocales: const [Locale('vi', 'VN'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: home,
        ),
      );

  /// Cho Firestore giả và TeamStore chạy xong các lệnh đang chờ (chúng chạy
  /// ngoài đồng hồ giả của test) rồi vẽ lại màn hình.
  Future<void> settle(WidgetTester t, {int rounds = 3}) async {
    for (var i = 0; i < rounds; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
  }

  /// Đọc thẳng một buổi chơi từ Firestore giả.
  Future<Session> session(WidgetTester t, String id) async {
    late Session s;
    await t.runAsync(() async {
      s = Session.fromDoc(await teamDoc.collection('sessions').doc(id).get());
    });
    return s;
  }
}

Future<void> _seed(DocumentReference<Map<String, dynamic>> team,
    {required bool hasAdminPin, required Map<String, dynamic> settings}) async {
  final now = DateTime.now();
  Timestamp ts(DateTime d) => Timestamp.fromDate(d);
  await team.set({
    'name': 'Pickleball JVB (thử)',
    'lowBalanceThreshold': 50000,
    'bankInfo': 'TCB 1903 5555 0000\nNGUYEN VAN A',
    'adminUid': hasAdminPin ? kAdminUid : '',
    'createdAt': ts(now),
    ...settings,
  });
  for (var i = 0; i < kPlayerNames.length; i++) {
    await team.collection('players').doc('p$i').set({
      'name': kPlayerNames[i],
      'active': i != 7,
      'createdAt': ts(now.subtract(Duration(days: 30 - i))),
    });
    await team.collection('ledger').add({
      'playerId': 'p$i',
      'amount': i == 3 ? 40000 : 500000,
      'type': 'deposit',
      'note': 'Nộp quỹ',
      'date': ts(now.subtract(const Duration(days: 20))),
      'createdAt': ts(now),
    });
  }
  await team.collection('ledger').add({
    'playerId': null,
    'amount': 300000,
    'type': 'commonIn',
    'note': 'Quỹ chung',
    'date': ts(now.subtract(const Duration(days: 20))),
    'createdAt': ts(now),
  });
  const drinks = [('d1', 'Revive', 1, 12000), ('d2', 'Nước suối', 2, 8000), ('d3', 'Bò húc', 3, 15000)];
  for (final (id, name, code, price) in drinks) {
    await team.collection('drinkTypes').doc(id).set({
      'name': name,
      'code': code,
      'active': true,
      'prices': [
        {'date': ts(DateTime(2025)), 'price': price},
      ],
    });
  }
  final d1 = DateTime(now.year, now.month, now.day, 18).add(const Duration(days: 2));
  await team.collection('sessions').doc('s1').set({
    'title': 'Tối thứ 5 sân Cầu Giấy',
    'status': 'voting',
    'code': 1,
    'courtFee': 450000,
    'maxPlayers': 8,
    'location': 'Sân Cầu Giấy, số 1 Trần Đăng Ninh',
    'createdByName': 'Bình',
    'createdById': 'p1',
    'votes': {'p0': true, 'p1': true, 'p2': false, 'p3': true, 'p4': true},
    'voteTimes': {for (var i = 0; i < 5; i++) 'p$i': ts(now.subtract(Duration(hours: 10 - i)))},
    'companions': {'p1': 1},
    'date': ts(d1),
    'createdAt': ts(now.subtract(const Duration(days: 1))),
  });
  await team.collection('sessions').doc('s2').set({
    'title': 'Chủ nhật',
    'status': 'voting',
    'code': 2,
    'courtFee': 300000,
    'votes': {'p5': true},
    'voteTimes': {'p5': ts(now)},
    'createdByName': 'An',
    'createdById': 'p0',
    'date': ts(d1.add(const Duration(days: 3))),
    'createdAt': ts(now),
  });
  await team.collection('sessions').doc('s0').set({
    'title': 'Chiều t7 tuần trước',
    'status': 'closed',
    'code': 1,
    'courtFee': 400000,
    'votes': {for (var i = 0; i < 6; i++) 'p$i': true},
    'playerIds': [for (var i = 0; i < 6; i++) 'p$i'],
    'drinks': {
      'p0': {'d1': 2},
      'p4': {'d3': 1},
    },
    'drinkPrices': {'d1': 12000, 'd3': 15000},
    'date': ts(now.subtract(const Duration(days: 5))),
    'createdAt': ts(now.subtract(const Duration(days: 8))),
  });
}

/// Danh sách cuộn dọc đầu tiên trên màn hình (bỏ qua TabBar / TabBarView cuộn
/// ngang), dùng cho `t.scrollUntilVisible`.
Finder verticalList() => find
    .byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down)
    .first;
