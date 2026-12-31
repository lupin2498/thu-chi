// Chạy pwa/apps_script/Code.gs trên máy với Gmail giả lập, để kiểm thử script và bản PWA.
// Mẫu email giữ đúng cấu trúc HTML của MB Bank; tên, số tài khoản, số tiền đều là bịa.
'use strict';

const { execFileSync } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const https = require('https');
const path = require('path');
const vm = require('vm');

const SOURCE = path.join(__dirname, '..', 'apps_script', 'Code.gs');
const EBANKING = 'mbebanking@mbbank.com.vn';
const CARD = 'mbcard@mbbank.com.vn';

const entities = (s) => s.replace(/[^\x00-\x7f]/g, (c) => `&#${c.codePointAt(0)};`);

/** Email "Thong bao giao dich thanh cong": nhãn viết bằng mã &#...;, giá trị là chữ UTF-8. */
function ebankingHtml(rows) {
  const tr = rows.map(([label, value], i) => ` <tr style='mso-yfti-irow:${i}'>\r
  <td width="37%" style='width:37.64%;padding:.75pt .75pt .75pt .75pt'>\r
  <p class=MsoNormal><strong><span style='mso-fareast-font-family:"Times New Roman"'>${entities(label).replace(' ', '\r\n  ')}</span></strong><span style='mso-fareast-font-family:"Times New Roman"'><o:p></o:p></span></p>\r
  </td>\r
  <td width="61%" style='width:61.34%;padding:.75pt .75pt .75pt .75pt'>\r
  <p class=MsoNormal><span style='mso-fareast-font-family:"Times New Roman"'>${value}<o:p></o:p></span></p>\r
  </td>\r
 </tr>\r\n`).join('');
  return `<div><img src="cid:1@x" /></div>\r\n<div class=WordSection1>\r\n<br/>\r\n<p><span class=GramE>${entities('Cảm ơn Quý khách đã sử dụng dịch vụ MB eBanking.')}</span><br>\r\n${entities('MB xin thông báo giao dịch của Quý khách đã được thực hiện như sau:')}</p>\r\n<table class=MsoNormalTable border=0 cellpadding=0 width="92%"\r\n style='width:92.18%'>\r\n${tr}</table>\r\n<p>Xin ch&#226;n th&#224;nh c&#7843;m &#417;n.</p>\r\n</div>\r\n<p class="MsoNormal">H&#7897;i s&#7903;: To&agrave; nh&agrave; MB<br><em>&#272;T: </em>(+84) 24 6277 7222 <strong>|</strong></p>\r\n`;
}

function transferRows({ time, kind = 'Chuyển tiền nhanh ngoài MB', to = 'TRAN THI B - 0987654321', amount, content, status = 'Giao dịch thành công' }) {
  return [
    ['Ngày, giờ giao dịch', time],
    ['Loại giao dịch', kind],
    ['Số tham chiếu', '12345678901230001'],
    ['Tài khoản trích nợ', 'NGUYEN VAN A - 0123456789 (VND)'],
    kind === 'Thanh toán hóa đơn' ? ['Mã khách hàng', '0123456789'] : ['Người thụ hưởng', to],
    ['Số tiền giao dịch', `(VND) ${amount}`],
    ['Nội dung chuyển tiền', content],
    ['Cách thức lệnh', 'Thanh toán ngay'],
    ['Ngày nhập lệnh', time.slice(0, 10)],
    ['Thời gian', time],
    ['Tình trạng', status],
  ];
}

/** Email thẻ: bảng lồng trong bảng, số tiền và loại tiền nằm ở hai thẻ span. */
function cardHtml({ time, amount, currency = 'VND', limit = '5,000,000', content }) {
  const row = (label, value) => `                    <tr style="height:40px;">\r
                        <td style="width: 200px;">\r
                            <span style="font-weight:bold">${label}</span></td>\r
                        <td>\r
                            ${value}\r
            </td>\r
                    </tr>\r\n`;
  const money = (v) => `<span>${v}</span>\r\n              <span>${currency} </span>`;
  return `<meta http-equiv="Content-Type" content="text/html; charset=UTF-8" /><table style="line-height:1.8">\r
        <tr style="height:40px;">\r\n            <td>\r\n                <img alt="" src="https://example.com/h.png" />\r\n            </td>            \r\n        </tr>\r
        <tr style="height:40px;">\r\n            <td style="font-size:medium">\r\n        <span>Kính gửi: Quý khách NGUYEN VAN A,</span>\r\n            </td>\r\n        </tr>\r
        <tr style="height:40px;">\r\n            <td>\r\n                <table style="margin-left:30px;">\r
${row('Thông tin thẻ', '123456....7890')}${row('Hạn mức tín dụng còn lại', money(limit))}${row('Giao dịch gần nhất', money(amount))}${row('Ngày, giờ giao dịch', time)}${row('Nội dung', content)}                </table>\r
            </td>\r\n        </tr>\r
        <tr style="height:40px;">\r\n      <td>Trân trọng cảm ơn Quý khách đã sử dụng dịch vụ thẻ của MB! <br /></td>\r\n  </tr>\r\n     </table>`;
}

/** Thông báo dư nợ thẻ: có số tiền nhưng không phải giao dịch. */
const STATEMENT_HTML = '<table><tr><td>Kính gửi Quý khách</td><td>: NGUYEN VAN A</td></tr><tr><td>Địa chỉ</td><td>: SO 1 DUONG X</td></tr><tr><td>Dư nợ tại ngày sao kê</td><td>: 2,000,000 VNĐ</td></tr></table>';

function email(id, date, from, html) {
  return { id, date: new Date(date).getTime(), from, html };
}

/** Nạp Code.gs như Apps Script chạy; `mailbox` là mảng email (thứ tự bất kỳ). */
function loadScript(mailbox, { key } = {}) {
  const props = new Map(key ? [['KEY', key]] : []);
  const logs = [];
  const calls = { get: 0 };
  const signed = (buffer) => [...new Int8Array(buffer)];
  const sandbox = {
    console: { log: (m) => logs.push(m) },
    PropertiesService: {
      getScriptProperties: () => ({
        getProperty: (k) => (props.has(k) ? props.get(k) : null),
        setProperty: (k, v) => props.set(k, v),
      }),
    },
    ContentService: {
      MimeType: { JSON: 'application/json' },
      createTextOutput(text) {
        const out = { text, mime: 'text/plain', setMimeType(m) { out.mime = m; return out; } };
        return out;
      },
    },
    Utilities: {
      DigestAlgorithm: { SHA_256: 'sha256' },
      getUuid: () => crypto.randomUUID(),
      computeDigest: (alg, text) => signed(crypto.createHash(alg).update(text).digest()),
      base64DecodeWebSafe: (s) => signed(Buffer.from(s, 'base64url')),
      newBlob: (bytes) => ({ getDataAsString: (cs) => Buffer.from(Int8Array.from(bytes).buffer).toString(cs) }),
    },
    Gmail: {
      Users: {
        Messages: {
          list(user, { q, maxResults, pageToken }) {
            const senders = [...q.matchAll(/from:(\S+?)(?=[\s}])/g)].map((m) => m[1]);
            const after = Number(/after:(\d+)/.exec(q)[1]);
            // Tìm "from:" của Gmail khớp rộng (cả tên hiển thị), như thật.
            const found = mailbox
              .filter((m) => senders.some((s) => m.from.toLowerCase().includes(s)) && m.date / 1000 > after)
              .sort((a, b) => b.date - a.date);
            const start = Number(pageToken || 0);
            const page = found.slice(start, start + maxResults);
            // Không có email nào: Gmail bỏ hẳn trường "messages".
            return {
              ...(page.length ? { messages: page.map((m) => ({ id: m.id })) } : {}),
              ...(start + maxResults < found.length ? { nextPageToken: String(start + maxResults) } : {}),
            };
          },
          get(user, id) {
            calls.get += 1;
            const m = mailbox.find((x) => x.id === id);
            if (!m) throw new Error('Requested entity was not found.');
            const raw = Buffer.from(m.html, 'utf8');
            // Dịch vụ Gmail của Apps Script có thể trả mảng byte thay cho base64url: thử cả hai.
            const data = calls.get % 2 ? raw.toString('base64url') : signed(raw);
            const html = { mimeType: 'text/html', filename: '', body: { size: raw.length, data } };
            const headers = [{ name: 'From', value: m.from }];
            const payload = m.from.includes(EBANKING)
              ? { mimeType: 'multipart/related', headers, body: { size: 0 }, parts: [html, { mimeType: 'image/png', filename: 'header.png', body: { attachmentId: 'x' } }] }
              : { ...html, headers };
            return { id, internalDate: String(m.date), payload };
          },
        },
      },
    },
  };
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(SOURCE, 'utf8'), sandbox, { filename: 'Code.gs' });
  return {
    sandbox,
    logs,
    calls,
    props,
    post(body) {
      return JSON.parse(sandbox.doPost({ postData: { contents: typeof body === 'string' ? body : JSON.stringify(body) } }).text);
    },
  };
}

/**
 * Máy chủ HTTPS đóng vai script.google.com: POST /exec trả 302 sang script.googleusercontent.com,
 * nơi trả JSON kèm Access-Control-Allow-Origin: * (đúng như Apps Script thật).
 */
function startServer(script, workDir) {
  const keyFile = path.join(workDir, 'fake.key');
  const certFile = path.join(workDir, 'fake.crt');
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=script.google.com',
    '-keyout', keyFile, '-out', certFile], { stdio: 'ignore' });
  const results = new Map();
  const requests = [];
  const server = https.createServer({ key: fs.readFileSync(keyFile), cert: fs.readFileSync(certFile) }, (req, res) => {
    let body = '';
    req.on('data', (c) => { body += c; });
    req.on('end', () => {
      requests.push({ host: req.headers.host, method: req.method, url: req.url, headers: req.headers, body });
      const url = new URL(req.url, `https://${req.headers.host}`);
      if (url.hostname === 'script.google.com' && req.method === 'POST' && url.pathname === '/macros/s/AKfycbTEST/exec') {
        const id = crypto.randomUUID();
        results.set(id, script.sandbox.doPost({ postData: { contents: body } }));
        res.writeHead(302, { Location: `https://script.googleusercontent.com/macros/echo?user_content_key=${id}`, 'Access-Control-Allow-Origin': '*' });
        res.end('<HTML>Moved Temporarily</HTML>');
        return;
      }
      const out = url.hostname === 'script.googleusercontent.com' && results.get(url.searchParams.get('user_content_key'));
      if (out && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': `${out.mime}; charset=utf-8`, 'Access-Control-Allow-Origin': '*' });
        res.end(out.text);
        return;
      }
      // Gồm cả OPTIONS: Apps Script không trả lời preflight, ứng dụng phải gửi "simple request".
      res.writeHead(405);
      res.end();
    });
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({ port: server.address().port, requests, close: () => server.close() }));
  });
}

module.exports = { EBANKING, CARD, STATEMENT_HTML, ebankingHtml, transferRows, cardHtml, email, loadScript, startServer };
