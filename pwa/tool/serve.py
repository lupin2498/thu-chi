# Máy chủ tĩnh để thử bản PWA: python3 pwa/tool/serve.py <thư mục chứa thu-chi/> <cổng>
import functools, http.server, sys
class H(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, '.wasm': 'application/wasm', '.js': 'text/javascript', '.json': 'application/json'}
    def log_message(self, *a): pass
    def do_GET(self):
        # Thời điểm sửa tệp chỉ tính theo giây: bỏ hỏi-lại theo thời gian để luôn trả nội dung mới.
        del self.headers['If-Modified-Since']
        return super().do_GET()
    def end_headers(self):
        # Giống GitHub Pages: cho phép trình duyệt giữ tệp 10 phút.
        self.send_header('Cache-Control', 'max-age=600')
        super().end_headers()
root, port = sys.argv[1], int(sys.argv[2])
http.server.ThreadingHTTPServer(('127.0.0.1', port), functools.partial(H, directory=root)).serve_forever()
