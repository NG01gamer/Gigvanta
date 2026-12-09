"""A stand-in for Resend's batch API, for the local dev stack and its tests.

It never sends anything. It records every request and answers as a test told
it to, so the database's email job can be tested against Resend's answers
(good, partly refused, quota, server errors, HTML error pages, time-outs).

  POST /emails/batch   records {headers, body, raw} and answers the next
                       scripted answer, or 200 with an id for every email
  POST /_fake/script   appends a JSON list of answers to the script
  GET  /_fake/requests the recorded requests, oldest first
  POST /_fake/reset    forgets the requests and the script

A scripted answer is one of:
  {"status": 429, "body": {...}}                       JSON
  {"status": 502, "raw": "<html>…", "content_type": "text/html"}
  {"status": 200, "fail_indexes": [1, 3]}              those emails refused
  {"status": 200}                                      the usual answer
each with an optional "delay" in seconds before the answer.

Runs with the Python standard library only: python fake_resend.py [port]
"""
import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_lock = threading.Lock()
_requests = []
_script = []


def _answer_for(body, answer):
    """(status, content type, bytes) for one request and its scripted answer."""
    count = len(body) if isinstance(body, list) else 0
    if answer is None:
        answer = {"status": 200}
    status = int(answer.get("status", 200))
    if "raw" in answer:
        return status, answer.get("content_type", "text/plain"), str(answer["raw"]).encode("utf-8")
    if "body" in answer:
        return status, "application/json", json.dumps(answer["body"]).encode("utf-8")
    failed = set(answer.get("fail_indexes") or [])
    data = [{"id": f"fake-{i}"} for i in range(count) if i not in failed]
    errors = [{"index": i, "message": "refused"} for i in sorted(failed)]
    return status, "application/json", json.dumps({"data": data, "errors": errors}).encode("utf-8")


class Handler(BaseHTTPRequestHandler):
    server_version = "fake-resend/1"

    def log_message(self, *args):  # quiet
        pass

    def _read(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n).decode("utf-8", "replace") if n else ""

    def _send(self, status, content_type, payload):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _json(self, status, value):
        self._send(status, "application/json", json.dumps(value).encode("utf-8"))

    def do_GET(self):
        if self.path == "/_fake/requests":
            with _lock:
                self._json(200, list(_requests))
        else:
            self._json(404, {"name": "not_found"})

    def do_POST(self):
        raw = self._read()
        if self.path == "/_fake/reset":
            with _lock:
                _requests.clear()
                _script.clear()
            self._json(200, {"ok": True})
        elif self.path == "/_fake/script":
            answers = json.loads(raw or "[]")
            with _lock:
                _script.extend(answers if isinstance(answers, list) else [answers])
            self._json(200, {"ok": True})
        elif self.path == "/emails/batch":
            try:
                body = json.loads(raw)
            except ValueError:
                body = None
            with _lock:
                _requests.append({"headers": {k.lower(): v for k, v in self.headers.items()},
                                  "body": body, "raw": raw})
                answer = _script.pop(0) if _script else None
            if answer and answer.get("delay"):
                time.sleep(float(answer["delay"]))
            self._send(*_answer_for(body, answer))
        else:
            self._json(404, {"name": "not_found"})


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8025
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
