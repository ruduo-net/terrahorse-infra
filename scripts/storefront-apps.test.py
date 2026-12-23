"""Exercise Terraform's role selection and the Kamal renderer without cloud access."""

from itertools import product
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASE = {
    "NUXT_PUBLIC_SITE_URL": "https://shop.example",
    "SALEOR_API_URL": "https://api:8443/graphql/",
    "SALEOR_DASHBOARD_API_URL": "https://api.example/graphql/",
    "SALEOR_DASHBOARD_URL": "https://dashboard.example/",
    "SALEOR_PUBLIC_URL": "https://api.example",
    "SALEOR_ALLOWED_CLIENT_HOSTS": "shop.example,dashboard.example",
    "SALEOR_CHANNEL": "channel",
    "SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID": "locker",
    "SALEOR_VENIPAK_COURIER_METHOD_ID": "courier",
    "MONTONIO_SHIPPING_API_URL": "https://sandbox-shipping.montonio.com",
    "LOG_LEVEL": "info",
}
SECRETS = {
    "editor": ["OPENAI_API_KEY", "EDITOR_GITHUB_TOKEN"],
    "shipment": ["SALEOR_COMMERCE_APP_TOKEN", "MONTONIO_ACCESS_KEY", "MONTONIO_SECRET_KEY",
                 "SALEOR_SHIPMENT_PAGE_TYPE_ID"],
}


def render(directory, role, config):
    response = directory / "response.json"
    response.write_text(json.dumps({
        "InvalidParameters": [],
        "Parameters": [{"Name": f"/test/{key}", "Value": "fixture"} for key in SECRETS[role]]
    }))
    lines = subprocess.check_output(
        ["jq", "-er", "--arg", "service", role, "--slurpfile", "response", response,
         "-f", ROOT / "kamal/runtime-env.jq"],
        input=json.dumps(config), text=True,
    )
    return dict(line.split("=", 1) for line in lines.splitlines())


def evaluate(directory, cases, stores=None):
    # Only the production locals are loaded. The fixture has no providers or remote state.
    fixture = {
        "github_owner": "example",
        "github_repository": "shop",
        "storefront_config": {name: BASE for name in cases},
        "invoice_bucket_names": {name: f"invoices-{name}" for name in cases},
        "cloudflare_tunnels": {
            name: {"editor_hostname": "editor.example" if editor else None}
            for name, (editor, _, _, _) in cases.items()
        },
        "ec2_environments": {
            name: {
                "enable_shipment_operator": shipment,
                "enable_invoices": invoices,
                "enable_customer_accounts": accounts,
            }
            for name, (_, shipment, invoices, accounts) in cases.items()
        },
    }
    (directory / "apps.tf").symlink_to(ROOT / "aws/ec2-apps.tf")
    (directory / "fixture.tf.json").write_text(json.dumps({"locals": fixture}))
    (directory / "stores.auto.tfvars.json").write_text(json.dumps({
        "montonio_shipping_store_ids": stores or {}
    }))
    result = subprocess.check_output(
        ["terraform", "console", "-no-color"], cwd=directory, text=True,
        input="jsonencode([local.deployment_environment_config, local.kamal_app_settings])\n",
    )
    # Terraform console prints jsonencode's result as a quoted string.
    return json.loads(json.loads(result))


class StorefrontAppsTest(unittest.TestCase):
    def test_tracking_requires_a_selected_shipment_role_and_its_own_store(self):
        cases = {
            "first": (True, True, False, False),
            "second": (False, True, False, False),
            "disabled": (True, False, False, False),
        }
        store_id = "11111111-2222-4333-8444-555555555555"
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            configs, _ = evaluate(directory, cases, {"first": store_id, "disabled": store_id})
            key = "MONTONIO_SHIPPING_STORE_ID"
            self.assertEqual(render(directory, "shipment", configs["aws-first"])[key], store_id)
            self.assertNotIn(key, render(directory, "editor", configs["aws-first"]))
            self.assertNotIn(key, configs["aws-second"])
            self.assertNotIn(key, configs["aws-disabled"])

    def test_independent_apps(self):
        cases = {f"shop-{i}": flags for i, flags in enumerate(product([False, True], repeat=4))}
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            configs, settings = evaluate(directory, cases)
            for name, (editor, shipment, invoices, accounts) in cases.items():
                with self.subTest(editor=editor, shipment=shipment, invoices=invoices, accounts=accounts):
                    config = configs[f"aws-{name}"]
                    extra = ["NUXT_PUBLIC_PRODUCT_EDITOR_URL", "SALEOR_DASHBOARD_URL"] if editor else []
                    if invoices:
                        extra.append("INVOICE_S3_BUCKET")
                    expected = {
                        "editor_host": "editor.example" if editor else None,
                        "shipment_enabled": shipment,
                        "extra_env_keys": extra,
                    }
                    if accounts:
                        expected["account_redis_url"] = "redis://cache:6379/3"
                    self.assertEqual(settings[name], expected)
                    self.assertNotIn("ACCOUNT_REDIS_URL", config)
                    self.assertNotIn("CUSTOMER_ACCOUNTS_ENABLED", config)
                    self.assertEqual(config.get("INVOICE_S3_BUCKET"), f"invoices-{name}" if invoices else None)
                    self.assertEqual("NUXT_PUBLIC_SALEOR_API_URL" in config, editor or shipment)
                    self.assertEqual("NUXT_PUBLIC_PRODUCT_EDITOR_URL" in config, editor)
                    self.assertEqual("SALEOR_OPERATOR_API_URL" in config, shipment)
                    self.assertEqual("SHIPMENT_OPERATOR_PUBLIC_URL" in config, shipment)
                    hosts = BASE["SALEOR_ALLOWED_CLIENT_HOSTS"] + (",editor.example" if editor else "")
                    self.assertEqual(config["SALEOR_ALLOWED_CLIENT_HOSTS"], hosts)
                    if editor:
                        self.check_role(directory, "editor", config, "https://editor.example")
                    if shipment:
                        self.check_role(directory, "shipment", config, BASE["NUXT_PUBLIC_SITE_URL"])

    def check_role(self, directory, role, config, site):
        env = render(directory, role, config)
        self.assertEqual(env["NUXT_PUBLIC_SALEOR_API_URL"], BASE["SALEOR_DASHBOARD_API_URL"])
        self.assertEqual(env["SALEOR_API_URL"], BASE["SALEOR_API_URL"])
        self.assertEqual(env["NUXT_PUBLIC_SITE_URL"], site)
        self.assertNotIn("INVOICE_S3_BUCKET", env)
        self.assertEqual("NUXT_PUBLIC_PRODUCT_EDITOR_URL" in env, role == "editor")


if __name__ == "__main__":
    unittest.main()
