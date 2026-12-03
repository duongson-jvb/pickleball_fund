import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:image_picker/image_picker.dart';

/// Lý do không lấy được ảnh, câu [message] đọc được cho người dùng.
class ImagePickFailure implements Exception {
  const ImagePickFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Chọn ảnh từ thư viện / camera, nén nhỏ và trả về chuỗi base64
/// để lưu thẳng vào Firestore (không cần Firebase Storage).
class ImageUtil {
  ImageUtil._();

  static final _picker = ImagePicker();

  /// Firestore giới hạn 1MB / document, giữ ảnh dưới ~700KB.
  static const maxBytes = 700 * 1024;

  /// Trả về null khi người dùng huỷ. Ném [ImagePickFailure] khi chưa được cấp
  /// quyền Camera / Ảnh (trước đây bấm "Chụp" không có phản hồi gì) hoặc ảnh
  /// quá lớn.
  ///
  /// Ảnh vượt [maxBytes] phải chọn / chụp lại với khổ nhỏ hơn: hỏi người dùng
  /// qua [onTooLarge] trước (trả false = thôi), thay vì lẳng lặng mở lại trình
  /// chọn ảnh khiến người dùng không hiểu vì sao.
  static Future<String?> pickAsBase64({
    ImageSource source = ImageSource.gallery,
    double maxWidth = 1000,
    int quality = 60,
    Future<bool> Function()? onTooLarge,
  }) async {
    final file = await _pick(source, maxWidth, quality);
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    if (bytes.lengthInBytes <= maxBytes) return base64Encode(bytes);

    if (onTooLarge == null || !await onTooLarge()) {
      if (onTooLarge == null) throw const ImagePickFailure('Ảnh quá lớn, hãy chọn ảnh khác nhỏ hơn');
      return null;
    }
    final smaller = await _pick(source, 600, 40);
    if (smaller == null) return null;
    final small = await smaller.readAsBytes();
    if (small.lengthInBytes > maxBytes) {
      throw const ImagePickFailure('Ảnh vẫn quá lớn, hãy chọn ảnh khác (vd. ảnh chụp màn hình nhỏ hơn)');
    }
    return base64Encode(small);
  }

  static Future<XFile?> _pick(ImageSource source, double maxWidth, int quality) async {
    try {
      return await _picker.pickImage(
        source: source,
        maxWidth: maxWidth,
        maxHeight: maxWidth,
        imageQuality: quality,
      );
    } on PlatformException catch (e) {
      throw ImagePickFailure(_describe(e));
    }
  }

  static String _describe(PlatformException e) {
    switch (e.code) {
      case 'camera_access_denied':
      case 'camera_access_restricted':
        return 'Chưa cho phép dùng Camera. Vào Cài đặt › Quỹ Pickleball để bật.';
      case 'photo_access_denied':
      case 'photo_access_restricted':
        return 'Chưa cho phép truy cập Ảnh. Vào Cài đặt › Quỹ Pickleball để bật.';
      case 'no_available_camera':
        return 'Máy không có camera dùng được';
    }
    return 'Không mở được ảnh: ${e.message ?? e.code}';
  }

  static Uint8List decode(String b64) => base64Decode(b64);
}
