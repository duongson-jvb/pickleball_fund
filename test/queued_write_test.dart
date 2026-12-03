// Chờ lệnh ghi đi qua hàng đợi lưu: chỉ báo "đã lưu trên máy" khi lệnh đã
// thật sự vào bộ nhớ máy.
import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:pickleball_fund/widgets/common.dart';

void main() {
  test('máy chủ nhận kịp: true, không báo mạng yếu', () async {
    var slow = 0;
    final ok = await waitForQueuedWrite((applied: Future<void>.value(), acked: Future<void>.value()),
        timeout: const Duration(milliseconds: 50), onSlow: () => slow++);
    expect(ok, isTrue);
    expect(slow, 0);
  });

  test('mất mạng, đã vào máy: false ngay khi hết giờ chờ, không báo mạng yếu', () async {
    var slow = 0;
    final ok = await waitForQueuedWrite(
        (applied: Future<void>.value(), acked: Completer<void>().future),
        timeout: const Duration(milliseconds: 50),
        onSlow: () => slow++);
    expect(ok, isFalse);
    expect(slow, 0);
  });

  test('mạng yếu, hết giờ chờ mà chưa vào máy: báo mạng yếu một lần, chờ tới khi vào máy', () async {
    var slow = 0;
    final applied = Completer<void>();
    var done = false;
    final waiting = waitForQueuedWrite((applied: applied.future, acked: Completer<void>().future),
        timeout: const Duration(milliseconds: 50), onSlow: () => slow++)
      ..then((_) => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(slow, 1);
    expect(done, isFalse, reason: 'chưa vào máy thì chưa được báo "đã lưu trên máy"');
    applied.complete();
    expect(await waiting, isFalse);
    expect(slow, 1);
  });

  test('hỏng trước khi gửi (sau giờ chờ): ném lỗi đó, không lỗi nào bị bỏ sót', () async {
    final applied = Completer<void>();
    final acked = Completer<void>();
    final waiting = waitForQueuedWrite((applied: applied.future, acked: acked.future),
        timeout: const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final e = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
    applied.completeError(e);
    acked.completeError(e);
    await expectLater(waiting, throwsA(same(e)));
  });

  test('hỏng ngay (trước giờ chờ): ném lỗi đó', () async {
    final e = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
    final failed = Future<void>.error(e);
    await expectLater(
        waitForQueuedWrite((applied: failed, acked: failed), timeout: const Duration(seconds: 1)),
        throwsA(same(e)));
  });

  test('quá giờ chờ, máy chủ nhận cùng lúc lệnh vào máy (Android): true, không báo "trên máy"', () async {
    final applied = Completer<void>();
    final acked = Completer<void>();
    final waiting = waitForQueuedWrite((applied: applied.future, acked: acked.future),
        timeout: const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    acked.complete();
    applied.complete();
    expect(await waiting, isTrue);
  });
}
