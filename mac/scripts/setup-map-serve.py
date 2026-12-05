#!/usr/bin/python3 -I
"""Setup Map page server: serves one folder on 127.0.0.1, this Mac only.

Usage: setup-map-serve.py PORT FOLDER
  PORT    the local port to listen on (launchd uses 8787)
  FOLDER  the folder to serve (launchd uses ~/ai/setup-map/site)

This is Python's own http.server with one change. Tailscale Serve forwards
https://<mac>/map/... here and strips "/map". When a folder is asked for without
its final slash (/map/system arrives as /system), the stock server answers with
an absolute redirect, "Location: /system/", and the browser leaves /map. This
one answers "Location: ./system/", which the browser resolves under the address
it actually used, so /map/system lands on /map/system/.

Standard library only, run with the macOS system Python (/usr/bin/python3).
Requests are logged to stderr; launchd appends them to ~/ai/setup-map/serve.log.
Tests: mac/tests/setup-map-serve.test.sh. Runs under com.oriel.setup-map-serve.
"""
import argparse
import functools
import http.server
import os
import urllib.parse


class Handler(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        parts = urllib.parse.urlsplit(self.path)
        if not parts.path.endswith("/") and os.path.isdir(self.translate_path(self.path)):
            # Relative to the folder's parent: only the last part, plus "./" so a
            # name such as "a:b" can never be read as a scheme.
            last = urllib.parse.unquote(parts.path.rsplit("/", 1)[-1])
            location = "./" + urllib.parse.quote(last) + "/"
            if parts.query:
                location += "?" + parts.query
            self.send_response(301)
            self.send_header("Location", location)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        return super().send_head()


def main():
    ap = argparse.ArgumentParser(description="Serve one folder on 127.0.0.1 (Setup Map page server).")
    ap.add_argument("port", type=int, help="local port, e.g. 8787")
    ap.add_argument("folder", help="folder to serve")
    args = ap.parse_args()
    handler = functools.partial(Handler, directory=args.folder)
    with http.server.ThreadingHTTPServer(("127.0.0.1", args.port), handler) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()
