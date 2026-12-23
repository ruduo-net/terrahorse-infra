"""Exercise the committed locals and isolated enrollment fixtures with mocked providers."""

import json
from pathlib import Path
import subprocess
import tempfile


AWS = Path(__file__).resolve().parents[1] / "aws"
TEST = ["terraform", "test", "-filter=tests/tailscale.tftest.hcl", "-no-color"]


def plan(directory, deployments, expected_error=None):
    override = {"locals": {"tailscale_deployments": deployments}}
    (directory / "override.tf.json").write_text(json.dumps(override))
    result = subprocess.run(TEST, cwd=directory, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if expected_error is None:
        if result.returncode:
            raise RuntimeError(result.stdout)
    elif result.returncode == 0 or expected_error not in result.stdout:
        raise RuntimeError(f"Expected {expected_error}\n{result.stdout}")


if __name__ == "__main__":
    subprocess.run(TEST, cwd=AWS, check=True)
    # Terraform test cannot set locals. Keep overrides out of the working module.
    # Keep ../kamal and ../scripts at their normal paths for file() calls.
    with tempfile.TemporaryDirectory(dir=AWS.parent) as temporary:
        directory = Path(temporary)
        for path in [*AWS.glob("*.tf"), AWS / ".terraform", AWS / ".terraform.lock.hcl",
                     AWS / "tests", AWS / "tailscale", AWS / "cloud_init", AWS / "invoice"]:
            (directory / path.name).symlink_to(path)

        active = dict(enabled=True, host_client_id="dev-host", runner_client_id="dev-job")
        retired = dict(enabled=False, host_client_id="prod-host", runner_client_id="prod-job")
        plan(directory, {})
        plan(directory, {"dev": active, "prod": retired})
        plan(directory, {"dev": active, "prod": active}, "separate federated identity")
        plan(directory, {"dev": dict(active, host_client_id="bad'")}, "valid public client IDs")
