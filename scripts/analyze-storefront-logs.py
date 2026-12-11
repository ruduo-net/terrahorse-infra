#!/usr/bin/env python3
"""Read TerraHorse CloudWatch logs and produce an aggregate Markdown report."""

import argparse
from datetime import date, datetime, time, timedelta
from functools import partial
import hmac
import json
import math
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo

import storefront_log_journeys as journeys


TIMEZONE = ZoneInfo("Europe/Vilnius")
LOG_GROUP_ARN = "arn:aws:logs:eu-north-1:462432303731:log-group:/terrahorse/{environment}/storefront"
PRODUCT_PATH = re.compile(r"/(?:lt|en)/products/[a-z0-9][a-z0-9-]{0,119}")
CONTENT_PATH = re.compile(r"/(?:lt|en)/pages/[a-z0-9][a-z0-9-]{0,119}")
PAGE_PATH = re.compile(r"/(?:lt|en)(?:/(?:products|search|cart|checkout))?")
API_PATH = re.compile(r"/api/(?:cart|catalog|checkout|payment|search)(?=/|$)")
CHECKOUT_REF = re.compile(r"checkout1_[A-Za-z0-9_-]{20,100}")
EVENT_CODE = re.compile(r"[A-Za-z][A-Za-z0-9_.-]{0,100}")
DOMAIN = re.compile(r"(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]*")
CHECKOUT_EVENTS = (
    "commerce.cart.",
    "commerce.checkout.",
    "commerce.payment.",
)

COLUMNS = {
    "event_id": "VARCHAR", "day": "DATE",
    "kind": "VARCHAR", "route": "VARCHAR", "page_view": "BOOLEAN",
    "status": "USMALLINT", "duration_ms": "DOUBLE", "source": "VARCHAR",
    "event": "VARCHAR", "step": "VARCHAR", "outcome": "VARCHAR",
    "checkout": "VARCHAR", "delivery": "VARCHAR",
}
COLUMN_TYPES = ", ".join(f"{column} {datatype}" for column, datatype in COLUMNS.items())


def read_projection(columns):
    schema = ", ".join(f"{column}: '{datatype}'" for column, datatype in columns.items())
    return "read_ndjson(?, columns = {" + schema + "})"


def default_database():
    if sys.platform == "darwin":
        folder = Path.home() / "Library" / "Application Support" / "TerraHorse"
    else:
        folder = Path.home() / ".local" / "share" / "terrahorse"
    return folder / "storefront-logs.duckdb"


def date_bounds(first, last):
    """Use inclusive Vilnius dates and inclusive CloudWatch epoch milliseconds."""
    start = datetime.combine(first, time.min, TIMEZONE)
    end = datetime.combine(last + timedelta(days=1), time.min, TIMEZONE)
    return int(start.timestamp() * 1000), int(end.timestamp() * 1000) - 1


def cloudwatch_events(environment, first, last, *, use_vault=True):
    start, end = date_bounds(first, last)
    aws = ["aws-vault", "exec", "lapkritinis-admin", "--", "aws"] if use_vault else ["aws"]
    command = aws + [
        "logs", "filter-log-events",
        "--region", "eu-north-1", "--log-group-identifier", LOG_GROUP_ARN.format(environment=environment),
        "--start-time", str(start), "--end-time", str(end), "--max-items", "5000",
        "--output", "json", "--no-cli-pager",
    ]
    token = None
    seen_tokens = set()
    while True:
        args = command + (["--starting-token", token] if token else [])
        page = json.loads(subprocess.check_output(args))
        yield from page.get("events", [])
        token = page.get("NextToken")
        if not token:
            return
        if token in seen_tokens:
            raise RuntimeError("CloudWatch pagination repeated a token")
        seen_tokens.add(token)


def mapping(value):
    return value if isinstance(value, dict) else {}


def safe_code(value):
    return value if isinstance(value, str) and EVENT_CODE.fullmatch(value) else None


def referral_source(value):
    if not isinstance(value, str):
        return "Unknown (no referrer)"
    try:
        url = urlsplit(value)
        host = (url.hostname or "").rstrip(".")
    except ValueError:
        return "Unknown (no referrer)"
    if url.scheme not in ("https", "http") or not DOMAIN.fullmatch(host):
        return "Unknown (no referrer)"
    for site in ("terrahorse.lt", "terrahorse.eu"):
        if host == site or host.endswith("." + site):
            return "TerraHorse"
    if host == "montonio.com" or host.endswith(".montonio.com"):
        return "Payment provider"
    return host.removeprefix("www.")


def access_row(record):
    http = mapping(record.get("http"))
    request = mapping(http.get("request"))
    status = mapping(http.get("response")).get("statusCode")
    duration = mapping(record.get("event")).get("durationMs")
    if (
        request.get("transport") != "tcp"
        or type(status) is not int or not 100 <= status <= 599
        or type(duration) not in (int, float) or not math.isfinite(duration) or duration < 0
    ):
        return None

    raw_path = mapping(record.get("url")).get("path")
    path = (raw_path.rstrip("/") or "/") if isinstance(raw_path, str) else ""
    product = PRODUCT_PATH.fullmatch(path)
    content = CONTENT_PATH.fullmatch(path)
    page = PAGE_PATH.fullmatch(path) or product or content or path == "/"
    page_view = bool(page and request.get("method") == "GET" and 200 <= status < 300)
    # Product slugs are only shown when the route actually served a page.
    if product:
        route = path if page_view else path[:path.rfind("/")] + "/:slug"
    elif content:
        route = path[:path.rfind("/")] + "/:slug"
    elif page:
        route = path
    elif api := API_PATH.match(path):
        route = api.group()
    else:
        route = "/api/other" if path.startswith("/api/") else "(other)"

    source = None
    if page_view and path not in ("/lt/cart", "/lt/checkout", "/en/cart", "/en/checkout"):
        source = referral_source(request.get("referrer"))
    return {
        "kind": "access", "route": route, "page_view": page_view,
        "status": status, "duration_ms": duration, "source": source,
    }


def project_event(event, checkout_key, *, syncing=False):
    try:
        record = mapping(json.loads(event.get("message", "")))
    except (ValueError, TypeError):
        return None
    kind = record.get("logType")
    if kind == "access":
        row = access_row(record)
        if syncing:
            correlation = mapping(record.get("correlation"))
            fields = journeys.trace_fields(checkout_key, record, correlation, {})
            if row and row["page_view"] and fields["journey"]:
                path = mapping(record.get("url")).get("path").rstrip("/") or "/"
                request = mapping(mapping(record.get("http")).get("request"))
                fields["page_route"] = path
                fields["page_source"] = referral_source(request.get("referrer"))
            # Nitro SSR can make the request that anchors a commerce action.
            # Keep its correlation in staging without counting it as traffic.
            return {**(row or {}), **fields}
        return row

    code = safe_code(record.get("event"))
    if kind == "operational" and code and record.get("level") in ("warn", "error"):
        return {"kind": kind, "event": code, "outcome": record["level"]}
    if kind != "commerce" or not code or not code.startswith(CHECKOUT_EVENTS):
        return None

    ref = record.get("checkoutRef")
    checkout = None
    if isinstance(ref, str) and CHECKOUT_REF.fullmatch(ref):
        checkout = hmac.digest(checkout_key, ref.encode("ascii"), "sha256").hex()
    delivery = record.get("deliveryFlow")
    row = {
        "kind": kind, "event": code, "step": safe_code(record.get("step")),
        "outcome": safe_code(record.get("outcome")), "checkout": checkout,
        "delivery": delivery if delivery in ("parcel_locker", "courier") else None,
    }
    if syncing and checkout:
        row.update(journeys.trace_fields(checkout_key, record, record, row))
    return row


def collect_report(db, environment, first, last, fetched):
    requests, page_views, server_errors, checkout_views, paid = db.execute("""
        SELECT count(*) FILTER (WHERE kind = 'access'),
               count(*) FILTER (WHERE page_view),
               count(*) FILTER (WHERE status >= 500),
               count(*) FILTER (WHERE page_view AND route IN ('/lt/checkout', '/en/checkout')),
               count(DISTINCT checkout) FILTER (
                   WHERE starts_with(event, 'commerce.payment.') AND outcome = 'paid')
        FROM logs
    """).fetchone()
    span = (last - first).days
    bucket = "month" if span >= 180 else "week" if span >= 45 else "day"
    traffic = db.execute("""
        SELECT date_trunc(?, day)::DATE::VARCHAR AS period, count(*) AS requests,
               count(*) FILTER (WHERE status >= 500) AS errors
        FROM logs
        WHERE kind = 'access' AND day IS NOT NULL
        GROUP BY period
        ORDER BY period
    """, [bucket]).fetchall()
    sections = {}

    def table(key, heading, headers, query):
        sections[key] = {"heading": heading, "columns": headers, "rows": db.execute(query).fetchall()}

    table("sources", "Traffic sources", ("Referrer host", "Page requests", "Share (%)"), """
        SELECT source, count(*) AS requests,
               round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS share
        FROM logs
        WHERE source IS NOT NULL
        GROUP BY source
        ORDER BY requests DESC, source
        LIMIT 20
    """)
    table("slow", "Slow pages", ("Page", "Successful GETs", "Median (ms)", "P95 (ms)"), """
        SELECT route, count(*) AS requests,
               round(median(duration_ms), 1), round(quantile_cont(duration_ms, 0.95), 1) AS p95
        FROM logs
        WHERE page_view
        GROUP BY route
        ORDER BY p95 DESC, requests DESC, route
        LIMIT 15
    """)
    table("http", "HTTP errors", ("Status", "Route", "Requests"), """
        SELECT status, route, count(*) AS requests
        FROM logs
        WHERE status >= 400
        GROUP BY status, route
        ORDER BY (status >= 500) DESC, requests DESC, status, route
        LIMIT 20
    """)
    table("operational", "Application warnings and errors", ("Level", "Event", "Events"), """
        SELECT outcome, event, count(*) AS events
        FROM logs WHERE kind = 'operational'
        GROUP BY outcome, event
        ORDER BY (outcome = 'error') DESC, events DESC, event
        LIMIT 20
    """)
    table("checkout", "Checkout events", ("Event", "Step", "Outcome", "Events", "Distinct checkouts"), """
        SELECT event, step, outcome, count(*) AS events, count(DISTINCT checkout)
        FROM logs WHERE kind = 'commerce'
        GROUP BY event, step, outcome
        ORDER BY events DESC, event, step, outcome
    """)
    table("milestones", "Checkout milestones", ("Observed", "Contact", "Shipping", "Payment started",
                                      "Authorized", "Paid", "Failed or cancelled",
                                      "Events missing a checkout reference"), """
        SELECT
            count(DISTINCT checkout),
            count(DISTINCT checkout) FILTER (
                WHERE event = 'commerce.checkout.identity_linked' OR step = 'identity'),
            count(DISTINCT checkout) FILTER (
                WHERE event = 'commerce.checkout.shipping_selected' OR step = 'shipping'),
            count(DISTINCT checkout) FILTER (WHERE event = 'commerce.payment.initialization_started'),
            count(DISTINCT checkout) FILTER (WHERE outcome = 'authorized'),
            count(DISTINCT checkout) FILTER (WHERE outcome = 'paid'),
            count(DISTINCT checkout) FILTER (WHERE outcome IN ('failed', 'cancelled', 'rejected')
                                              AND starts_with(event, 'commerce.payment.')),
            count(*) FILTER (WHERE checkout IS NULL)
        FROM logs
        WHERE starts_with(event, 'commerce.checkout.') OR starts_with(event, 'commerce.payment.')
        HAVING count(*) > 0
    """)
    table("delivery", "Delivery choices", ("Delivery", "Distinct checkouts"), """
        SELECT delivery, count(DISTINCT checkout) AS checkouts
        FROM logs
        WHERE event = 'commerce.checkout.shipping_selected'
            AND delivery IS NOT NULL AND checkout IS NOT NULL
        GROUP BY delivery
        ORDER BY checkouts DESC, delivery
    """)

    return {
        "environment": environment, "first": first.isoformat(), "last": last.isoformat(),
        "fetched": fetched, "summary": {
            "requests": requests, "page_views": page_views, "server_errors": server_errors,
            "checkout_views": checkout_views, "paid": paid,
        },
        "bucket": bucket, "traffic": traffic, "sections": sections,
    }


def print_report(report):
    print(f"# TerraHorse storefront logs ({report['environment']})\n")
    print(f"{report['first']} to {report['last']}, inclusive, Europe/Vilnius. "
          f"CloudWatch records read: {report['fetched']:,}.")
    if not report["fetched"]:
        print("\nNo storefront logs were returned for this date range.")
        return
    summary = report["summary"]
    print(f"\nInbound HTTP requests: {summary['requests']:,}. "
          f"Successful checkout page requests: {summary['checkout_views']:,}.")
    print("Traffic counts include automated and test requests. Checkout milestones count distinct "
          "checkouts with the corresponding event in this date range.")
    for section in report["sections"].values():
        print(f"\n## {section['heading']}\n")
        if not section["rows"]:
            print("No matching records.")
            continue
        print("| " + " | ".join(section["columns"]) + " |")
        print("| " + " | ".join("---" for _ in section["columns"]) + " |")
        for row in section["rows"]:
            print("| " + " | ".join("—" if field is None else str(field) for field in row) + " |")


def write_projection(events, path, checkout_key, *, syncing=False):
    fetched = 0
    with path.open("w", encoding="utf-8") as output:
        for event in events:
            fetched += 1
            row = project_event(event, checkout_key, syncing=syncing) or {}
            timestamp = event.get("timestamp")
            event_id = event.get("eventId")
            if type(timestamp) is int and 0 <= timestamp < 253402214400000:
                row["day"] = datetime.fromtimestamp(timestamp / 1000, TIMEZONE).date().isoformat()
                if syncing:
                    row["timestamp_ms"] = timestamp
            if isinstance(event_id, str) and event_id:
                row["event_id"] = event_id
            if syncing and ("event_id" not in row or "day" not in row):
                raise ValueError("CloudWatch event is missing its ID or timestamp")
            print(json.dumps(row), file=output)
    return fetched


def analyze(duckdb, events, environment, first, last):
    with tempfile.TemporaryDirectory(prefix="terrahorse-logs-") as directory:
        folder = Path(directory)
        projection = folder / "logs.ndjson"
        fetched = write_projection(events, projection, secrets.token_bytes(32))
        with duckdb.connect(config={"temp_directory": str(folder / "spill")}) as db:
            db.execute(f"CREATE TABLE logs AS SELECT * FROM {read_projection(COLUMNS)}", [str(projection)])
            return collect_report(db, environment, first, last, fetched)


class LocalReports:
    def __init__(self, duckdb, database, fetch_events=cloudwatch_events):
        self.duckdb = duckdb
        self.database = database
        self.fetch_events = fetch_events
        database.parent.mkdir(parents=True, exist_ok=True)
        with duckdb.connect(str(database)) as db:
            db.execute(f"""
                CREATE TABLE IF NOT EXISTS cached_logs (
                    environment VARCHAR, {COLUMN_TYPES}, PRIMARY KEY (environment, event_id)
                )
            """)
            db.execute("""
                CREATE TABLE IF NOT EXISTS syncs (
                    environment VARCHAR, first_day DATE, last_day DATE, completed_at TIMESTAMPTZ
                )
            """)
            db.execute("CREATE TABLE IF NOT EXISTS checkout_keys (key BLOB)")
            if db.execute("SELECT count(*) FROM checkout_keys").fetchone()[0] == 0:
                db.execute("INSERT INTO checkout_keys VALUES (?)", [secrets.token_bytes(32)])
            journeys.init(db)

    def journey(self, environment, first, last, checkout):
        start, end = date_bounds(first, last)
        with self.duckdb.connect(str(self.database)) as db:
            return {"timeline": journeys.timeline(db, environment, start, end, checkout)}

    def load(self, environment, first, last, *, sync=False):
        with tempfile.TemporaryDirectory(prefix="terrahorse-cache-") as directory:
            folder = Path(directory)
            with self.duckdb.connect(str(self.database), config={"temp_directory": str(folder / "spill")}) as db:
                if sync:
                    projection = folder / "logs.ndjson"
                    key = db.execute("SELECT key FROM checkout_keys").fetchone()[0]
                    events = self.fetch_events(environment, first, last)
                    write_projection(events, projection, key, syncing=True)
                    db.execute(f"""
                        CREATE TEMP TABLE staged_logs AS SELECT *
                        FROM {read_projection(COLUMNS | journeys.FIELDS)}
                    """, [str(projection)])
                    db.execute("BEGIN")
                    try:
                        db.execute(f"""
                            INSERT INTO cached_logs
                            SELECT ?, {", ".join(COLUMNS)} FROM staged_logs
                            ON CONFLICT DO NOTHING
                        """, [environment])
                        journeys.cache_trace(db, environment)
                        db.execute("INSERT INTO syncs VALUES (?, ?, ?, current_timestamp)",
                                   [environment, first, last])
                        db.execute("COMMIT")
                    except BaseException:
                        db.execute("ROLLBACK")
                        raise

                db.execute("SET VARIABLE report_environment = ?", [environment])
                db.execute("SET VARIABLE report_first = ?", [first])
                db.execute("SET VARIABLE report_last = ?", [last])
                db.execute("""
                    CREATE TEMP VIEW logs AS SELECT * FROM cached_logs
                    WHERE environment = getvariable('report_environment')
                        AND day BETWEEN getvariable('report_first') AND getvariable('report_last')
                """)
                fetched = db.execute("SELECT count(*) FROM logs").fetchone()[0]
                result = collect_report(db, environment, first, last, fetched)
                last_sync = db.execute("""
                    SELECT strftime(timezone('UTC', max(completed_at)), '%Y-%m-%dT%H:%M:%SZ') FROM syncs
                    WHERE environment = ? AND first_day <= ? AND last_day >= ?
                """, [environment, last, first]).fetchone()[0]
                result["last_sync"] = last_sync
                result["journeys"] = journeys.choices(db, environment, *date_bounds(first, last))
                return result


def valid_range(first, last):
    return first and last and date(1970, 1, 2) <= first <= last < date.max


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--environment", choices=("dev", "prod"), default="dev")
    parser.add_argument("--from", dest="first", type=date.fromisoformat, metavar="YYYY-MM-DD")
    parser.add_argument("--to", dest="last", type=date.fromisoformat, metavar="YYYY-MM-DD")
    parser.add_argument("--web", action="store_true", help="Serve the analyzer as a local web dashboard")
    parser.add_argument("--container", action="store_true", help="Use Docker dashboard networking and AWS authentication")
    parser.add_argument("--port", type=int, default=8765, help="Local dashboard port (default 8765)")
    parser.add_argument("--database", type=Path, default=default_database(), help="Local DuckDB cache path")
    args = parser.parse_args()
    if args.container and not args.web:
        parser.error("--container requires --web.")
    if not args.web and not valid_range(args.first, args.last):
        parser.error("Provide --from and --to in ascending order after 1970-01-01.")
    if not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535.")

    try:
        import duckdb
    except ImportError:
        parser.exit(1, "Install the DuckDB Python package in a virtual environment first.\n")

    def load_report(environment, first, last):
        return analyze(duckdb, cloudwatch_events(environment, first, last), environment, first, last)

    try:
        if args.web:
            from storefront_log_dashboard import serve

            os.umask(0o077)
            fetch_events = partial(cloudwatch_events, use_vault=not args.container)
            cache = LocalReports(duckdb, args.database.expanduser(), fetch_events)
            serve(args.port, cache.load, cache.journey, valid_range, container=args.container)
        else:
            print_report(load_report(args.environment, args.first, args.last))
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError, duckdb.Error) as error:
        # Keep raw log messages and CLI pagination tokens out of diagnostics.
        print(f"Analysis failed ({type(error).__name__}). No complete report was produced.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
