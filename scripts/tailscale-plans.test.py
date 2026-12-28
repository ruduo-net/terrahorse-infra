"""Exercise the committed locals and isolated enrollment fixtures with mocked providers."""

import json
from pathlib import Path
import subprocess
import tempfile


AWS = Path(__file__).resolve().parents[1] / "aws"
TEST = ["terraform", "test", "-filter=tests/tailscale.tftest.hcl", "-no-color"]


def plan(directory, enrollment, expected_error=None, dev_host_id=None):
    override = {"locals": {"tailscale_enrollment": enrollment}}
    (directory / "override.tf.json").write_text(json.dumps(override))
    fixture = (AWS / "tests/tailscale.tftest.hcl").read_text()
    if dev_host_id is not None:
        fixture = fixture.replace("dev-host", dev_host_id)
    (directory / "tests/tailscale.tftest.hcl").write_text(fixture)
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
        (directory / "tests").mkdir()
        for path in [*AWS.glob("*.tf"), AWS / ".terraform", AWS / ".terraform.lock.hcl",
                     AWS / "tailscale", AWS / "cloud_init", AWS / "invoice"]:
            (directory / path.name).symlink_to(path)

        plan(directory, {})
        plan(directory, {"dev": True, "prod": False})
        plan(directory, {"dev": True, "prod": True})
        plan(directory, {"dev": True, "prod": True}, "separate federated identity", "prod-job")
        plan(directory, {"dev": True}, "valid public client IDs", "bad'")
