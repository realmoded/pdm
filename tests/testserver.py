#!/usr/bin/env python3
"""Local HTTP server that imitates the server behaviours pdm has to cope with.

Usage: testserver.py [PORT]   (default 8099, listens on 127.0.0.1 only)

Every file's content is generated from its size, so a test can compute the
expected SHA-256 with /sha/<size>. Routes:

  /file/<size>[/name]   ranged downloads (206), the normal case
  /norange/<size>       ignores Range and always sends the whole file (200)
  /liar/<size>          answers the first-byte probe with 206, then ignores ranges
  /flaky/<size>         drops each connection after 300 KB, to force retries
  /slow/<size>          sends at about 200 KB/s per connection, for interrupt tests
  /busy/<n>/<size>      answers 503 to the first <n> requests, then serves normally
  /cd/<size>            Content-Disposition: filename="report final.bin"
  /cdstar/<size>        Content-Disposition: filename*=UTF-8''na%C3%AFve%20file.bin
  /redirect/<n>/<rest>  <n> redirects, then /<rest>
  /signed/<size>        redirects to a link that expires after 3 seconds
  /status/<code>        replies with that status code
  /sha/<size>           the SHA-256 of /file/<size>, as text
"""
import hashlib
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_cache = {}
_cache_lock = threading.Lock()
_busy_counts = {}


def content(size):
    """Deterministic bytes for a file of this size (SHA-256 counter stream)."""
    with _cache_lock:
        if size not in _cache:
            out = bytearray()
            n = 0
            while len(out) < size:
                out += hashlib.sha256(b"pdm-%d-%d" % (size, n)).digest()
                n += 1
            _cache[size] = bytes(out[:size])
        return _cache[size]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def reply(self, code, body=b"", headers=None):
        self.send_response(code)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def redirect(self, location):
        self.reply(302, b"", {"Location": location})

    def parse_range(self, size):
        """Returns (start, end) for a satisfiable Range header, None if there is
        no Range header, or "bad" if it can't be satisfied."""
        h = self.headers.get("Range")
        if not h or not h.startswith("bytes="):
            return None
        a, _, b = h[6:].split(",")[0].partition("-")
        try:
            if a == "":
                start, end = max(0, size - int(b)), size - 1
            else:
                start = int(a)
                end = int(b) if b else size - 1
        except ValueError:
            return None
        if size == 0 or start >= size or start > end:
            return "bad"
        return start, min(end, size - 1)

    def send_file(self, size, honour_range=True, extra=None, drop_after=None, rate=None):
        data = content(size)
        rng = self.parse_range(size) if honour_range else None
        headers = {"Accept-Ranges": "bytes" if honour_range else "none",
                   "Content-Type": "application/octet-stream",
                   "ETag": '"%d"' % size}
        headers.update(extra or {})
        if rng == "bad":
            headers["Content-Range"] = "bytes */%d" % size
            return self.reply(416, b"", headers)
        if rng is None:
            code, body = 200, data
        else:
            start, end = rng
            code, body = 206, data[start:end + 1]
            headers["Content-Range"] = "bytes %d-%d/%d" % (start, end, size)
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command == "HEAD":
            return
        if drop_after is not None and len(body) > drop_after:
            self.wfile.write(body[:drop_after])
            self.wfile.flush()
            self.close_connection = True
            self.connection.shutdown(2)
            return
        if rate:
            step = 16384
            for i in range(0, len(body), step):
                self.wfile.write(body[i:i + step])
                time.sleep(step / rate)
            return
        self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        p = [urllib.parse.unquote(x) for x in path.strip("/").split("/")]
        try:
            kind = p[0]
            if kind == "file":
                return self.send_file(int(p[1]))
            if kind == "norange":
                return self.send_file(int(p[1]), honour_range=False)
            if kind == "liar":
                if self.headers.get("Range") == "bytes=0-0":
                    return self.send_file(int(p[1]))
                return self.send_file(int(p[1]), honour_range=False)
            if kind == "flaky":
                return self.send_file(int(p[1]), drop_after=300 * 1024)
            if kind == "slow":
                return self.send_file(int(p[1]), rate=200 * 1024)
            if kind == "busy":
                key = self.path
                with _cache_lock:
                    _busy_counts[key] = _busy_counts.get(key, 0) + 1
                    count = _busy_counts[key]
                if count <= int(p[1]):
                    return self.reply(503, b"busy\n", {"Retry-After": "1"})
                return self.send_file(int(p[2]))
            if kind == "cd":
                return self.send_file(int(p[1]), extra={
                    "Content-Disposition": 'attachment; filename="report final.bin"'})
            if kind == "cdstar":
                return self.send_file(int(p[1]), extra={
                    "Content-Disposition": "attachment; filename*=UTF-8''na%C3%AFve%20file.bin"})
            if kind == "redirect":
                n = int(p[1])
                rest = "/".join(urllib.parse.quote(x) for x in p[2:])
                if n > 1:
                    return self.redirect("/redirect/%d/%s" % (n - 1, rest))
                return self.redirect("/" + rest)
            if kind == "signed":
                return self.redirect("/expiring/%s?exp=%d" % (p[1], time.time() + 3))
            if kind == "expiring":
                if time.time() > float(query.get("exp", ["0"])[0]):
                    return self.reply(403, b"link expired\n")
                return self.send_file(int(p[1]), rate=400 * 1024)
            if kind == "status":
                return self.reply(int(p[1]), b"status %s\n" % p[1].encode())
            if kind == "sha":
                return self.reply(200, hashlib.sha256(content(int(p[1]))).hexdigest().encode() + b"\n",
                                  {"Content-Type": "text/plain"})
        except (IndexError, ValueError):
            pass
        except (BrokenPipeError, ConnectionResetError):
            return
        self.reply(404, b"not found\n")


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8099
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.daemon_threads = True
    print("pdm test server on http://127.0.0.1:%d" % port, flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
