// Câu báo lỗi hiện cho người dùng: không lộ câu kỹ thuật tiếng Anh.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;
import 'package:pickleball_fund/services/zalo_bot_service.dart';
import 'package:pickleball_fund/widgets/common.dart';

void main() {
  const network = 'Không kết nối được, kiểm tra mạng rồi thử lại';

  test('lỗi mạng tầng thấp (Wi-Fi ở sân bắt đăng nhập, mất kết nối giữa chừng) ra câu tiếng Việt',
      () {
    expect(friendlyError(HandshakeException('CERTIFICATE_VERIFY_FAILED')), network);
    expect(friendlyError(SocketException('Connection reset by peer')), network);
    expect(friendlyError(HttpException('Connection closed before full header was received')),
        network);
    expect(friendlyError(ClientException('Failed host lookup')), network);
  });

  test('lỗi đọc tệp không bị gọi là lỗi mạng', () {
    expect(friendlyError(FileSystemException('Không đọc được ảnh')), isNot(network));
  });

  test('lỗi Zalo Bot: bỏ tiền tố "Zalo Bot:", giữ mã lỗi Zalo trả về', () {
    expect(friendlyError(ZaloBotException('Chưa có Bot Token')), 'Chưa có Bot Token');
    expect(friendlyError(ZaloBotException('Bot token không hợp lệ', 401)),
        'Bot token không hợp lệ (401)');
  });
}
