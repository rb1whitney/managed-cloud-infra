from collections import deque
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import signal
import threading
import time
from urllib.parse import urlsplit

MAX_BODY_BYTES = 1048576


class AuditStore:
    """Thread-safe in-memory audit event ring buffer (local dev; back with DB for HA)."""

    def __init__(self, max_events: int = 200):
        self._events = deque(maxlen=max_events)
        self._lock = threading.Lock()

    def add(self, payload: dict) -> dict:
        key = os.environ.get("AUDIT_SIGNING_KEY", "")
        entry = {
            "ts": int(time.time()),
            "payload": payload,
            "signed": bool(key),
        }
        if key:
            msg = json.dumps(payload, sort_keys=True).encode("utf-8")
            entry["sig"] = hmac.new(key.encode("utf-8"), msg, hashlib.sha256).hexdigest()
        with self._lock:
            self._events.append(entry)
        return entry

    def list_events(self) -> list:
        with self._lock:
            return list(self._events)


def make_server(host: str, port: int, store: AuditStore | None = None) -> ThreadingHTTPServer:
    """Create ThreadingHTTPServer bound to host:port with daemon threads and timeouts."""
    audit_store = store or AuditStore()

    class BoundedHTTPServer(ThreadingHTTPServer):
        daemon_threads = True
        allow_reuse_address = True

    class Handler(BaseHTTPRequestHandler):
        timeout = 10

        def _write_json(self, status: int, body: dict) -> None:
            raw = json.dumps(body).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, format: str, *args) -> None:  # noqa: A002
            return

        def do_GET(self) -> None:  # noqa: N802
            path = urlsplit(self.path).path
            if path in ("/healthz", "/readyz"):
                self._write_json(200, {"status": "ok", "service": "audit-service"})
                return
            if path == "/metrics":
                count = len(audit_store.list_events())
                body = (
                    "# HELP audit_service_buffered_events Buffered audit events in ring buffer\n"
                    "# TYPE audit_service_buffered_events gauge\n"
                    f"audit_service_buffered_events {count}\n"
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; version=0.0.4")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if path == "/events":
                events = audit_store.list_events()
                self._write_json(
                    200,
                    {
                        "service": "audit-service",
                        "secret_loaded": bool(os.environ.get("AUDIT_SIGNING_KEY")),
                        "count": len(events),
                        "events": events,
                    },
                )
                return
            self._write_json(404, {"error": "not found"})

        def do_POST(self) -> None:  # noqa: N802
            path = urlsplit(self.path).path
            if path != "/events":
                self._write_json(404, {"error": "not found"})
                return
            raw_len = self.headers.get("Content-Length")
            if raw_len is None:
                self._write_json(411, {"error": "Content-Length required"})
                return
            try:
                length = int(raw_len)
            except ValueError:
                self._write_json(400, {"error": "invalid Content-Length"})
                return
            if length < 0:
                self._write_json(400, {"error": "negative Content-Length"})
                return
            if length > MAX_BODY_BYTES:
                self._write_json(413, {"error": "payload too large"})
                return
            raw = self.rfile.read(length)
            try:
                payload = json.loads(raw.decode("utf-8")) if raw else {}
            except (UnicodeDecodeError, json.JSONDecodeError):
                self._write_json(400, {"error": "invalid json"})
                return
            if not isinstance(payload, dict):
                self._write_json(400, {"error": "json object required"})
                return
            entry = audit_store.add(payload)
            self._write_json(201, {"status": "recorded", "entry": entry})

    return BoundedHTTPServer((host, port), Handler)


def main() -> None:
    port = int(os.environ.get("PORT", "8000"))
    srv = make_server("0.0.0.0", port)

    def _shutdown(_signum, _frame) -> None:
        threading.Thread(target=srv.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)
    print(f"audit-service listening on :{port}", flush=True)
    srv.serve_forever()
    srv.server_close()


if __name__ == "__main__":
    main()
