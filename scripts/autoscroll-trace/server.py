#!/usr/bin/env python3
"""自动滚动闭环调参用的本地标定台（零依赖，只用标准库）。

用法:
    python3 scripts/autoscroll-trace/server.py --port 8765 --out /tmp/autoscroll-lab

- 浏览器打开 http://127.0.0.1:8765/ （可带 `?rows=1500&smooth=1`）→ 一个很长的确定性页面，
  每帧的 scrollY（带浏览器端时间戳）通过 sendBeacon 回传到这里，落盘 `<out>/scroll.jsonl`。
- 和 tShot 的 `TSHOT_AUTOSCROLL_TRACE=1` 遥测（`autoscroll-trace.jsonl`）按同一台机器的墙钟对齐，
  给 `analyze.py` 拟合「发多少行 ↔ 实际滚多少像素 ↔ 画布长高多少 ↔ 反馈晚几拍」。
"""
import argparse
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

ROOT = os.path.dirname(os.path.abspath(__file__))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--out", default="/tmp/autoscroll-lab")
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    scroll_path = os.path.join(args.out, "scroll.jsonl")
    # 每次启动清空，一次标定一份数据
    with open(scroll_path, "w", encoding="utf-8") as f:
        pass

    page_path = os.path.join(ROOT, "page.html")

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *a):  # 静音：标定期间每秒都有 beacon
            pass

        def _send(self, code, body, ctype):
            data = body if isinstance(body, bytes) else body.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            path = urlparse(self.path).path
            if path in ("/", "/index.html"):
                with open(page_path, "rb") as f:
                    self._send(200, f.read(), "text/html; charset=utf-8")
            elif path == "/ping":
                self._send(200, "ok", "text/plain")
            elif path == "/scroll.jsonl":
                # 方便调试直接看采集结果
                with open(scroll_path, "rb") as f:
                    self._send(200, f.read(), "application/jsonl")
            else:
                self._send(404, "not found", "text/plain")

        def do_POST(self):
            path = urlparse(self.path).path
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else b""
            if path == "/scroll":
                try:
                    payload = json.loads(body.decode("utf-8"))
                except Exception:
                    self._send(400, "bad json", "text/plain")
                    return
                rec = {"kind": "scroll", "recv": time.time() * 1000.0, "payload": payload}
                with open(scroll_path, "a", encoding="utf-8") as f:
                    f.write(json.dumps(rec, separators=(",", ":")) + "\n")
                self._send(204, "", "text/plain")
            elif path == "/meta":
                try:
                    payload = json.loads(body.decode("utf-8"))
                except Exception:
                    self._send(400, "bad json", "text/plain")
                    return
                rec = {"kind": "meta", "recv": time.time() * 1000.0, "payload": payload}
                with open(scroll_path, "a", encoding="utf-8") as f:
                    f.write(json.dumps(rec, separators=(",", ":")) + "\n")
                self._send(204, "", "text/plain")
            else:
                self._send(404, "not found", "text/plain")

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"标定台: http://127.0.0.1:{args.port}/  (scroll → {scroll_path})", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
