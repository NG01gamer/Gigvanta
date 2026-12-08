#!/usr/bin/env python3
"""Serve website/ for the browser tests, pointed at the local Supabase stack.

    python3 serve.py --port 8765 [--root website] [--signup-open] [--verification-open]

SUPABASE_URL and SUPABASE_ANON_KEY come from the environment, otherwise from
`supabase/dev/stack.sh env`. In the served index.html only, this fills the two
Supabase meta tags (escaped the same way as .github/workflows/pages.yml) and
replaces the CSP's `https://*.supabase.co` with the local origin, and sets the
Turnstile site key to Cloudflare's always-passing test key, and sets
gigvanta:repo to NG01gamer/Gigvanta (the download tests route GitHub's API). With
--signup-open it adds <meta name="gigvanta:signup-open" content="1">, and with
--verification-open <meta name="gigvanta:verification-open" content="1">; the
site honours both only on 127.0.0.1. Everything else is served unchanged.

Test-only routes (never part of website/):
    /__frame.html   a page that shows / in a frame (the framing guard test)
"""
import argparse
import html
import os
import re
import socket
import subprocess
import sys
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, '..', '..'))
CSP_TOKEN = 'https://*.supabase.co'
TS_PATTERN = r'<meta name="gigvanta:turnstile-site-key" content="[^"]*">'
TS_TEST_KEY = '1x00000000000000000000AA'
TEST_REPO = 'NG01gamer/Gigvanta'

FRAME_PAGE = b"""<!doctype html>
<html lang="en"><meta charset="utf-8"><title>Frame test</title>
<iframe src="/" title="Framed site" width="800" height="600"></iframe>
</html>
"""


def stack_env():
    env = {k: os.environ.get(k, '') for k in ('SUPABASE_URL', 'SUPABASE_ANON_KEY')}
    if not all(env.values()):
        try:
            out = subprocess.run([os.path.join(REPO, 'supabase', 'dev', 'stack.sh'), 'env'],
                                 capture_output=True, text=True, check=True).stdout
        except (OSError, subprocess.CalledProcessError) as e:
            sys.exit('serve.py: no SUPABASE_URL/SUPABASE_ANON_KEY and stack.sh env failed: %s' % e)
        for line in out.splitlines():
            k, _, v = line.partition('=')
            if k in env and not env[k]:
                env[k] = v.strip()
    return env['SUPABASE_URL'].rstrip('/'), env['SUPABASE_ANON_KEY']


def origin(url):
    p = urlsplit(url)
    return '%s://%s' % (p.scheme, p.netloc)


def rewrite_index(text, sb_url, sb_key, signup_open, verification_open=False):
    for name, value in (('supabase-url', sb_url), ('supabase-anon-key', sb_key)):
        old = '<meta name="gigvanta:%s" content="">' % name
        assert old in text, old
        text = text.replace(old, '<meta name="gigvanta:%s" content="%s">'
                            % (name, html.escape(value.strip(), quote=True)))
    if CSP_TOKEN in text:
        assert text.count(CSP_TOKEN) == 1, CSP_TOKEN
        text = text.replace(CSP_TOKEN, origin(sb_url))
    # The bot check uses Cloudflare's always-passing test key; the tests stub the widget.
    ts = re.findall(TS_PATTERN, text)
    if ts:
        assert len(ts) == 1, TS_PATTERN
        text = re.sub(TS_PATTERN, '<meta name="gigvanta:turnstile-site-key" content="%s">' % TS_TEST_KEY, text)
    # The releases come from the real repository; tests route api.github.com.
    repo_tag = '<meta name="gigvanta:repo" content="">'
    if repo_tag in text:
        text = text.replace(repo_tag, '<meta name="gigvanta:repo" content="%s">' % TEST_REPO, 1)
    anchor = '<meta name="gigvanta:supabase-url"'
    if signup_open:
        text = text.replace(anchor, '<meta name="gigvanta:signup-open" content="1">\n' + anchor, 1)
    if verification_open:
        text = text.replace(anchor, '<meta name="gigvanta:verification-open" content="1">\n' + anchor, 1)
    return text


class Server(ThreadingHTTPServer):
    # socketserver listens with a backlog of 5. Several browsers loading the
    # site at once (the tests run in parallel, next to other test runs) overflow
    # that queue on a busy machine; the kernel then answers with SYN cookies,
    # as it did on the stack's gateway (supabase/dev/gateway.py).
    request_queue_size = socket.SOMAXCONN


class Handler(SimpleHTTPRequestHandler):
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map,
                      '.js': 'text/javascript', '.mjs': 'text/javascript',
                      '.json': 'application/json', '.css': 'text/css',
                      '.svg': 'image/svg+xml', '.webp': 'image/webp', '.woff2': 'font/woff2',
                      '.html': 'text/html; charset=utf-8'}

    def __init__(self, *args, index_bytes, **kw):
        self.index_bytes = index_bytes
        super().__init__(*args, **kw)

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()

    def log_message(self, fmt, *args):  # keep the test output readable
        if os.environ.get('SERVE_LOG'):
            super().log_message(fmt, *args)

    def _send(self, body, ctype):
        self.send_response(200)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(body)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == '/__frame.html':
            return self._send(FRAME_PAGE, 'text/html; charset=utf-8')
        if path in ('/', '/index.html'):
            return self._send(self.index_bytes(), 'text/html; charset=utf-8')
        return super().do_GET()

    def do_HEAD(self):
        self.do_GET()


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--port', type=int, default=8765)
    ap.add_argument('--root', default=os.path.join(REPO, 'website'))
    ap.add_argument('--signup-open', action='store_true')
    ap.add_argument('--verification-open', action='store_true')
    a = ap.parse_args()
    root = os.path.abspath(a.root)
    sb_url, sb_key = stack_env()

    def index_bytes():  # read on every request, so edits show without a restart
        with open(os.path.join(root, 'index.html'), encoding='utf-8') as f:
            return rewrite_index(f.read(), sb_url, sb_key, a.signup_open, a.verification_open).encode('utf-8')

    handler = partial(Handler, directory=root, index_bytes=index_bytes)
    srv = Server(('127.0.0.1', a.port), handler)
    print('serving %s on http://127.0.0.1:%d/ (Supabase %s)' % (root, a.port, sb_url), flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
