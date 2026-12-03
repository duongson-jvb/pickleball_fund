import 'dart:math';

/// Chuỗi ngẫu nhiên chữ + số (dùng làm secret webhook). An toàn trên web.
String randomSecret({int length = 24, String prefix = 'pb-'}) {
  const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  Random rng;
  try {
    rng = Random.secure();
  } catch (_) {
    rng = Random();
  }
  final sb = StringBuffer(prefix);
  for (var i = 0; i < length; i++) {
    sb.write(chars[rng.nextInt(chars.length)]);
  }
  return sb.toString();
}

/// Bỏ dấu tiếng Việt, viết thường, gộp khoảng trắng – dùng để khớp tên.
String normalizeVi(String s) {
  const withDiacritics =
      'àáảãạăằắẳẵặâầấẩẫậèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵđ';
  const without =
      'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
  var out = s.toLowerCase();
  for (var i = 0; i < withDiacritics.length; i++) {
    out = out.replaceAll(withDiacritics[i], without[i]);
  }
  // Chuỗi dạng tổ hợp (NFD, hay gặp trên Mac/iPhone): "ư" = u + U+031B,
  // dấu thanh là ký tự rời U+0300–U+036F → bỏ hết các dấu kết hợp.
  out = out.replaceAll(RegExp(r'[\u0300-\u036f]'), '');
  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// [s] có dấu tiếng Việt không ("Cương", "Đức" có; "cuong", "duc" không).
/// Gõ đủ dấu là đã chọn đúng chữ: "Cương" là tên khác "Cường", chỉ chữ chưa
/// có dấu (gõ Telex chưa kịp bỏ dấu) mới được khớp không dấu.
bool hasViMarks(String s) =>
    normalizeVi(s) != s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

/// [haystack] có chứa [needle] như một cụm từ TRỌN VẸN không (cả hai đã
/// chuẩn hoá bằng [normalizeVi]). Dùng để khớp tên người chơi: "An" không
/// được khớp vào "Hoàng", "Lan" hay "bạn".
bool containsWholeWord(String haystack, String needle) {
  if (needle.isEmpty || haystack.isEmpty) return false;
  return RegExp('(^|[^a-z0-9])${RegExp.escape(needle)}([^a-z0-9]|\$)')
      .hasMatch(haystack);
}

/// So sánh hai tên theo vần chữ cái cho danh sách hiển thị: bỏ dấu trước khi
/// so để "Đức" đứng cạnh "Dũng", "Ánh" cạnh "An" (so chuỗi thường thì Đ, Á…
/// bị đẩy xuống sau Z). Trùng nhau khi bỏ dấu thì so bản có dấu cho ổn định.
int compareVi(String a, String b) {
  final c = normalizeVi(a).compareTo(normalizeVi(b));
  return c != 0 ? c : a.toLowerCase().compareTo(b.toLowerCase());
}

/// Bản sao của [items] xếp theo [compareVi] trên [key] (mỗi mục chỉ bỏ dấu
/// một lần, dùng được ngay trong build với danh sách vài chục người).
List<T> sortedVi<T>(Iterable<T> items, String Function(T item) key) {
  final keyed = [
    for (final it in items) (it, normalizeVi(key(it)), key(it).toLowerCase()),
  ]..sort((a, b) {
      final c = a.$2.compareTo(b.$2);
      return c != 0 ? c : a.$3.compareTo(b.$3);
    });
  return [for (final k in keyed) k.$1];
}
