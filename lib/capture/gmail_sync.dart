import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'bank_email.dart';
import 'capture_channel.dart';

/// Gửi [body] tới Apps Script và trả về nội dung phản hồi (bản PWA: `fetch`).
typedef PostText = Future<String> Function(Uri url, String body);

/// Lỗi khi lấy giao dịch từ Gmail, kèm cách xử lý cho người dùng.
class GmailSyncException implements Exception {
  const GmailSyncException(this.message, {this.temporary = false});

  final String message;

  /// Lỗi tự hết (mất mạng...): không cần nhắc ở màn Tổng quan.
  final bool temporary;

  @override
  String toString() => message;
}

/// Lấy giao dịch từ email ngân hàng qua Apps Script chạy trong tài khoản Google
/// của người dùng (mã nguồn: `pwa/apps_script/`).
///
/// Mỗi email chỉ được đưa vào danh sách chờ một lần: mã các email đã lấy được
/// nhớ lại, kể cả sau khi người dùng đã ghi hoặc bỏ qua.
class GmailSync {
  GmailSync(this._prefs, this._post, {DateTime Function()? now})
    : _now = now ?? DateTime.now {
    _read();
  }

  final SharedPreferences _prefs;
  final PostText _post;
  final DateTime Function() _now;

  static const _kUrl = 'gmail_url';
  static const _kKey = 'gmail_key';
  static const _kStart = 'gmail_start';
  static const _kSeen = 'gmail_seen';
  static const _kPending = 'gmail_pending';
  static const _kLastSync = 'gmail_last_sync';
  static const _kLastError = 'gmail_last_error';

  /// Đọc lùi một ngày so với email mới nhất, phòng email tới muộn.
  static const _overlap = Duration(days: 1);

  /// Tự kiểm tra (mở app, quay lại app) thưa nhất mỗi phút một lần.
  static const _autoInterval = Duration(minutes: 1);
  static const _timeout = Duration(seconds: 60);

  String? _url;
  String? _key;
  int _start = 0;

  /// Mã email đã lấy -> lúc Gmail nhận (mili giây).
  Map<String, int> _seen = {};
  List<CaptureData> _pending = [];
  DateTime? _lastAttempt;
  Future<int>? _running;

  bool get connected => _url != null && _key != null;
  bool get syncing => _running != null;
  List<CaptureData> get pending => List.unmodifiable(_pending);

  DateTime? get lastSync {
    final ms = _prefs.getInt(_kLastSync);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Lỗi của lần lấy gần nhất cần người dùng xử lý (null = bình thường).
  String? get lastError => _prefs.getString(_kLastError);

  void _read() {
    _url = _prefs.getString(_kUrl);
    _key = _prefs.getString(_kKey);
    _start = _prefs.getInt(_kStart) ?? 0;
    _seen = {
      for (final e in _decode(_kSeen, const <String, Object?>{}).entries)
        e.key: (e.value! as num).toInt(),
    };
    _pending = [
      for (final m in _decode(_kPending, const <Object?>[]))
        CaptureData.fromMap(m! as Map),
    ];
  }

  T _decode<T>(String key, T fallback) {
    final text = _prefs.getString(key);
    if (text == null) return fallback;
    try {
      final v = jsonDecode(text);
      return v is T ? v : fallback;
    } on FormatException {
      return fallback;
    }
  }

  Future<void> _write() async {
    await _prefs.setString(_kSeen, jsonEncode(_seen));
    await _prefs.setString(
      _kPending,
      jsonEncode([for (final c in _pending) c.toMap()]),
    );
  }

  /// Kiểm tra đường link triển khai; chỉ nhận link của Apps Script để không
  /// gửi nhầm mã bí mật tới nơi khác.
  static Uri parseUrl(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'script.google.com' ||
        uri.hasPort ||
        !uri.path.contains('/macros/')) {
      throw const GmailSyncException(
        'Link phải có dạng https://script.google.com/macros/s/…/exec',
      );
    }
    if (!uri.path.endsWith('/exec')) {
      throw const GmailSyncException(
        'Hãy sao chép link "Web app" ở bước Deploy (kết thúc bằng /exec)',
      );
    }
    return Uri(scheme: 'https', host: uri.host, path: uri.path);
  }

  /// Kết nối và lấy ngay các email nhận từ [since]. Trả về số giao dịch mới.
  Future<int> connect({
    required String url,
    required String key,
    required DateTime since,
  }) async {
    final uri = parseUrl(url);
    if (key.replaceAll(RegExp('[^A-Za-z0-9]'), '').length != 16) {
      throw const GmailSyncException(
        'Mã bí mật gồm 16 chữ và số, dạng ABCD-EFGH-JKLM-NPQR',
      );
    }
    // Thử trước khi lưu: sai link hoặc mã thì không giữ lại. Hỏi từ thời điểm
    // hiện tại nên script không phải đọc email nào.
    await _call(uri, key.trim(), _now().millisecondsSinceEpoch, const []);
    await disconnect();
    _url = uri.toString();
    _key = key.trim();
    _start = since.millisecondsSinceEpoch;
    await _prefs.setString(_kUrl, _url!);
    await _prefs.setString(_kKey, _key!);
    await _prefs.setInt(_kStart, _start);
    return sync();
  }

  /// Quên link, mã và danh sách chờ. Giao dịch đã ghi không bị ảnh hưởng.
  Future<void> disconnect() async {
    _url = _key = null;
    _start = 0;
    _seen = {};
    _pending = [];
    _lastAttempt = null;
    for (final k in [
      _kUrl,
      _kKey,
      _kStart,
      _kSeen,
      _kPending,
      _kLastSync,
      _kLastError,
    ]) {
      await _prefs.remove(k);
    }
  }

  /// Tự kiểm tra khi mở app / quay lại app; không báo lỗi ra ngoài.
  Future<int> autoSync() async {
    final last = _lastAttempt;
    if (!connected ||
        (last != null && _now().difference(last) < _autoInterval)) {
      return 0;
    }
    try {
      return await sync();
    } on GmailSyncException {
      return 0; // Đã lưu ở [lastError] nếu cần người dùng xử lý.
    }
  }

  /// Lấy email mới. Trả về số giao dịch vừa thêm vào danh sách chờ.
  Future<int> sync() =>
      _running ??= _sync().whenComplete(() => _running = null);

  Future<int> _sync() async {
    if (!connected) return 0;
    _lastAttempt = _now();
    // Cửa sổ khác của app có thể vừa lấy email hoặc vừa ghi giao dịch.
    await _prefs.reload();
    _read();
    final url = _url;
    if (url == null) return 0;
    var added = 0;
    try {
      var more = true;
      while (more) {
        final after = _after();
        final result = await _call(Uri.parse(url), _key!, after, [
          for (final e in _seen.entries)
            if (e.value >= after) e.key,
        ]);
        if (_url != url) return added; // Đã ngắt kết nối trong lúc chờ.
        var fresh = 0;
        for (final mail in result.messages) {
          final time = mail.time.millisecondsSinceEpoch;
          // Trước mốc: đã lấy từ lâu, mã email không còn được nhớ.
          if (time < after || _seen.containsKey(mail.id)) continue;
          fresh++;
          _seen[mail.id] = time;
          final c = captureFromBankEmail(mail);
          if (c == null) continue;
          _pending.add(c);
          added++;
        }
        final keepFrom = _after();
        _seen.removeWhere((_, time) => time < keepFrom);
        await _write();
        more = result.more && fresh > 0;
      }
      await _prefs.setInt(_kLastSync, _now().millisecondsSinceEpoch);
      await _prefs.remove(_kLastError);
      return added;
    } on GmailSyncException catch (e) {
      if (!e.temporary && _url == url) {
        await _prefs.setString(_kLastError, e.message);
      }
      rethrow;
    }
  }

  /// Mốc đọc email (mili giây): lùi một ngày so với email mới nhất đã lấy,
  /// nhưng không trước ngày người dùng chọn khi kết nối.
  int _after() {
    var newest = _start;
    for (final t in _seen.values) {
      if (t > newest) newest = t;
    }
    final from = newest - _overlap.inMilliseconds;
    return from > _start ? from : _start;
  }

  Future<({List<BankEmail> messages, bool more})> _call(
    Uri url,
    String key,
    int afterMs,
    List<String> exclude,
  ) async {
    final String text;
    try {
      text = await _post(
        url,
        jsonEncode({
          'key': key,
          // Gmail lọc "sau giây này": lùi 1 giây để không sót email đúng mốc.
          'after': afterMs ~/ 1000 - 1,
          'exclude': exclude,
        }),
      ).timeout(_timeout);
    } catch (_) {
      throw const GmailSyncException(
        'Không gọi được script. Kiểm tra mạng; nếu mạng bình thường, mở lại '
        'bước Deploy và chọn "Who has access" là "Anyone"',
        temporary: true,
      );
    }
    Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      data = null;
    }
    if (data is! Map<String, Object?>) {
      throw const GmailSyncException(
        'Link không trả về dữ liệu của script. Kiểm tra lại link "Web app" và '
        'chọn "Who has access" là "Anyone"',
      );
    }
    if (data['ok'] != true) {
      throw switch (data['error']) {
        'bad_key' => const GmailSyncException(
          'Mã bí mật không đúng hoặc đã đổi. Chạy hàm layMaKetNoi trong script '
          'để xem mã hiện tại',
        ),
        'no_key' => const GmailSyncException(
          'Script chưa có mã bí mật. Mở script, chạy hàm layMaKetNoi một lần',
        ),
        _ => GmailSyncException(
          'Script báo lỗi: ${data['message'] ?? data['error']}',
        ),
      };
    }
    try {
      return (
        messages: [
          for (final m in data['messages']! as List)
            BankEmail.fromJson(m as Map<String, Object?>),
        ],
        more: data['more'] == true,
      );
    } on Object {
      throw const GmailSyncException(
        'Script trả về dữ liệu lạ. Hãy dán lại mã script mới nhất',
      );
    }
  }

  Future<void> remove(String id) async {
    _pending.removeWhere((c) => c.id == id);
    await _write();
  }

  Future<void> clearPending() async {
    _pending.clear();
    await _write();
  }
}
