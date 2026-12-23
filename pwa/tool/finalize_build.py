#!/usr/bin/env python3
"""Hoàn thiện bản build web của Sổ Thu Chi (chạy sau `flutter build web`).

- Bỏ các tệp không dùng: biến thể CanvasKit cho bản WebAssembly, tệp .symbols,
  service worker cũ của Flutter.
- Điền phiên bản và danh sách tệp lưu sẵn (precache) vào sw.js.

Cách dùng: python3 tool/finalize_build.py build/web 1.0.3+4
"""
import hashlib
import json
import os
import shutil
import sys

UNUSED = (
    'flutter_service_worker.js',
    '.last_build_id',
    'canvaskit/skwasm.js', 'canvaskit/skwasm.wasm',
    'canvaskit/skwasm_heavy.js', 'canvaskit/skwasm_heavy.wasm',
    'canvaskit/wimp.js', 'canvaskit/wimp.wasm',
)
UNUSED_DIRS = ('canvaskit/webparagraph',)
# Có trong bản build nhưng không cần khi offline (chỉ trang giấy phép dùng tới).
NOT_PRECACHED = ('assets/NOTICES',)


def main(root: str, app_version: str) -> None:
    for rel in UNUSED:
        path = os.path.join(root, rel)
        if os.path.exists(path):
            os.remove(path)
    for rel in UNUSED_DIRS:
        shutil.rmtree(os.path.join(root, rel), ignore_errors=True)

    files = []
    for dirpath, _, names in os.walk(root):
        for name in names:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root).replace(os.sep, '/')
            if rel.endswith('.symbols'):
                os.remove(full)
                continue
            files.append(rel)
    files.sort()

    sw_path = os.path.join(root, 'sw.js')
    template = open(sw_path, encoding='utf-8').read()
    if '__PRECACHE__' not in template:
        sys.exit('sw.js đã được điền rồi (chạy lại flutter build web trước)')

    digest = hashlib.sha256(template.encode())
    for rel in files:
        if rel == 'sw.js':
            continue
        digest.update(rel.encode())
        with open(os.path.join(root, rel), 'rb') as f:
            digest.update(f.read())
    version = f'{app_version}-{digest.hexdigest()[:10]}'

    precache = [rel for rel in files if rel != 'sw.js' and rel not in NOT_PRECACHED]
    sw = template.replace("'__APP_VERSION__'", json.dumps(version))
    sw = sw.replace('__PRECACHE__', json.dumps(precache, indent=2))
    with open(sw_path, 'w', encoding='utf-8') as f:
        f.write(sw)

    total = sum(os.path.getsize(os.path.join(root, r)) for r in files)
    print(f'sw.js: phiên bản {version}, {len(precache)} tệp lưu sẵn; bản build {len(files)} tệp, {total / 1e6:.1f} MB')


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
