"""Exercise the tailnet root without contacting AWS or ruduo.net."""

import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1] / "tailnet"
SNAPSHOT = '{"tagOwners":{"tag:terrahorse-terraform":[]}}'
REVIEWED = hashlib.sha256(SNAPSHOT.encode()).hexdigest()
TEMPLATE = """{
  // Keep the existing policy, including comments.
  "tagOwners": {"tag:terrahorse-terraform": [], ${tagOwners}},
  "grants": [${grants}],
  "ssh": [${ssh}],
  "tests": [${tests}],
  "sshTests": [${sshTests}]
}"""


def plan(directory, deployments, digest="", expected_error=None):
    (directory / "override.tf").write_text(
        f'locals {{\n  deployments = toset({json.dumps(deployments)})\n  reviewed_policy_sha256 = "{digest}"\n}}\n'
    )
    result = subprocess.run(["terraform", "test", "-no-color"], cwd=directory, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if expected_error is None:
        if result.returncode:
            raise RuntimeError(result.stdout)
    elif result.returncode == 0 or expected_error not in result.stdout:
        raise RuntimeError(f"Expected {expected_error}\n{result.stdout}")


if __name__ == "__main__":
    # Terraform 1.15 cannot mock the ephemeral token in provider.tf.
    with tempfile.TemporaryDirectory(dir=ROOT.parent) as temporary:
        directory = Path(temporary)
        for path in [*ROOT.glob("*.tf"), ROOT / ".terraform", ROOT / ".terraform.lock.hcl", ROOT / "tests"]:
            if path.name != "provider.tf" and not path.name.endswith("override.tf"):
                (directory / path.name).symlink_to(path)
        (directory / "ruduo.hujson.tftpl").write_text(TEMPLATE)
        plan(directory, [])
        plan(directory, [], REVIEWED)
        plan(directory, ["dev"], REVIEWED)
        plan(directory, ["dev", "prod"], REVIEWED)
        plan(directory, ["dev"], "", "Review the ruduo.net policy")
        plan(directory, ["dev"], "0" * 64, "The live ruduo.net policy changed")
        plan(directory, ["other"], REVIEWED, "Review the ruduo.net policy")
        (directory / "ruduo.hujson.tftpl").write_text(TEMPLATE.replace("${sshTests}", ""))
        plan(directory, ["prod"], REVIEWED, "Include all TerraHorse policy sections")
