"""Regression checks for the local storefront log report."""

import contextlib
from datetime import date
import io
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import duckdb


analyzer = runpy.run_path(str(Path(__file__).with_name("analyze-storefront-logs.py")))
DAY = date(2026, 12, 11)
CHECKOUT = "checkout1_" + "abcdefgh" * 4
PRIVATE = "private.customer@example.invalid"


def event(record):
    return {"message": json.dumps(record)}


def access(path, referrer, status=200, transport="tcp"):
    return event({
        "logType": "access",
        "url": {"path": path},
        "event": {"durationMs": 48},
        "http": {
            "request": {"method": "GET", "transport": transport, "referrer": referrer},
            "response": {"statusCode": status},
        },
        "userAgent": {"original": PRIVATE},
        "correlation": {"journeyRef": PRIVATE},
    })


def commerce(name, outcome, **fields):
    return event({
        "logType": "commerce", "event": f"commerce.{name}", "outcome": outcome,
        "checkoutRef": CHECKOUT, "customerHint": PRIVATE, **fields,
    })


class StorefrontLogsTest(unittest.TestCase):
    def test_inclusive_dates_respect_vilnius_dst(self):
        spring_forward = date(2026, 3, 29)
        start, end = analyzer["date_bounds"](spring_forward, spring_forward)
        self.assertEqual(end - start + 1, 23 * 60 * 60 * 1000)

    def test_follows_cli_tokens_even_on_empty_pages(self):
        sample = {"message": "{}"}
        pages = [json.dumps({"events": [], "NextToken": "resume"}), json.dumps({"events": [sample]})]
        with patch.object(subprocess, "check_output", side_effect=pages) as run:
            self.assertEqual(list(analyzer["cloudwatch_events"]("prod", DAY, DAY)), [sample])
        first, second = (call.args[0] for call in run.call_args_list)
        self.assertEqual(first[:5], ["aws-vault", "exec", "lapkritinis-admin", "--", "aws"])
        self.assertIn("arn:aws:logs:eu-north-1:462432303731:log-group:/terrahorse/prod/storefront", first)
        self.assertEqual(second, first + ["--starting-token", "resume"])

    def test_projects_only_safe_fields(self):
        referrer = f"https://www.google.lt/search?q={PRIVATE}"
        document = access("/lt/products/hoof-stuff", referrer)
        row = analyzer["project_event"](document, {})
        self.assertEqual(row, {
            "kind": "access", "route": "/lt/products/hoof-stuff", "page_view": True,
            "status": 200, "duration_ms": 48, "source": "google.lt",
        })
        failed = analyzer["project_event"](access("/lt/products/sensitive-slug", referrer, status=500), {})
        self.assertEqual(failed["route"], "/lt/products/:slug")
        self.assertIsNone(failed["source"])
        self.assertIsNone(analyzer["project_event"](access("/lt", referrer, transport="nitro-local-fetch"), {}))
        self.assertEqual(analyzer["referral_source"]("https://sandbox-paymentsv2.montonio.com/return"), "Payment provider")
        self.assertEqual(analyzer["referral_source"]("https://dev.terrahorse.lt/lt"), "TerraHorse")

    def test_report_counts_checkout_progress_and_delivery(self):
        records = [
            access("/lt", "https://www.google.lt/"),
            access("/lt/checkout", None),
            access("/api/checkout/lt", None, status=503),
            commerce("checkout.step_completed", "succeeded", step="identity"),
            commerce("checkout.shipping_selected", "succeeded", deliveryFlow="parcel_locker"),
            commerce("payment.initialization_started", "started"),
            commerce("payment.result", "paid"),
            commerce("payment.result", "paid"),
            {"message": "unstructured startup log"},
        ]
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            analyzer["print_report"](analyzer["analyze"](duckdb, iter(records), "dev", DAY, DAY))
        report = output.getvalue()
        self.assertIn("CloudWatch records read: 9.", report)
        self.assertIn("Successful checkout page requests: 1.", report)
        self.assertIn("| google.lt | 1 | 100.0 |", report)
        self.assertIn("| 503 | /api/checkout | 1 |", report)
        self.assertIn("| commerce.payment.result | — | paid | 2 | 1 |", report)
        self.assertIn("| 1 | 1 | 1 | 1 | 0 | 1 | 0 | 0 |", report)
        self.assertIn("| parcel_locker | 1 |", report)
        self.assertNotIn(PRIVATE, report)
        self.assertNotIn(CHECKOUT, report)

    def test_dashboard_sync_is_idempotent_and_reports_are_local(self):
        cache_type = analyzer["LocalReports"]
        cloudwatch = cache_type.load.__globals__
        start, _ = analyzer["date_bounds"](DAY, DAY)
        entry = access("/lt", "https://www.google.lt/")
        entry.update(timestamp=start, eventId="evt-1")
        paid = commerce("payment.result", "paid")
        paid.update(timestamp=start + 1, eventId="evt-2")
        with tempfile.TemporaryDirectory() as folder:
            database = Path(folder) / "storefront.duckdb"
            cache = cache_type(duckdb, database)
            with patch.dict(cloudwatch, {"cloudwatch_events": lambda *_: iter([entry, paid])}):
                self.assertEqual(cache.load("dev", DAY, DAY, sync=True)["fetched"], 2)
                self.assertEqual(cache.load("dev", DAY, DAY, sync=True)["fetched"], 2)

            def fail_if_called(*_):
                raise AssertionError("A local report must not read CloudWatch.")

            with patch.dict(cloudwatch, {"cloudwatch_events": fail_if_called}):
                cache = cache_type(duckdb, database)
                result = cache.load("dev", DAY, DAY)
                self.assertEqual(result["fetched"], 2)
                self.assertEqual(result["summary"]["paid"], 1)
                self.assertEqual(result["traffic"], [(DAY.isoformat(), 1, 0)])
                self.assertTrue(result["last_sync"])
                self.assertEqual(cache.load("prod", DAY, DAY)["fetched"], 0)

            def interrupted(*_):
                yield {**entry, "eventId": "evt-not-committed"}
                raise RuntimeError("interrupted sync")

            with patch.dict(cloudwatch, {"cloudwatch_events": interrupted}):
                with self.assertRaises(RuntimeError):
                    cache.load("dev", DAY, DAY, sync=True)
                self.assertEqual(cache.load("dev", DAY, DAY)["fetched"], 2)

    def test_empty_log_group_is_reported(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            analyzer["print_report"](analyzer["analyze"](duckdb, iter(()), "prod", DAY, DAY))
        self.assertIn("No storefront logs were returned", output.getvalue())

    def test_journey_requires_matching_access_and_isolates_checkouts_and_environments(self):
        journey = "journey1_" + "a" * 43
        second = "checkout1_" + "b" * 43
        unmatched = "checkout1_" + "c" * 43
        start, _ = analyzer["date_bounds"](DAY, DAY)
        next_day = date(2026, 12, 12)
        later, _ = analyzer["date_bounds"](next_day, next_day)

        def page(offset, path, referrer, request="page", ref=journey, transport="tcp"):
            record = json.loads(access(path, referrer, transport=transport)["message"])
            record["correlation"] = {"journeyRef": ref, "requestId": request}
            return {**event(record), "timestamp": start + offset, "eventId": f"page-{offset}"}

        def action(offset, checkout, request, name, **fields):
            return {
                **commerce(name, "succeeded", checkoutRef=checkout, journeyRef=journey, requestId=request, **fields),
                "timestamp": start + offset,
                "eventId": f"action-{offset}",
            }

        records = [
            page(10, "/lt/pages/about", f"https://www.google.lt/?q={PRIVATE}"),
            page(20, "/lt/products/no-link", None, ref="journey1_" + "d" * 43),
            action(30, CHECKOUT, "cart-add", "cart.line_added", productName="Hoof balm", resultingQuantity=2),
            page(31, "/api/cart/lt", None, "cart-add", transport="nitro-local-fetch"),
            page(40, "/lt/products/second", None),
            action(50, second, "cart-update", "cart.line_updated", resultingQuantity=1),
            page(51, "/api/cart/lt", None, "cart-update"),
            action(60, unmatched, "no-matching-access", "cart.line_removed", resultingQuantity=0),
            page(70, "/lt/products/after-cart", None),
            {**commerce("payment.result", "paid"), "timestamp": later + 1, "eventId": "payment-1"},
        ]
        cache_type = analyzer["LocalReports"]
        with tempfile.TemporaryDirectory() as folder:
            database = Path(folder) / "storefront.duckdb"
            cache = cache_type(duckdb, database)
            with patch.dict(cache_type.load.__globals__, {"cloudwatch_events": lambda *_: iter(records)}):
                cache.load("dev", DAY, next_day, sync=True)
                cache.load("dev", DAY, next_day, sync=True)
            result = cache.load("dev", DAY, DAY)
            self.assertEqual(result["summary"]["requests"], 5)
            keys = {timestamp - start: key for key, timestamp, _ in result["journeys"]}
            first = cache.journey("dev", DAY, next_day, keys[30])["timeline"]
            self.assertEqual([row["timestamp_ms"] for row in first], [start + 10, start + 30, later + 1])
            self.assertEqual((first[0]["route"], first[0]["source"]), ("/lt/pages/about", "google.lt"))
            self.assertEqual((first[1]["product"], first[1]["quantity"]), ("Hoof balm", 2))
            second_timeline = cache.journey("dev", DAY, DAY, keys[50])["timeline"]
            self.assertEqual([row["route"] for row in second_timeline], ["/lt/products/second", None])
            self.assertEqual([row["route"] for row in cache.journey("dev", DAY, DAY, keys[60])["timeline"]], [None])
            self.assertEqual(cache.journey("prod", DAY, DAY, keys[30])["timeline"], [])
            self.assertEqual(len(cache.journey("dev", next_day, next_day, keys[30])["timeline"]), 1)
            with duckdb.connect(str(database)) as db:
                cached = db.execute("SELECT * FROM checkout_pages").fetchall()
                self.assertEqual(len(cached), 2)
                for raw in (PRIVATE, journey, CHECKOUT, "no-link", "after-cart"):
                    self.assertNotIn(raw, repr(cached) + repr(first))


if __name__ == "__main__":
    unittest.main()
