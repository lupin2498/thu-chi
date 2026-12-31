import '../data/models.dart';
import 'bank_parser.dart';
import 'capture_channel.dart';

/// Một email ngân hàng do Apps Script trả về: các dòng "nhãn | giá trị" của
/// bảng thông tin giao dịch (rỗng nếu email không phải giao dịch).
class BankEmail {
  const BankEmail({
    required this.id,
    required this.from,
    required this.time,
    required this.rows,
  });

  final String id;
  final String from;

  /// Lúc Gmail nhận được email.
  final DateTime time;
  final List<(String, String)> rows;

  factory BankEmail.fromJson(Map<String, Object?> m) => BankEmail(
    id: m['id'] as String,
    from: (m['from'] as String?) ?? '',
    time: DateTime.fromMillisecondsSinceEpoch((m['time'] as num).toInt()),
    rows: [
      for (final r in (m['rows'] as List?) ?? const [])
        if (r is List && r.length == 2) (r[0].toString(), r[1].toString()),
    ],
  );
}

/// Đầu văn bản gốc của giao dịch lấy từ email (để nhận ra khi so trùng).
const String kEmailRawPrefix = 'Email ';

final RegExp _money = RegExp(
  r'^\s*([+\-−])?\s*(?:\(?([A-Z]{3})\)?)?\s*([+\-−])?\s*(\d[\d,]*(?:\.\d+)?)\s*([A-Z]{3})?\s*$',
);

/// Chuyển email giao dịch MB Bank thành giao dịch chờ ghi.
///
/// Trả null nếu không phải giao dịch thu/chi: email sao kê, giao dịch không
/// thành công, hoàn hạn mức do trả nợ thẻ (chỉ là chuyển tiền giữa hai tài
/// khoản của mình). Giao dịch ngoại tệ có [CaptureData.amount] = 0 và số tiền
/// gốc nằm trong nội dung, người dùng tự nhập số tiền đồng.
CaptureData? captureFromBankEmail(BankEmail mail) {
  final values = {for (final (k, v) in mail.rows) foldVietnamese(k): v};
  final amountText =
      values['so tien giao dich'] ?? values['giao dich gan nhat'];
  final money = amountText == null ? null : _money.firstMatch(amountText);
  if (money == null) return null;

  final status = foldVietnamese(values['tinh trang'] ?? '');
  if (RegExp('khong thanh cong|that bai|tu choi|da huy').hasMatch(status)) {
    return null;
  }

  final isCard =
      values.containsKey('thong tin the') ||
      values.containsKey('thong tin tk the');
  final rawContent = values['noi dung chuyen tien'] ?? values['noi dung'] ?? '';
  if (isCard && foldVietnamese(rawContent).contains('hoan han muc')) {
    return null;
  }

  final currency = money.group(2) ?? money.group(5) ?? 'VND';
  final number = money.group(4)!;
  final value = double.parse(number.replaceAll(',', ''));
  if (value <= 0) return null;
  final foreign = currency != 'VND';
  final income = (money.group(1) ?? money.group(3)) == '+';

  var content = isCard
      ? rawContent.replaceFirst(
          RegExp(r'^Giao dịch chi tiêu tại\s+', caseSensitive: false),
          '',
        )
      : _transferContent(rawContent, values);
  if (foreign) content = '$number $currency – $content';

  return CaptureData(
    id: '$kGmailIdPrefix${mail.id}',
    amount: foreign ? 0 : value.floor(),
    type: income ? TxnType.income : TxnType.expense,
    bankKey: 'mbbank',
    content: content.isEmpty ? null : content,
    rawText: [
      '$kEmailRawPrefix${mail.from}',
      for (final (k, v) in mail.rows) '$k: $v',
    ].join('\n'),
    time: _vietnamTime(values['ngay, gio giao dich']) ?? mail.time,
    card: isCard,
  );
}

/// Ghép tên người nhận; bỏ nội dung mặc định "NGUYEN VAN A chuyen tien" (tên
/// của chính người chuyển).
String _transferContent(String content, Map<String, String> values) {
  String nameOf(String? v) => (v ?? '').split(' - ').first.trim();
  final receiver = nameOf(values['nguoi thu huong']);
  if (receiver.isEmpty) return content;
  final sender = foldVietnamese(nameOf(values['tai khoan trich no']));
  final folded = foldVietnamese(content).trim();
  if (folded.isEmpty || folded == '$sender chuyen tien') {
    return 'Chuyển tiền cho $receiver';
  }
  return '$receiver: $content';
}

/// "15-12-2026 10:20:30" hoặc "2026-12-15 08:09:10", giờ Việt Nam (UTC+7).
DateTime? _vietnamTime(String? text) {
  final m = RegExp(
    r'(\d{1,4})[-/](\d{1,2})[-/](\d{1,4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?',
  ).firstMatch(text ?? '');
  if (m == null) return null;
  int at(int i) => int.parse(m.group(i) ?? '0');
  final yearFirst = m.group(1)!.length == 4;
  final year = yearFirst ? at(1) : at(3);
  final day = yearFirst ? at(3) : at(1);
  if (year < 2000 || at(2) < 1 || at(2) > 12 || day < 1 || day > 31) {
    return null;
  }
  return DateTime.utc(
    year,
    at(2),
    day,
    at(4),
    at(5),
    at(6),
  ).subtract(const Duration(hours: 7)).toLocal();
}
