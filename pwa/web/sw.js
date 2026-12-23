// Sổ Thu Chi – service worker: lưu sẵn toàn bộ ứng dụng để mở được khi không có mạng.
// Phiên bản và danh sách tệp lưu sẵn do tool/finalize_build.py điền khi build.
'use strict';

const VERSION = '__APP_VERSION__';
const CACHE = 'sothuchi-' + VERSION;
const PRECACHE = __PRECACHE__;
// Ứng dụng chọn 1 trong 2 bản CanvasKit tuỳ trình duyệt: chỉ lưu sẵn bản sẽ dùng.
// (như flutter_bootstrap.js, trừ ImageDecoder vốn không có trong service worker; đoán sai thì
// trang báo lại các tệp đã dùng qua tin nhắn 'cache-used' bên dưới).
const CHROMIUM = typeof Intl.v8BreakIterator !== 'undefined' && typeof Intl.Segmenter !== 'undefined';

function wanted(path) {
  if (!path.startsWith('canvaskit/')) return true;
  return CHROMIUM ? path.startsWith('canvaskit/chromium/') : !path.startsWith('canvaskit/chromium/');
}

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    // 'no-cache': hỏi lại máy chủ (không tải lại nếu tệp chưa đổi), tránh lưu nhầm tệp cũ.
    await cache.addAll(PRECACHE.filter(wanted).map((p) => new Request(p, { cache: 'no-cache' })));
    // Không skipWaiting: bản mới chỉ thay khi đóng hết cửa sổ ứng dụng, tránh mất dữ liệu đang nhập.
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key.startsWith('sothuchi-') && key !== CACHE) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

// Trang báo các tệp đã tải lúc mở (lần đầu trang chưa do service worker quản lý): lưu nốt.
self.addEventListener('message', (event) => {
  const data = event.data;
  if (!data || data.type !== 'cache-used' || !Array.isArray(data.urls)) return;
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    for (const raw of data.urls) {
      const url = new URL(raw, self.location.href);
      if (url.origin !== self.location.origin || url.pathname.endsWith('/sw.js')) continue;
      if (await cache.match(url.href, { ignoreSearch: true })) continue;
      try {
        const response = await fetch(url.href, { cache: 'no-cache' });
        if (response.ok) await cache.put(url.href, response);
      } catch (_) {
        // Mất mạng: thử lại lần mở sau.
      }
    }
  })());
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  // sw.js luôn lấy từ máy chủ (trình duyệt tự kiểm tra bản mới).
  if (url.origin !== self.location.origin || url.pathname.endsWith('/sw.js')) return;
  event.respondWith((async () => {
    const cache = await caches.open(CACHE);
    if (request.mode === 'navigate') {
      // Mọi trang (kể cả #/add?text=...) đều là index.html.
      const shell = await cache.match('index.html');
      if (shell) return shell;
      return fetch(request);
    }
    const hit = await cache.match(request, { ignoreSearch: true });
    if (hit) return hit;
    const response = await fetch(request);
    if (response.ok && response.type === 'basic') cache.put(request, response.clone());
    return response;
  })());
});
