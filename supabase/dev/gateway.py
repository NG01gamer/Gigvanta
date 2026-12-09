#!/usr/bin/env python3
"""Tiny Kong-like gateway for the local Gigvanta dev stack (stdlib only).

    /auth/v1/*  -> GoTrue    (AUTH_UPSTREAM, default http://127.0.0.1:54331)
    /rest/v1/*  -> PostgREST (REST_UPSTREAM, default http://127.0.0.1:54332)
    /storage/v1/* -> Storage (STORAGE_UPSTREAM, default http://127.0.0.1:54333)

Like Supabase's Kong, every request must carry an `apikey` header (or
`?apikey=` query parameter) equal to the anon or the service key. If the
request has no Authorization header, `Authorization: Bearer <apikey>` is added.

Usage:
    gateway.py serve [--host 127.0.0.1] [--port 54321]
    gateway.py keys            # print SUPABASE_ANON_KEY / SUPABASE_SERVICE_KEY
"""
import base64
import hashlib
import hmac
import http.client
import http.server
import json
import os
import socket
import socketserver
import sys
import urllib.parse

# Fixed development secret. NEVER use it for a real project.
JWT_SECRET = os.environ.get(
    "MICROWORK_DEV_JWT_SECRET",
    "microwork-local-dev-jwt-secret-not-for-production-0123456789",
)
# Fixed iat/exp so the keys are stable across restarts (2025-12-01 .. 2035-12-01).
_IAT = 1764547200
_EXP = 2080080000


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def make_jwt(claims: dict, secret: str = JWT_SECRET) -> str:
    header = _b64(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
    payload = _b64(json.dumps(claims, separators=(",", ":")).encode())
    sig = hmac.new(secret.encode(), f"{header}.{payload}".encode(), hashlib.sha256).digest()
    return f"{header}.{payload}.{_b64(sig)}"


ANON_KEY = make_jwt({"iss": "supabase-demo", "role": "anon", "iat": _IAT, "exp": _EXP})
SERVICE_KEY = make_jwt({"iss": "supabase-demo", "role": "service_role", "iat": _IAT, "exp": _EXP})

ROUTES = {
    "/auth/v1": os.environ.get("AUTH_UPSTREAM", "http://127.0.0.1:54331"),
    "/rest/v1": os.environ.get("REST_UPSTREAM", "http://127.0.0.1:54332"),
    "/storage/v1": os.environ.get("STORAGE_UPSTREAM", "http://127.0.0.1:54333"),
}

HOP_BY_HOP = {
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
    "te", "trailers", "transfer-encoding", "upgrade", "host", "content-length",
}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "microwork-dev-gateway"
    # A reply goes out in two writes, the headers and then the body. On a
    # kept-alive connection Nagle's algorithm holds the body back until the
    # client acknowledges the headers, and the client delays that ack by
    # 40 ms, so every request after a connection's first took 40 ms more
    # than it does through Kong (nginx sends with TCP_NODELAY).
    disable_nagle_algorithm = True

    def log_message(self, fmt, *args):  # quieter logs: one line per request
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def _reply(self, code: int, body: dict):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self._cors()
        self.end_headers()
        self.wfile.write(data)

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers",
                         "authorization, apikey, content-type, prefer, range, x-client-info, accept-profile, content-profile,"
                         " x-upsert, cache-control")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, PATCH, PUT, DELETE, OPTIONS")
        self.send_header("Access-Control-Expose-Headers", "content-range, content-location")

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _proxy(self):
        url = urllib.parse.urlsplit(self.path)
        prefix = next((p for p in ROUTES if url.path == p or url.path.startswith(p + "/")), None)
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        if prefix is None:
            return self._reply(404, {"message": "no Route matched with those values"})

        apikey = self.headers.get("apikey")
        query = urllib.parse.parse_qsl(url.query, keep_blank_values=True)
        if not apikey:
            apikey = next((v for k, v in query if k == "apikey"), None)
        if not apikey:
            return self._reply(401, {"message": "No API key found in request"})
        if not (hmac.compare_digest(apikey, ANON_KEY) or hmac.compare_digest(apikey, SERVICE_KEY)):
            return self._reply(401, {"message": "Invalid API key"})

        upstream = urllib.parse.urlsplit(ROUTES[prefix])
        path = url.path[len(prefix):] or "/"
        if url.query:
            path += "?" + url.query

        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP}
        if not any(k.lower() == "authorization" for k in headers):
            headers["Authorization"] = f"Bearer {apikey}"
        headers["X-Forwarded-Host"] = self.headers.get("Host", "")
        headers["X-Forwarded-Prefix"] = prefix
        if body is not None:
            headers["Content-Length"] = str(len(body))

        try:
            conn = http.client.HTTPConnection(upstream.hostname, upstream.port, timeout=60)
            conn.request(self.command, path, body=body, headers=headers)
            resp = conn.getresponse()
            data = resp.read()
        except OSError as exc:
            return self._reply(502, {"message": f"upstream error: {exc}"})

        self.send_response(resp.status, resp.reason)
        for k, v in resp.getheaders():
            if k.lower() not in HOP_BY_HOP and not k.lower().startswith("access-control-"):
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self._cors()
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        conn.close()

    do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = do_HEAD = _proxy


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    # socketserver listens with a backlog of 5. A burst of parallel requests
    # (the tests send 30 at once) on a busy machine overflows that queue; the
    # kernel then answers with SYN cookies and now and then resets a
    # connection the client already wrote its request to.
    request_queue_size = socket.SOMAXCONN


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "serve"
    if cmd == "keys":
        print(f"SUPABASE_ANON_KEY={ANON_KEY}")
        print(f"SUPABASE_SERVICE_KEY={SERVICE_KEY}")
        return 0
    if cmd == "serve":
        host, port = "127.0.0.1", 54321
        if "--host" in argv:
            host = argv[argv.index("--host") + 1]
        if "--port" in argv:
            port = int(argv[argv.index("--port") + 1])
        srv = Server((host, port), Handler)
        sys.stderr.write(f"gateway listening on http://{host}:{port}\n")
        srv.serve_forever()
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
