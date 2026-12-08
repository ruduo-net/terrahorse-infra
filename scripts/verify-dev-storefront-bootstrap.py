"""Verify what Terraform renders for the new dev and existing Compose hosts."""
import base64
import json
from pathlib import Path
import subprocess
import tempfile


root = Path(__file__).resolve().parents[1]
templates = root / "aws" / "cloud_init"
command_timeout = 30


def run(label, command, **kwargs):
    print(f"  {label}", flush=True)
    try:
        return subprocess.run(
            command, text=True, capture_output=True, check=True,
            timeout=command_timeout, **kwargs,
        ).stdout
    except subprocess.TimeoutExpired as error:
        raise SystemExit(f"{label} timed out after {command_timeout}s") from error
    except subprocess.CalledProcessError as error:
        detail = error.stderr.strip() or error.stdout.strip()
        message = f"{label} failed with exit code {error.returncode}"
        if detail:
            message += f"\n{detail}"
        raise SystemExit(message) from error


def render(directory, name, variables):
    expression = (
        f"base64encode(templatefile({json.dumps(str(templates / name))}, "
        f"jsondecode({json.dumps(json.dumps(variables))})))\n"
    )
    output = run(
        f"Rendering {name} via Terraform console",
        ["terraform", "console", "-no-color"], input=expression, cwd=directory,
    )
    return base64.b64decode(json.loads(output)).decode()


with tempfile.TemporaryDirectory() as directory:
    for kamal in (True, False):
        variant = "replacement dev EC2" if kamal else "existing Compose"
        print(f"Checking {variant} bootstrap", flush=True)
        bootstrap = render(directory, "bootstrap.sh.tftpl", {
            "data_volume_id": "vol-00123456789abcdef",
            "kamal_storefront": kamal,
        })
        service = render(directory, "terrahorse.service.tftpl", {
            "compose_file": "/opt/terrahorse/app/compose.ec2.yml",
            "backend_only": kamal,
        })
        reconcile = render(directory, "terrahorse-reconcile-product-editor.sh.tftpl", {
            "environment": "dev",
            "dashboard_admin_email": "dev@example.test",
            "kamal_storefront": kamal,
        })
        run("Checking bootstrap Bash syntax", ["bash", "-n"], input=bootstrap)
        run("Checking reconciler Bash syntax", ["bash", "-n"], input=reconcile)
        print("  Checking filesystem, service ownership, and readiness guards", flush=True)
        assert ('chown -R ec2-user:ec2-user /opt/terrahorse' in bootstrap) != kamal, variant
        assert ("mkfs.xfs" in bootstrap) != kamal, variant
        assert ("[Install]\nWantedBy=multi-user.target" in service), variant
        assert ("-f /etc/terrahorse/compose.dev-backend.yml" in service) == kamal, variant
        assert ("systemctl start terrahorse-backend.service" in reconcile) == kamal, variant
        if kamal:
            assert "systemctl enable terrahorse-backend.service" in bootstrap
            assert "compose_main \"${env_file}\" \"${candidate}.tmp/compose.ec2.yml\" pull" in reconcile
            assert "Host: dev.terrahorse.lt" in reconcile
            assert reconcile.rindex("/usr/local/sbin/terrahorse-deploy-dev-storefront") > reconcile.rindex(
                "https://127.0.0.1:8443/graphql/"
            )
        else:
            assert "compose.storefront-logs.yml" in reconcile
            assert "terrahorse-deploy-dev-storefront" not in reconcile

    compose = Path(directory) / "compose.yml"
    compose.write_text("services:\n  storefront:\n    image: alpine\n  api:\n    image: alpine\n")
    services = run(
        "Checking the enabled services in the dev Compose configuration",
        ["docker", "compose", "-f", str(compose), "-f",
         str(templates / "compose.dev-backend.yml"), "config", "--services"],
        cwd=directory,
    )
    assert services.splitlines() == ["api"], services

print("Replacement dev host preserves data owners and reserves the storefront for Kamal.")
