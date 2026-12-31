/**
 * Sổ Thu Chi – lấy giao dịch từ email ngân hàng trong Gmail của bạn.
 *
 * Script chạy trong tài khoản Google của bạn, chỉ có quyền ĐỌC Gmail. Ứng dụng gọi script bằng
 * đường link triển khai kèm mã bí mật; script chỉ trả về bảng thông tin giao dịch trong email của
 * các địa chỉ ở SENDERS (số tài khoản, số tham chiếu bị che, chỉ còn 4 số cuối).
 *
 * Dùng lần đầu: chọn hàm layMaKetNoi rồi bấm Run (Chạy) để cấp quyền và xem mã bí mật.
 */

// Địa chỉ gửi email giao dịch của MB Bank: chuyển khoản / hoá đơn, và chi tiêu thẻ.
var SENDERS = ['mbebanking@mbbank.com.vn', 'mbcard@mbbank.com.vn'];

// Số email đọc trong một lần gọi (ứng dụng tự gọi tiếp nếu còn).
var MAX_MESSAGES = 25;

/** Chạy một lần trong trình soạn thảo: cấp quyền đọc Gmail và hiện mã bí mật. */
function layMaKetNoi() {
  var count = listIds_(Math.floor(Date.now() / 1000) - 7 * 86400).length;
  var props = PropertiesService.getScriptProperties();
  var key = props.getProperty('KEY');
  if (!key) {
    key = newKey_();
    props.setProperty('KEY', key);
  }
  console.log('Email giao dịch MB Bank trong 7 ngày qua: ' + count);
  console.log('MÃ BÍ MẬT: ' + key);
}

/** Lộ mã hoặc mất máy: chạy hàm này để đổi mã, mã cũ hết tác dụng ngay. */
function doiMaKetNoi() {
  var key = newKey_();
  PropertiesService.getScriptProperties().setProperty('KEY', key);
  console.log('MÃ BÍ MẬT MỚI: ' + key);
}

/** Mở link bằng trình duyệt: chỉ báo script đang chạy, không có dữ liệu. */
function doGet() {
  return ContentService.createTextOutput(
    'Script Sổ Thu Chi đang chạy. Sao chép đường link này và dán vào ứng dụng cùng mã bí mật.');
}

/** Ứng dụng gọi: {key, after: giây, exclude: [id đã lấy]} -> {ok, messages, more}. */
function doPost(e) {
  var request;
  try {
    request = JSON.parse(e.postData.contents);
  } catch (err) {
    return json_({ ok: false, error: 'bad_request' });
  }
  if (!request || typeof request !== 'object') return json_({ ok: false, error: 'bad_request' });
  var key = PropertiesService.getScriptProperties().getProperty('KEY');
  if (!key) return json_({ ok: false, error: 'no_key' });
  if (plainKey_(request.key) !== plainKey_(key)) return json_({ ok: false, error: 'bad_key' });
  try {
    return json_(readMessages_(request));
  } catch (err) {
    return json_({ ok: false, error: 'gmail', message: String((err && err.message) || err) });
  }
}

function readMessages_(request) {
  var after = Math.floor(Number(request.after));
  if (!(after > 0)) after = Math.floor(Date.now() / 1000) - 86400;
  var exclude = {};
  (Array.isArray(request.exclude) ? request.exclude : []).forEach(function (id) { exclude[id] = true; });
  // Gmail trả mới nhất trước; đọc từ cũ tới mới để ứng dụng dừng giữa chừng vẫn không sót.
  var ids = listIds_(after).reverse().filter(function (id) { return !exclude[id]; });
  return {
    ok: true,
    messages: ids.slice(0, MAX_MESSAGES).map(readMessage_),
    more: ids.length > MAX_MESSAGES
  };
}

function listIds_(after) {
  var query = '{' + SENDERS.map(function (s) { return 'from:' + s; }).join(' ') + '} after:' + after;
  var ids = [];
  var pageToken;
  do {
    var options = { q: query, maxResults: 500 };
    if (pageToken) options.pageToken = pageToken;
    var page = Gmail.Users.Messages.list('me', options);
    (page.messages || []).forEach(function (m) { ids.push(m.id); });
    pageToken = page.nextPageToken;
  } while (pageToken && ids.length < 2000);
  return ids;
}

/** Email không phải giao dịch (sao kê, thông báo dư nợ...) trả về rows rỗng. */
function readMessage_(id) {
  var message = Gmail.Users.Messages.get('me', id, { format: 'full' });
  var from = address_(header_(message.payload, 'From'));
  var rows = SENDERS.indexOf(from) >= 0 ? tableRows_(htmlOf_(message.payload)) : [];
  var isTransaction = rows.some(function (r) {
    return /^(Số tiền giao dịch|Giao dịch gần nhất)$/i.test(r[0]);
  });
  return {
    id: id,
    time: Number(message.internalDate),
    from: from,
    rows: isTransaction ? rows.map(maskRow_) : []
  };
}

function header_(part, name) {
  var found = ((part && part.headers) || []).filter(function (h) {
    return h.name.toLowerCase() === name.toLowerCase();
  })[0];
  return found ? found.value : '';
}

function address_(from) {
  var m = /<([^<>]+)>\s*$/.exec(from);
  return (m ? m[1] : from).trim().toLowerCase();
}

/** Nội dung HTML của email (tìm trong cả các phần lồng nhau). */
function htmlOf_(part) {
  if (!part) return '';
  if (/^text\/html/i.test(part.mimeType || '') && part.body && part.body.data) {
    // Tuỳ môi trường, dịch vụ Gmail trả nội dung dạng mảng byte hoặc chuỗi base64url.
    var data = part.body.data;
    var bytes = typeof data === 'string' ? Utilities.base64DecodeWebSafe(data) : data;
    return Utilities.newBlob(bytes).getDataAsString('UTF-8');
  }
  var parts = part.parts || [];
  for (var i = 0; i < parts.length; i++) {
    var html = htmlOf_(parts[i]);
    if (html) return html;
  }
  return '';
}

/** Các dòng "nhãn | giá trị" (đúng 2 ô) của bảng trong cùng. */
function tableRows_(html) {
  var rows = [];
  var tr = /<tr\b[^>]*>((?:(?!<tr\b)[\s\S])*?)<\/tr>/gi;
  var row;
  while ((row = tr.exec(html))) {
    var cells = [];
    var td = /<td\b[^>]*>([\s\S]*?)<\/td>/gi;
    var cell;
    while ((cell = td.exec(row[1]))) cells.push(textOf_(cell[1]));
    if (cells.length === 2 && cells[0] && cells[1]) rows.push(cells);
  }
  return rows;
}

function textOf_(html) {
  return html
    .replace(/<[^>]*>/g, ' ')
    .replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, entity_)
    .replace(/\s+/g, ' ')
    .trim()
    .normalize('NFC');
}

function entity_(whole, code) {
  if (/^#x/i.test(code)) return String.fromCodePoint(parseInt(code.slice(2), 16));
  if (code.charAt(0) === '#') return String.fromCodePoint(Number(code.slice(1)));
  var named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', ndash: '–', mdash: '—' }[code];
  if (named) return named;
  var accent = /^([a-z])(grave|acute|circ|tilde)$/i.exec(code);
  if (!accent) return whole;
  return accent[1] + { grave: '\u0300', acute: '\u0301', circ: '\u0302', tilde: '\u0303' }[accent[2]];
}

/** Che số tài khoản, số tham chiếu, mã khách hàng; giữ nguyên số tiền và nội dung. */
function maskRow_(row) {
  if (/^(Số tiền|Giao dịch gần nhất|Nội dung)/i.test(row[0])) return row;
  return [row[0], row[1].replace(/\d{5,}(?=\d{4})/g, '…')];
}

/** 16 ký tự từ 32 chữ/số không dễ nhầm (80 bit ngẫu nhiên), dạng ABCD-EFGH-JKLM-NPQR. */
function newKey_() {
  var alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  var bytes = Utilities.computeDigest(
    Utilities.DigestAlgorithm.SHA_256, Utilities.getUuid() + Utilities.getUuid());
  return bytes.slice(0, 16)
    .map(function (b) { return alphabet.charAt(b & 31); })
    .join('')
    .replace(/(.{4})(?=.)/g, '$1-');
}

function plainKey_(key) {
  return String(key || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
}

function json_(data) {
  return ContentService.createTextOutput(JSON.stringify(data)).setMimeType(ContentService.MimeType.JSON);
}
