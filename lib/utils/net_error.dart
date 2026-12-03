/// Lỗi mạng tầng thấp (dart:io) mà gói http không gói lại thành ClientException,
/// vd. Wi-Fi ở sân bắt đăng nhập trước làm hỏng bước bắt tay TLS. Câu gốc là
/// tiếng Anh kỹ thuật. Bản web không có dart:io nên không có các lỗi này.
library;

export 'net_error_stub.dart' if (dart.library.io) 'net_error_io.dart';
