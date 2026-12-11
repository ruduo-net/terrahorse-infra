"""Loopback HTTP interface for the TerraHorse log analyzer."""

from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import sys
from threading import Lock

from storefront_log_journeys import LOCAL_CHECKOUT


UI = Path(__file__).with_name("storefront-log-ui")
ASSETS = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/app.js": ("app.js", "text/javascript; charset=utf-8"),
    "/style.css": ("style.css", "text/css; charset=utf-8"),
}


def serve(port, load_report, load_journey, valid_range, *, container=False):
    host = f"127.0.0.1:{port}"
    origin = f"http://{host}"
    bind_address = "0.0.0.0" if container else "127.0.0.1"
    report_lock = Lock()

    class DashboardHandler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def send(self, status, content_type, payload):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header(
                "Content-Security-Policy",
                "default-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
            )
            self.end_headers()
            self.wfile.write(payload)

        def json(self, status, data):
            self.send(status, "application/json; charset=utf-8", json.dumps(data).encode("utf-8"))

        def do_GET(self):
            if self.headers.get("Host") != host:
                self.json(403, {"error": "Use the dashboard’s local address."})
                return
            asset = ASSETS.get(self.path)
            if asset is None:
                self.json(404, {"error": "Page not found."})
                return
            name, content_type = asset
            self.send(200, content_type, (UI / name).read_bytes())

        def do_POST(self):
            if self.headers.get("Host") != host or self.headers.get("Origin") != origin:
                self.json(403, {"error": "Use the dashboard’s local address."})
                return
            if self.path not in ("/api/report", "/api/sync", "/api/journey"):
                self.json(404, {"error": "Page not found."})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 512 or self.headers.get_content_type() != "application/json":
                    raise ValueError
                args = json.loads(self.rfile.read(length))
                environment = args["environment"]
                first = date.fromisoformat(args["first"])
                last = date.fromisoformat(args["last"])
                if environment not in ("dev", "prod") or not valid_range(first, last):
                    raise ValueError
                if self.path == "/api/journey":
                    checkout = args["checkout"]
                    if not LOCAL_CHECKOUT.fullmatch(checkout):
                        raise ValueError
            except (KeyError, TypeError, ValueError):
                self.json(400, {"error": "Choose an environment and a valid date range."})
                return
            if not report_lock.acquire(blocking=False):
                self.json(409, {"error": "A report is already running. Try again when it finishes."})
                return
            try:
                if self.path == "/api/journey":
                    result = load_journey(environment, first, last, checkout)
                else:
                    result = load_report(environment, first, last, sync=self.path == "/api/sync")
            except Exception as error:
                # The browser receives no AWS credentials, log payloads, or paginator tokens.
                print(f"Dashboard report failed ({type(error).__name__}).", file=sys.stderr)
                if self.path == "/api/sync":
                    sign_in = (
                        "To load a fresh AWS session, run scripts/storefront-logs-docker.sh login."
                        if container else "Check AWS sign-in in the terminal."
                    )
                    self.json(502, {"error": f"CloudWatch sync failed. {sign_in}"})
                else:
                    self.json(502, {"error": "The local report could not load. Check the dashboard log."})
                return
            finally:
                report_lock.release()
            self.json(200, result)

    with ThreadingHTTPServer((bind_address, port), DashboardHandler) as server:
        print(f"TerraHorse dashboard at {origin}/", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
