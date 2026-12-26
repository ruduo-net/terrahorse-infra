"""Run the host renderer against a changing Parameter Store fixture, without AWS or root."""

import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONFIG = dict.fromkeys("""
    NUXT_PUBLIC_SITE_URL NUXT_PUBLIC_I18N_BASE_URL SALEOR_STOCK_AVAILABILITY_MODE
    SALEOR_STOCK_COUNTRY_CODE SALEOR_PAYMENT_GATEWAY_ID SALEOR_PAYMENT_APP_ID
    PAYMENT_CALLBACK_ORIGIN
    SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID SALEOR_VENIPAK_COURIER_METHOD_ID
    DEFAULT_FROM_EMAIL EMAIL_FROM_NAME LOG_LEVEL NUXT_PUBLIC_SALEOR_API_URL
    SALEOR_DASHBOARD_URL SALEOR_PUBLIC_URL SALEOR_DASHBOARD_API_URL
    SALEOR_ALLOWED_HOSTS SALEOR_ALLOWED_CLIENT_HOSTS SHIPMENT_OPERATOR_PUBLIC_URL
    NUXT_PUBLIC_PRODUCT_EDITOR_URL NUXT_PUBLIC_PRODUCT_EDITOR_STOREFRONT_URL
    OPENAI_PRODUCT_EDITOR_MODEL EDITOR_GITHUB_REPOSITORY EDITOR_CODEX_LOGIN
""".split(), "fixture")
for key in ("SALEOR_API_URL", "SALEOR_EDITOR_API_URL", "SALEOR_OPERATOR_API_URL"):
    CONFIG[key] = "https://api:8443/graphql/"

SANDBOX = {
    "MONTONIO_MODE": "sandbox",
    "MONTONIO_PAYMENTS_API_URL": "https://sandbox-stargate.montonio.com/api",
    "MONTONIO_SHIPPING_API_URL": "https://sandbox-shipping.montonio.com",
}
LIVE = {
    "MONTONIO_MODE": "production",
    "MONTONIO_PAYMENTS_API_URL": "https://stargate.montonio.com/api",
    "MONTONIO_SHIPPING_API_URL": "https://shipping.montonio.com",
}
CONFIG.update(SANDBOX)

AWS = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path

args = sys.argv[1:]
with open("calls", "a") as log:
    print(*args, file=log)
if args[:2] == ["sts", "get-caller-identity"]:
    print("role/i-123")
elif args[:2] == ["ssm", "get-parameter"]:
    assert args[args.index("--name") + 1] == "/shop/config"
    count = Path("calls").read_text().count("ssm get-parameter ")
    config = json.loads(Path("config").read_text())
    config["SALEOR_CHANNEL"] = f"shop-{count}"
    print(json.dumps(config))
elif args[:2] == ["ssm", "get-parameters"]:
    assert "--with-decryption" in args
    names = [name for name in args if name.startswith("/shop/")]
    missing = [name for name in names if name == os.environ.get("MISSING")]
    parameters = [{"Name": name, "Value": "private-fixture-" + name}
                  for name in names if name not in missing and name != os.environ.get("OMIT")]
    print(json.dumps({"Parameters": parameters, "InvalidParameters": missing}))
else:
    sys.exit(1)
'''


class RenderKamalEnvTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.runtime = self.root / "kamal"
        self.runtime.mkdir()
        self.web = self.root / "storefront/web.env"
        self.web.parent.mkdir()
        self.settings = {
            "region": "test", "parameter_prefix": "/shop", "role_prefix": "role/",
            "env_file": str(self.web), "endpoints": {"SALEOR_API_URL": CONFIG["SALEOR_API_URL"], **SANDBOX},
            "extra_env_keys": ["NUXT_PUBLIC_PRODUCT_EDITOR_URL", "SALEOR_DASHBOARD_URL"],
            "editor_host": "editor.example", "shipment_enabled": True,
            "account_redis_url": "redis://cache:6379/3",
        }
        (self.root / "config").write_text(json.dumps(CONFIG))
        script = (ROOT / "scripts/render-kamal-env.sh").read_text()
        script = script.replace("/run/terrahorse-kamal", str(self.runtime))
        script = script.replace("/etc/terrahorse/kamal", str(ROOT / "kamal"))
        (self.root / "render").write_text(script)
        stubs = {
            "aws": AWS, "id": "#!/bin/sh\necho 0", "install": "#!/bin/sh\nexit 0",
            "chgrp": "#!/bin/sh\ntest \"$1\" = docker",
        }
        for name, body in stubs.items():
            stub = self.root / name
            stub.write_text(body)
            stub.chmod(0o700)

    def render(self, service, *, fail=False, missing="", omit=""):
        (self.root / "settings").write_text(json.dumps(self.settings))
        calls = self.root / "calls"
        calls.write_text("")
        result = subprocess.run(
            ["bash", "render", "settings", service], cwd=self.root, capture_output=True, text=True,
            env={"PATH": f"{self.root}{os.pathsep}{os.environ['PATH']}", "MISSING": missing, "OMIT": omit},
        )
        self.assertNotIn("private-fixture-", result.stdout + result.stderr)
        self.assertEqual(result.returncode != 0, fail, result.stderr)
        self.assertFalse(list(self.root.rglob(".render.*")))
        return calls.read_text()

    def test_one_snapshot_for_all_selected_roles(self):
        calls = self.render("all")
        self.assertEqual(calls.count("ssm get-parameter "), 1)
        for path in (self.web, self.runtime / "shipment.env"):
            self.assertIn("SALEOR_CHANNEL=shop-1", path.read_text().splitlines())
        self.assertEqual(stat.S_IMODE(self.web.stat().st_mode), 0o640)
        self.assertIn("CUSTOMER_ACCOUNTS_ENABLED=true", self.web.read_text())
        self.assertIn("SALEOR_ACCOUNT_APP_TOKEN=private-fixture-/shop/SALEOR_ACCOUNT_APP_TOKEN",
                      self.web.read_text().splitlines())
        self.assertNotIn("EDITOR_GITHUB_TOKEN", self.web.read_text())
        roles = {"editor", "shipment", "db", "saleor", "dashboard", "tunnel"}
        self.assertEqual(set(self.runtime.iterdir()), {self.runtime / f"{role}.env" for role in roles})
        for path in self.runtime.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertNotIn("ACCOUNT_HMAC_KEY", path.read_text())

    def test_one_montonio_mode_for_payments_pickup_and_shipments(self):
        for endpoints in (SANDBOX, LIVE):
            with self.subTest(mode=endpoints["MONTONIO_MODE"]):
                self.settings["endpoints"].update(endpoints)
                (self.root / "config").write_text(json.dumps({**CONFIG, **endpoints}))
                self.render("apps")
                web = dict(line.split("=", 1) for line in self.web.read_text().splitlines())
                shipment = dict(line.split("=", 1) for line in
                                (self.runtime / "shipment.env").read_text().splitlines())
                for key, value in endpoints.items():
                    self.assertEqual(web[key], value)
                self.assertEqual(shipment["MONTONIO_MODE"], endpoints["MONTONIO_MODE"])
                self.assertEqual(shipment["MONTONIO_SHIPPING_API_URL"],
                                 endpoints["MONTONIO_SHIPPING_API_URL"] + "/api/v2")
                self.assertNotIn("MONTONIO_PAYMENTS_API_URL", shipment)

    def test_rejects_mixed_montonio_settings_before_replacing_any_files(self):
        self.settings["endpoints"].update(LIVE)
        (self.root / "config").write_text(json.dumps({**CONFIG, **LIVE}))
        self.render("apps")
        files = {path: path.read_bytes() for path in [self.web, *self.runtime.iterdir()]}
        for key, value in SANDBOX.items():
            with self.subTest(key=key):
                (self.root / "config").write_text(json.dumps({**CONFIG, **LIVE, key: value}))
                self.render("apps", fail=True)
                for path, previous in files.items():
                    self.assertEqual(path.read_bytes(), previous)

    def test_tracking_store_is_optional_and_only_reaches_shipment(self):
        self.render("apps")
        key = "MONTONIO_SHIPPING_STORE_ID"
        shipment = self.runtime / "shipment.env"
        self.assertNotIn(key, shipment.read_text())
        store_id = "11111111-2222-4333-8444-555555555555"
        (self.root / "config").write_text(json.dumps({**CONFIG, key: store_id}))
        self.render("all")
        self.assertIn(f"{key}={store_id}", shipment.read_text().splitlines())
        for path in [self.web, *self.runtime.iterdir()]:
            if path != shipment:
                self.assertNotIn(key, path.read_text())
        previous = shipment.read_text()
        for invalid in ("", "bad-id", None, store_id + "\nEXTRA=1"):
            with self.subTest(invalid=invalid):
                (self.root / "config").write_text(json.dumps({**CONFIG, key: invalid}))
                self.render("apps", fail=True)
                self.assertEqual(shipment.read_text(), previous)

    def test_late_failure_preserves_every_previous_file(self):
        self.render("all")
        files = [self.web, *self.runtime.iterdir()]
        for path in files:
            path.write_text("previous")
        self.render("all", fail=True, missing="/shop/CLOUDFLARED_TUNNEL_TOKEN")
        for path in files:
            self.assertEqual(path.read_text(), "previous", path.name)

    def test_incomplete_response_cannot_become_a_database_url(self):
        for service in ("saleor-api", "saleor-worker"):
            with self.subTest(service=service):
                self.render(service, fail=True, omit="/shop/POSTGRES_PASSWORD")
                self.assertFalse(list(self.runtime.iterdir()))

    def test_wrong_role_or_endpoint_and_missing_account_secret_fail_closed(self):
        initial = self.settings
        for override, missing in [
            ({"role_prefix": "other/"}, ""),
            ({"endpoints": {**initial["endpoints"], "SALEOR_API_URL": "wrong"}}, ""),
            ({"endpoints": {k: v for k, v in initial["endpoints"].items() if k != "MONTONIO_MODE"}}, ""),
            ({}, "/shop/ACCOUNT_HMAC_KEY"),
        ]:
            with self.subTest(override=override, missing=missing):
                self.settings = {**initial, **override}
                self.render("apps", fail=True, missing=missing)
                self.assertFalse(self.web.exists())
                self.assertFalse(list(self.runtime.iterdir()))

    def test_web_only_skips_optional_credentials(self):
        self.settings.update(editor_host=None, shipment_enabled=False, extra_env_keys=[])
        del self.settings["account_redis_url"]
        calls = self.render("apps")
        self.assertNotRegex(calls, "ACCOUNT_|EDITOR_|OPENAI_|SHIPMENT_|POSTGRES_|CLOUDFLARED_")
        self.assertNotIn("ACCOUNT_", self.web.read_text())
        self.assertFalse(list(self.runtime.iterdir()))

    def test_accessories_render_independently(self):
        for service in ("cache", "origins"):
            self.assertEqual(self.render(service), "")
        calls = self.render("dashboard")
        self.assertNotIn("ssm get-parameters", calls)
        self.assertEqual(list(self.runtime.iterdir()), [self.runtime / "dashboard.env"])
        self.assertFalse(self.web.exists())


if __name__ == "__main__":
    unittest.main()
