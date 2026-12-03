import 'dart:io' show HttpException, SocketException, TlsException;

/// Mất kết nối, lỗi bắt tay TLS (HandshakeException), kết nối bị cắt giữa chừng.
bool isLowLevelNetworkError(Object e) =>
    e is SocketException || e is TlsException || e is HttpException;
