import 'package:flutter/material.dart';

/// Giao diện chung của app. Test màn hình cũng dựng bằng hàm này để đo đúng
/// như app thật.
ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF00897B));
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
      isDense: true,
      // Dòng gợi ý / báo lỗi dài thì xuống dòng. Mặc định chỉ một dòng, cắt
      // "…" đúng phần chỉ dẫn ("…đợi một lúc rồi thử lại").
      helperMaxLines: 3,
      errorMaxLines: 3,
    ),
    cardTheme: const CardThemeData(margin: EdgeInsets.symmetric(horizontal: 12, vertical: 6)),
  );
  // Chữ ở đầu / cuối mỗi dòng danh sách (thường là số tiền): mặc định của
  // Material 3 chỉ 11pt, nhỏ hơn cả tên người → dùng cỡ chữ thường. Lúc này
  // textTheme mới có màu và phông, chưa có cỡ chữ (Flutter chỉ ghép cỡ chữ khi
  // Theme.of đọc ra), nên ghép sẵn ở đây cho ra đúng chữ thường 14pt.
  final listEnds = base.typography.englishLike.bodyMedium!.merge(base.textTheme.bodyMedium);
  return base.copyWith(
    listTileTheme: ListTileThemeData(leadingAndTrailingTextStyle: listEnds),
  );
}
