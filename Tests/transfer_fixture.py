"""Controlled local transfer test. Identical per-byte delay on each connection."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import subprocess
import sys
import threading
import time

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(self):
        n = 150001 if self.path == "/video" else 42001
        start, end = 0, n - 1
        header = self.headers.get("Range")
        if header:
            start, end = map(int, header.removeprefix("bytes=").split("-"))
            end = min(end, n - 1)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{n}")
        else:
            self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        time.sleep((end - start + 1) / 200000)
        self.wfile.write(bytes(x % 256 for x in range(start, end + 1)))

with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    host = f"http://127.0.0.1:{server.server_port}"
    subprocess.run([sys.argv[1]], env=dict(os.environ, TEST_MEDIA_HOST=host), check=True, timeout=120)
