import 'package:sqflite/sqflite.dart' show DatabaseFactory;

/// Điểm cắm cho vỏ ứng dụng trên nền tảng khác (bản PWA trong thư mục `pwa/`):
/// thay CSDL và cách lưu tệp mà không kéo thư viện web vào bản Android/iOS.
class PlatformHooks {
  PlatformHooks._();

  /// CSDL dùng thay cho plugin sqflite (trên web: SQLite WebAssembly, lưu
  /// trong IndexedDB của trình duyệt).
  static DatabaseFactory? databaseFactory;

  /// Lưu tệp xuất ra (CSV, sao lưu). Trên web: chia sẻ hoặc tải tệp về máy.
  /// Null: ghi tệp tạm rồi mở bảng chia sẻ của hệ điều hành.
  static Future<void> Function(String fileName, List<int> bytes, String mime)?
  saveFile;

  /// Font dự phòng cho ký tự mà font chính không có (bản web nhúng sẵn font,
  /// không tải từ mạng để chạy được khi offline).
  static List<String>? fontFamilyFallback;
}
