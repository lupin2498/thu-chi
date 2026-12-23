// Kiểm thử đầu-cuối bản PWA trên Chromium (Playwright):
//   node pwa/tool/e2e_test.js http://127.0.0.1:8765/thu-chi/ <thư mục tạm>
// Mở app như người dùng: cài đặt được (manifest + service worker), ghi chép, dán SMS,
// tải lại còn dữ liệu, sao lưu / xuất CSV / khôi phục, mở lại khi mất mạng.
'use strict';

// Máy dev: gói playwright (kèm Chromium). CI: playwright-core + Chrome có sẵn (PW_CHANNEL=chrome).
let playwright;
try {
  playwright = require('playwright');
} catch (_) {
  playwright = require('playwright-core');
}
const { chromium } = playwright;
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const BASE = process.argv[2] || 'http://127.0.0.1:8765/thu-chi/';
const WORK = fs.mkdtempSync(path.join(process.argv[3] || require('os').tmpdir(), 'pwa-e2e-'));
const SMS = 'TK 0xxx6789|GD: -150,000VND 22/12/26 16:30 |SD: 2,345,678VND|ND: NGUYEN VAN A chuyen tien';

let step = 0;
function log(msg) {
  step += 1;
  console.log(`${String(step).padStart(2, '0')}. ${msg}`);
}

async function waitFirstFrame(page) {
  await page.waitForFunction(() => !document.getElementById('loading'), null, { timeout: 90000 });
  // Bật cây khả năng truy cập của Flutter để tìm nút theo tên.
  await page.evaluate(() => document.querySelector('flt-semantics-placeholder')?.click());
  await page.waitForSelector('flt-semantics[role="button"]', { timeout: 30000 });
}

const button = (page, name) => page.getByRole('button', { name, exact: true });

async function typeInto(page, selector, text) {
  const field = page.locator(selector).first();
  await field.waitFor({ timeout: 15000 });
  await field.click();
  // Đợi Flutter chuyển ô nhập sang trạng thái gõ (gõ ngay sẽ mất ký tự đầu).
  await page.waitForTimeout(400);
  await page.keyboard.type(text, { delay: 15 });
}

async function semanticsText(page) {
  return page.evaluate(() =>
    [...document.querySelectorAll('flt-semantics')]
      .map((e) => `${e.getAttribute('aria-label') || ''} ${e.textContent || ''}`)
      .join('\n'),
  );
}

async function expectText(page, ...needles) {
  await page.waitForFunction(
    (list) => {
      const all = [...document.querySelectorAll('flt-semantics')]
        .map((e) => `${e.getAttribute('aria-label') || ''} ${e.textContent || ''}`)
        .join('\n');
      return list.every((n) => all.includes(n));
    },
    needles,
    { timeout: 20000 },
  ).catch(async (e) => {
    throw new Error(`Không thấy ${JSON.stringify(needles)}:\n${(await semanticsText(page)).slice(0, 1500)}\n${e}`);
  });
}

async function download(page, buttonName) {
  const [file] = await Promise.all([page.waitForEvent('download', { timeout: 20000 }), button(page, buttonName).click()]);
  const target = path.join(WORK, file.suggestedFilename());
  await file.saveAs(target);
  return target;
}

(async () => {
  const context = await chromium.launchPersistentContext(path.join(WORK, 'profile'), {
    channel: process.env.PW_CHANNEL || undefined,
    viewport: { width: 390, height: 844 },
    locale: 'vi-VN',
    acceptDownloads: true,
  });
  const page = context.pages()[0] || (await context.newPage());
  const errors = [];
  // Ứng dụng phải tự chứa đủ (font, CanvasKit...): không gọi ra máy chủ nào khác.
  const external = [];
  const origin = new URL(BASE).origin;
  context.on('request', (r) => {
    const url = r.url();
    if (!url.startsWith(origin) && !url.startsWith('blob:') && !url.startsWith('data:')) external.push(url);
  });
  page.on('pageerror', (e) => errors.push(`pageerror: ${e}`));
  page.on('console', (m) => {
    if (m.type() === 'error') errors.push(`console: ${m.text()}`);
  });

  await page.goto(BASE);
  await waitFirstFrame(page);
  log('Mở app: hiện màn Tổng quan');
  await expectText(page, 'Tổng số dư', 'Ghi chép gần đây');

  // Cài đặt được: Chrome không báo lỗi nào về khả năng cài (manifest, biểu tượng, service worker).
  const info = await page.evaluate(async () => {
    const reg = await navigator.serviceWorker.ready;
    for (let i = 0; i < 50 && !navigator.serviceWorker.controller; i++) {
      await new Promise((r) => setTimeout(r, 100));
    }
    const keys = await caches.keys();
    const cache = await caches.open(keys.find((k) => k.startsWith('sothuchi-')));
    const files = (await cache.keys()).map((r) => new URL(r.url).pathname);
    return { sw: reg.active.scriptURL, controlled: !!navigator.serviceWorker.controller, keys, files };
  });
  assert.ok(info.sw.endsWith('/thu-chi/sw.js'), info.sw);
  assert.ok(info.controlled, 'trang chưa do service worker quản lý');
  for (const f of ['index.html', 'main.dart.js', 'flutter_bootstrap.js', 'sqlite3.wasm', 'sqflite_sw.js',
    'canvaskit/chromium/canvaskit.wasm', 'assets/fonts/Roboto-Regular.ttf', 'manifest.json']) {
    assert.ok(info.files.includes('/thu-chi/' + f), `chưa lưu sẵn ${f}`);
  }
  assert.ok(!info.files.includes('/thu-chi/canvaskit/canvaskit.wasm'), 'lưu thừa bản CanvasKit không dùng');
  log(`Service worker hoạt động, đã lưu sẵn ${info.files.length} tệp (${info.keys.join(', ')})`);

  const cdp = await context.newCDPSession(page);
  const manifest = await cdp.send('Page.getAppManifest');
  assert.deepStrictEqual(manifest.errors, [], JSON.stringify(manifest.errors));
  const parsed = JSON.parse(manifest.data);
  assert.strictEqual(parsed.name, 'Sổ Thu Chi');
  assert.strictEqual(parsed.display, 'standalone');
  const installability = await cdp.send('Page.getInstallabilityErrors');
  assert.deepStrictEqual(installability.installabilityErrors, [], JSON.stringify(installability.installabilityErrors));
  for (const icon of parsed.icons) {
    const size = await page.evaluate(async (src) => {
      const img = new Image();
      img.src = src;
      await img.decode();
      return `${img.naturalWidth}x${img.naturalHeight}`;
    }, icon.src);
    assert.strictEqual(size, icon.sizes, icon.src);
  }
  log('Chrome xác nhận cài được (không có lỗi manifest / khả năng cài), 4 biểu tượng đúng kích thước');

  // Ghi chép thủ công.
  await button(page, 'Ghi chép (giữ để nói)').click();
  await typeInto(page, 'input[aria-label^="Số tiền"]', '45000');
  await typeInto(page, 'textarea[aria-label="Diễn giải"]', 'Ăn trưa');
  await button(page, 'Lưu').click();
  await expectText(page, '-45.000 đ', 'Ăn trưa');
  log('Thêm giao dịch "Ăn trưa" 45.000 đ bằng màn Ghi chép');

  // Dán SMS ngân hàng -> cửa sổ ghi nhanh có sẵn số tiền.
  await button(page, 'Dán SMS/thông báo').click();
  await typeInto(page, 'textarea, input[type="text"]', SMS);
  await button(page, 'Phân tích').click();
  await expectText(page, 'Đã trích xuất số tiền', 'ND: NGUYEN VAN A chuyen tien');
  await button(page, 'Lưu').click();
  await expectText(page, '-150.000 đ', '-45.000 đ');
  log('Dán SMS ngân hàng: đọc đúng 150.000 đ, lưu được');

  await page.reload();
  await waitFirstFrame(page);
  await expectText(page, '-150.000 đ', '-45.000 đ', 'Ăn trưa');
  log('Tải lại trang: dữ liệu vẫn còn (lưu trong trình duyệt)');

  // Sao lưu + xuất CSV (tải tệp về máy).
  await button(page, 'Khác').click();
  await expectText(page, 'Sổ Thu Chi 1.0.3');
  const backupPath = await download(page, 'Sao lưu dữ liệu Tạo tệp .json để lưu Drive, Zalo, email…');
  const backup = JSON.parse(fs.readFileSync(backupPath, 'utf8'));
  assert.strictEqual(backup.app, 'so_thu_chi');
  assert.deepStrictEqual(backup.transactions.map((t) => t.amount).sort((a, b) => a - b), [45000, 150000]);
  const csvPath = await download(page, 'Xuất Excel (CSV) Toàn bộ giao dịch');
  const csv = fs.readFileSync(csvPath, 'utf8');
  assert.ok(csv.startsWith('\ufeffNgày,Giờ,Loại,Số tiền'), csv.slice(0, 40));
  assert.strictEqual(csv.trim().split('\n').length, 3);
  log(`Sao lưu (${path.basename(backupPath)}) và xuất CSV tải về đúng nội dung`);

  // Mất mạng: app vẫn mở, dữ liệu vẫn còn, vẫn ghi được.
  await context.setOffline(true);
  await page.reload();
  await waitFirstFrame(page);
  await button(page, 'Tổng quan').click();
  await expectText(page, '-150.000 đ', '-45.000 đ');
  await button(page, 'Ghi chép (giữ để nói)').click();
  await typeInto(page, 'input[aria-label^="Số tiền"]', '30000');
  await typeInto(page, 'textarea[aria-label="Diễn giải"]', 'Cà phê');
  await button(page, 'Lưu').click();
  await expectText(page, '-30.000 đ', 'Cà phê');
  log('Không có mạng: mở lại được app, dữ liệu còn, ghi thêm "Cà phê" 30.000 đ');

  // Khôi phục bản sao lưu (vẫn không có mạng): quay về 2 giao dịch.
  await button(page, 'Khác').click();
  const [chooser] = await Promise.all([
    page.waitForEvent('filechooser', { timeout: 15000 }),
    button(page, 'Khôi phục dữ liệu Từ tệp sao lưu (ghi đè dữ liệu hiện tại)').click(),
  ]);
  await chooser.setFiles(backupPath);
  await button(page, 'Khôi phục').click();
  await expectText(page, 'Đã khôi phục dữ liệu');
  await button(page, 'Tổng quan').click();
  await expectText(page, '-150.000 đ', '-45.000 đ');
  assert.ok(!(await semanticsText(page)).includes('Cà phê'), 'khôi phục chưa ghi đè dữ liệu');
  log('Khôi phục từ tệp sao lưu: về đúng 2 giao dịch');

  await page.screenshot({ path: path.join(WORK, 'pwa.png') });

  // Màn hướng dẫn riêng cho bản web (không phải hướng dẫn Phím tắt iPhone).
  await button(page, 'Khác').click();
  await button(page, 'Tự động ghi chép Dán SMS/thông báo ngân hàng hoặc nói để ghi').click();
  await expectText(page, 'Ghi nhanh trên trình duyệt', 'Tổng quan → "Dán SMS/thông báo"');
  await page.waitForTimeout(500);
  await page.screenshot({ path: path.join(WORK, 'web-guide.png') });
  log('Màn "Ghi nhanh trên trình duyệt" hiển thị đúng');
  await context.close();

  assert.deepStrictEqual(external, [], `gọi ra ngoài: ${external.join(', ')}`);

  // Lỗi chấp nhận được: tải tệp khi mất mạng (không có), nhận dạng giọng nói không có micro.
  const real = errors.filter((e) => !/speech|microphone|not-allowed|audio-capture/i.test(e));
  assert.deepStrictEqual(real, [], real.join('\n'));
  log(`Không có lỗi JavaScript, không tải gì từ máy chủ khác. Ảnh chụp: ${WORK}`);
})().catch((e) => {
  console.error('THẤT BẠI:', e);
  process.exit(1);
});
