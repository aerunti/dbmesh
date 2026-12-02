#!/usr/bin/env python3
"""Tiny reverse proxy that corrupts or strips DBMesh batch checksums.

Usage: checksum-proxy.py TARGET_URL LISTEN_PORT MODE
  TARGET_URL  e.g. http://127.0.0.1:18580
  MODE        corrupt (mutate a snapshot row) or strip (drop "checksum")
"""
import http.server
import re
import sys
import urllib.error
import urllib.request

TARGET, PORT, MODE = sys.argv[1].rstrip("/"), int(sys.argv[2]), sys.argv[3]


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        request = urllib.request.Request(TARGET + self.path)
        for name, value in self.headers.items():
            if name.lower() in ("host", "connection", "content-length"):
                continue
            request.add_header(name, value)
        try:
            with urllib.request.urlopen(request) as response:
                body = response.read()
                status = response.status
                headers = dict(response.headers)
        except urllib.error.HTTPError as error:
            body = error.read()
            status = error.code
            headers = dict(error.headers)

        if MODE == "corrupt" and b'"rows"' in body:
            body = body.replace(b'"alpha"', b'"alphx"', 1)
        elif MODE == "strip":
            body = re.sub(rb',"checksum":"[0-9a-f]+"', b"", body)

        self.send_response(status)
        for name, value in headers.items():
            if name.lower() in ("content-length", "transfer-encoding",
                                "connection"):
                continue
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
