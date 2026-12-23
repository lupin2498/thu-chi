import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:so_thu_chi/core/platform_hooks.dart';
import 'package:so_thu_chi/main.dart' as app;
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'package:web/web.dart' as web;

/// Bản cài trên trình duyệt (PWA) của Sổ Thu Chi: dùng lại toàn bộ ứng dụng,
/// chỉ thay CSDL (SQLite WebAssembly lưu trong IndexedDB) và cách lưu tệp.
Future<void> main() async {
  PlatformHooks.databaseFactory = databaseFactoryFfiWeb;
  PlatformHooks.saveFile = saveFileOnWeb;
  // Roboto (font chính, khai báo trong pubspec) không có "→", "⋮"...
  PlatformHooks.fontFamilyFallback = const ['SoThuChiSymbols'];
  unawaited(_requestPersistentStorage());
  await app.main();
}

/// Xin trình duyệt giữ dữ liệu lâu dài (không tự xoá khi máy thiếu dung lượng).
Future<void> _requestPersistentStorage() async {
  try {
    final storage = web.window.navigator.storage;
    if (!(await storage.persisted().toDart).toDart) {
      await storage.persist().toDart;
    }
  } catch (_) {
    // Trình duyệt không hỗ trợ: dữ liệu vẫn lưu, chỉ không được bảo đảm.
  }
}

/// Điện thoại: mở bảng chia sẻ (Zalo, Drive...) nếu trình duyệt cho chia sẻ tệp;
/// còn lại: tải tệp về máy.
Future<void> saveFileOnWeb(String name, List<int> bytes, String mime) async {
  final data = Uint8List.fromList(bytes);
  final file = web.File(
    [data.toJS].toJS,
    name,
    web.FilePropertyBag(type: mime),
  );
  final shareData = web.ShareData(files: [file].toJS, title: name);
  final navigator = web.window.navigator;
  var canShare = false;
  try {
    canShare = navigator.canShare(shareData);
  } catch (_) {
    canShare = false;
  }
  if (canShare) {
    try {
      await navigator.share(shareData).toDart;
      return;
    } catch (e) {
      // Người dùng đóng bảng chia sẻ (AbortError): không làm gì thêm.
      if (e.toString().contains('AbortError')) return;
      // Không chia sẻ được (vd quá thời gian sau thao tác chạm): tải về.
    }
  }
  final blob = web.Blob([data.toJS].toJS, web.BlobPropertyBag(type: mime));
  final url = web.URL.createObjectURL(blob);
  final link = web.HTMLAnchorElement()
    ..href = url
    ..download = name
    ..style.display = 'none';
  web.document.body?.append(link);
  link.click();
  link.remove();
  Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
}
