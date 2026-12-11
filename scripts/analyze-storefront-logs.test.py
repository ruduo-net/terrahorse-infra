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


if __name__ == "__main__":
    unittest.main()
