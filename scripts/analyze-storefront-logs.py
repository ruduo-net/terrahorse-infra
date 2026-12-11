#!/usr/bin/env python3
"""Read TerraHorse CloudWatch logs and produce an aggregate Markdown report."""

import argparse
from datetime import date, datetime, time, timedelta
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo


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


def date_bounds(first, last):
    """Use inclusive Vilnius dates and inclusive CloudWatch epoch milliseconds."""
    start = datetime.combine(first, time.min, TIMEZONE)
    end = datetime.combine(last + timedelta(days=1), time.min, TIMEZONE)
    return int(start.timestamp() * 1000), int(end.timestamp() * 1000) - 1


def cloudwatch_events(environment, first, last):
    start, end = date_bounds(first, last)
    command = [
        "aws-vault", "exec", "lapkritinis-admin", "--", "aws", "logs", "filter-log-events",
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


def project_event(event, checkouts):
    try:
        record = mapping(json.loads(event.get("message", "")))
    except (ValueError, TypeError):
        return None
    kind = record.get("logType")
    if kind == "access":
        return access_row(record)

    code = safe_code(record.get("event"))
    if kind == "operational" and code and record.get("level") in ("warn", "error"):
        return {"kind": kind, "event": code, "outcome": record["level"]}
    if kind != "commerce" or not code or not code.startswith(CHECKOUT_EVENTS):
        return None

    ref = record.get("checkoutRef")
    checkout = None
    if isinstance(ref, str) and CHECKOUT_REF.fullmatch(ref):
        checkout = checkouts.setdefault(ref, len(checkouts) + 1)
    delivery = record.get("deliveryFlow")
    return {
        "kind": kind, "event": code, "step": safe_code(record.get("step")),
        "outcome": safe_code(record.get("outcome")), "checkout": checkout,
        "delivery": delivery if delivery in ("parcel_locker", "courier") else None,
    }


def table(db, heading, headers, query):
    print(f"\n## {heading}\n")
    rows = db.execute(query).fetchall()
    if not rows:
        print("No matching records.")
        return
    print("| " + " | ".join(headers) + " |")
    print("| " + " | ".join("---" for _ in headers) + " |")
    for row in rows:
        print("| " + " | ".join("—" if field is None else str(field) for field in row) + " |")


def report(db, environment, first, last, fetched):
    print(f"# TerraHorse storefront logs ({environment})\n")
    print(f"{first} to {last}, inclusive, Europe/Vilnius. CloudWatch records read: {fetched:,}.")
    if not fetched:
        print("\nNo storefront logs were returned for this date range.")
        return
    requests, checkout_views = db.execute("""
        SELECT count(*) FILTER (WHERE kind = 'access'),
               count(*) FILTER (WHERE page_view AND route IN ('/lt/checkout', '/en/checkout'))
        FROM logs
    """).fetchone()
    print(f"\nInbound HTTP requests: {requests:,}. Successful checkout page requests: {checkout_views:,}.")
    print("Traffic counts include automated and test requests. Checkout milestones count distinct "
          "checkouts with the corresponding event in this date range.")

    table(db, "Traffic sources", ("Referrer host", "Page requests", "Share (%)"), """
        SELECT source, count(*) AS requests,
               round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS share
        FROM logs
        WHERE source IS NOT NULL
        GROUP BY source
        ORDER BY requests DESC, source
        LIMIT 20
    """)
    table(db, "Slow pages", ("Page", "Successful GETs", "Median (ms)", "P95 (ms)"), """
        SELECT route, count(*) AS requests,
               round(median(duration_ms), 1), round(quantile_cont(duration_ms, 0.95), 1) AS p95
        FROM logs
        WHERE page_view
        GROUP BY route
        ORDER BY p95 DESC, requests DESC, route
        LIMIT 15
    """)
    table(db, "HTTP errors", ("Status", "Route", "Requests"), """
        SELECT status, route, count(*) AS requests
        FROM logs
        WHERE status >= 400
        GROUP BY status, route
        ORDER BY (status >= 500) DESC, requests DESC, status, route
        LIMIT 20
    """)
    table(db, "Application warnings and errors", ("Level", "Event", "Events"), """
        SELECT outcome, event, count(*) AS events
        FROM logs WHERE kind = 'operational'
        GROUP BY outcome, event
        ORDER BY (outcome = 'error') DESC, events DESC, event
        LIMIT 20
    """)
    table(db, "Checkout events", ("Event", "Step", "Outcome", "Events", "Distinct checkouts"), """
        SELECT event, step, outcome, count(*) AS events, count(DISTINCT checkout)
        FROM logs WHERE kind = 'commerce'
        GROUP BY event, step, outcome
        ORDER BY events DESC, event, step, outcome
    """)
    table(db, "Checkout milestones", ("Observed", "Contact", "Shipping", "Payment started",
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
    table(db, "Delivery choices", ("Delivery", "Distinct checkouts"), """
        SELECT delivery, count(DISTINCT checkout) AS checkouts
        FROM logs
        WHERE event = 'commerce.checkout.shipping_selected'
            AND delivery IS NOT NULL AND checkout IS NOT NULL
        GROUP BY delivery
        ORDER BY checkouts DESC, delivery
    """)


def analyze(duckdb, events, environment, first, last):
    with tempfile.TemporaryDirectory(prefix="terrahorse-logs-") as directory:
        folder = Path(directory)
        projection = folder / "logs.ndjson"
        fetched = 0
        checkouts = {}
        with projection.open("w", encoding="utf-8") as output:
            for event in events:
                fetched += 1
                if row := project_event(event, checkouts):
                    print(json.dumps(row), file=output)

        with duckdb.connect(config={"temp_directory": str(folder / "spill")}) as db:
            db.execute("""
                CREATE TABLE logs AS SELECT * FROM read_ndjson(?, columns = {
                    kind: 'VARCHAR', route: 'VARCHAR', page_view: 'BOOLEAN',
                    status: 'USMALLINT', duration_ms: 'DOUBLE', source: 'VARCHAR',
                    event: 'VARCHAR', step: 'VARCHAR', outcome: 'VARCHAR', checkout: 'BIGINT',
                    delivery: 'VARCHAR'
                })
            """, [str(projection)])
            report(db, environment, first, last, fetched)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--environment", choices=("dev", "prod"), default="dev")
    parser.add_argument("--from", dest="first", type=date.fromisoformat, required=True, metavar="YYYY-MM-DD")
    parser.add_argument("--to", dest="last", type=date.fromisoformat, required=True, metavar="YYYY-MM-DD")
    args = parser.parse_args()
    if args.first > args.last or args.first < date(1970, 1, 2) or args.last == date.max:
        parser.error("Choose an ordered date range after 1970-01-01.")

    try:
        import duckdb
    except ImportError:
        parser.exit(1, "Install the DuckDB Python package in a virtual environment first.\n")

    try:
        analyze(duckdb, cloudwatch_events(args.environment, args.first, args.last),
                args.environment, args.first, args.last)
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError, duckdb.Error) as error:
        # Keep raw log messages and CLI pagination tokens out of diagnostics.
        print(f"Analysis failed ({type(error).__name__}). No complete report was produced.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
