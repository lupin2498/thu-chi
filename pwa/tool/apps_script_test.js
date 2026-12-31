// Kiểm thử pwa/apps_script/Code.gs với Gmail giả lập: node --test pwa/tool/apps_script_test.js
'use strict';

const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');
const f = require('./fake_apps_script.js');

const KEY = 'ABCD-EFGH-JKLM-NPQR';
const seconds = (iso) => new Date(iso).getTime() / 1000;
const plain = (x) => JSON.parse(JSON.stringify(x));

const transfer = f.email('m1', '2026-12-15T03:20:35Z', f.EBANKING, f.ebankingHtml(f.transferRows({
  time: '15-12-2026 10:20:30', amount: '135,000.00', content: 'AB12345 tra tien com &amp; nuoc' })));
const card = f.email('m2', '2026-12-15T04:12:20Z', `"MB Card" <${f.CARD}>`, f.cardHtml({
  time: '2026-12-15 11:12:13', amount: '-52,000', content: 'Giao dịch chi tiêu tại Grab* A-1' }));

test('email chuyển khoản: đủ các dòng, giải mã nhãn, che số tài khoản', () => {
  const r = f.loadScript([transfer], { key: KEY }).post({ key: KEY, after: seconds('2026-12-15T00:00:00Z') });
  assert.strictEqual(r.ok, true);
  assert.strictEqual(r.more, false);
  assert.deepStrictEqual(r.messages, [{
    id: 'm1',
    time: transfer.date,
    from: f.EBANKING,
    rows: [
      ['Ngày, giờ giao dịch', '15-12-2026 10:20:30'],
      ['Loại giao dịch', 'Chuyển tiền nhanh ngoài MB'],
      ['Số tham chiếu', '…0001'],
      ['Tài khoản trích nợ', 'NGUYEN VAN A - …6789 (VND)'],
      ['Người thụ hưởng', 'TRAN THI B - …4321'],
      ['Số tiền giao dịch', '(VND) 135,000.00'],
      ['Nội dung chuyển tiền', 'AB12345 tra tien com & nuoc'],
      ['Cách thức lệnh', 'Thanh toán ngay'],
      ['Ngày nhập lệnh', '15-12-2026'],
      ['Thời gian', '15-12-2026 10:20:30'],
      ['Tình trạng', 'Giao dịch thành công'],
    ],
  }]);
});

test('email thẻ: bảng lồng nhau, nội dung là mảng byte hay base64url đều đọc được', () => {
  const s = f.loadScript([card], { key: KEY });
  const expected = [
    ['Thông tin thẻ', '123456....7890'],
    ['Hạn mức tín dụng còn lại', '5,000,000 VND'],
    ['Giao dịch gần nhất', '-52,000 VND'],
    ['Ngày, giờ giao dịch', '2026-12-15 11:12:13'],
    ['Nội dung', 'Giao dịch chi tiêu tại Grab* A-1'],
  ];
  for (let i = 0; i < 2; i++) {
    const r = s.post({ key: KEY, after: seconds('2026-12-15T00:00:00Z') });
    assert.strictEqual(r.messages[0].from, f.CARD);
    assert.deepStrictEqual(r.messages[0].rows, expected);
  }
});

test('không lộ email không phải giao dịch hoặc người gửi giả tên', () => {
  const box = [
    f.email('sk', '2026-12-15T10:00:00Z', f.CARD, f.STATEMENT_HTML),
    f.email('gia', '2026-12-15T11:00:00Z', `"${f.CARD}" <ke.gian@example.com>`, card.html),
  ];
  const r = f.loadScript(box, { key: KEY }).post({ key: KEY, after: 1 });
  assert.deepStrictEqual(r.messages.map((m) => [m.id, m.rows]), [['sk', []], ['gia', []]]);
});

test('sai mã, thiếu mã, chưa tạo mã, dữ liệu hỏng: không đọc email nào', () => {
  const s = f.loadScript([transfer], { key: KEY });
  for (const key of ['ABCD-EFGH-JKLM-NPQS', '', undefined, null, {}, ['ABCD']]) {
    assert.deepStrictEqual(s.post({ key, after: 1 }), { ok: false, error: 'bad_key' });
  }
  for (const body of ['{', 'null', '1', '""']) assert.deepStrictEqual(s.post(body), { ok: false, error: 'bad_request' });
  const fresh = f.loadScript([transfer]);
  for (const key of ['', undefined, 'null']) assert.deepStrictEqual(fresh.post({ key }), { ok: false, error: 'no_key' });
  assert.strictEqual(s.calls.get + fresh.calls.get, 0);
  assert.ok(!s.sandbox.doGet().text.includes(KEY));
});

test('gõ mã chữ thường, thiếu gạch nối vẫn nhận', () => {
  assert.strictEqual(f.loadScript([], { key: KEY }).post({ key: ' abcdefgh jklmnpqr ', after: 1 }).ok, true);
});

test('layMaKetNoi tạo mã một lần, doiMaKetNoi đổi mã làm mã cũ hết tác dụng', () => {
  const s = f.loadScript([{ ...transfer, date: Date.now() - 1000 }]);
  s.sandbox.layMaKetNoi();
  s.sandbox.layMaKetNoi();
  const key = s.props.get('KEY');
  assert.match(key, /^([A-HJ-NP-Z2-9]{4}-){3}[A-HJ-NP-Z2-9]{4}$/);
  assert.deepStrictEqual(s.logs, Array(2).fill(['Email giao dịch MB Bank trong 7 ngày qua: 1', `MÃ BÍ MẬT: ${key}`]).flat());
  assert.strictEqual(s.post({ key, after: 1 }).ok, true);
  s.sandbox.doiMaKetNoi();
  assert.strictEqual(s.post({ key, after: 1 }).error, 'bad_key');
  assert.strictEqual(s.post({ key: s.props.get('KEY'), after: 1 }).ok, true);
});

test('nhiều email: từ cũ tới mới, chia lượt, bỏ email đã lấy, lọc theo thời điểm', () => {
  const box = Array.from({ length: 1203 }, (_, i) => ({ ...transfer, id: `e${i}`, date: 1.8e12 + i * 60000 }));
  const s = f.loadScript(box, { key: KEY });
  const got = [];
  let r;
  do {
    r = s.post({ key: KEY, after: 1.8e9 - 1, exclude: got });
    got.push(...r.messages.map((m) => m.id));
  } while (r.more);
  assert.deepStrictEqual(got, box.map((m) => m.id));
  assert.strictEqual(s.calls.get, 1203);
  assert.deepStrictEqual(s.post({ key: KEY, after: 1.8e9 + 1201 * 60, exclude: [] }).messages.map((m) => m.id), ['e1202']);
});

test('Gmail lỗi: báo lại, không ném lỗi ra ngoài', () => {
  const s = f.loadScript([], { key: KEY });
  s.sandbox.Gmail.Users.Messages.list = () => { throw new Error('Quota exceeded'); };
  assert.deepStrictEqual(s.post({ key: KEY, after: 1 }), { ok: false, error: 'gmail', message: 'Quota exceeded' });
});

test('appsscript.json chỉ xin quyền đọc Gmail', () => {
  const m = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'apps_script', 'appsscript.json'), 'utf8'));
  assert.deepStrictEqual(m.oauthScopes, ['https://www.googleapis.com/auth/gmail.readonly']);
  assert.deepStrictEqual(plain(m.webapp), { executeAs: 'USER_DEPLOYING', access: 'ANYONE_ANONYMOUS' });
});
