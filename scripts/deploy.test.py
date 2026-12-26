"""Run the host entry point with a temporary EBS volume and a local ECR inventory."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest


DEPLOY = Path(__file__).with_name("deploy.sh").read_text()
ACTIVE = "release-abcdef0-2"
ROLLBACK = "release-abcdef0-1"

STUBS = """
flock() { :; }
mountpoint() { :; }
aws() {
  [[ $1 == ecr && $2 == batch-get-image && $4 == eu-north-1 && $6 == 123456789012 &&
     $8 == shop && ${10} == imageTag=* && ${12} == 'images[0].imageId.imageDigest' ]] || return 1
  local image=${10#imageTag=}
  echo "lookup $image" >> calls
  [[ -f images ]] || return 1
  if grep -Fxq "$image" images; then
    printf 'sha256:%064d\\n' 1
  else
    echo None
  fi
}
curl() { return 1; }
kamal() { echo "$*" >> calls; exit 42; }
"""


class RecoveryTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.record = self.root / "shop.release"
        self.record.write_text(ACTIVE + "\n")
        self.images = self.root / "images"
        self.images.write_text("".join(
            f"{prefix}-abcdef0-{run}\n"
            for run in range(1, 63) for prefix in ("release", "dev-storefront", "prod-storefront")
        ))
        (self.root / "recovery.sh").write_text("recover_services() { echo services >> calls; }\n")
        script = (DEPLOY.replace("/etc/terrahorse/kamal/storefront.json", "settings.json")
                  .replace("/run/terrahorse-release.lock", "lock").replace("/opt/terrahorse/data", ".")
                  .replace("/usr/local/lib/terrahorse/recovery.sh", "./recovery.sh")
                  .replace("/usr/local/bin/kamal", "kamal"))
        (self.root / "deploy").write_text(STUBS + script)

    def deploy(self, *args, target="dev", seed=None, status=0):
        (self.root / "settings.json").write_text(json.dumps(dict(
            service="shop", tag_prefix=f"{target}-storefront", host="shop.test", recovery_seed=seed,
            region="eu-north-1", registry="123456789012.dkr.ecr.eu-north-1.amazonaws.com", repository="shop",
        )))
        calls = self.root / "calls"
        calls.write_text("")
        result = subprocess.run(["bash", "deploy", *args], cwd=self.root, capture_output=True, text=True)
        self.assertEqual(result.returncode, status, result.stderr)
        return calls.read_text().splitlines()

    def test_check_and_recover_exact_target_despite_60_newer_builds(self):
        for target in ("dev", "prod"):
            with self.subTest(target=target):
                tag = f"{target}-storefront-abcdef0"
                self.assertEqual(self.deploy("--check-recovery", ROLLBACK, target=target, seed=ROLLBACK),
                                 [f"lookup {tag}-2", f"lookup {tag}-1"])
                # Stop at the Kamal boundary, before any real deployment or marker update.
                self.assertEqual(self.deploy("--recover", target=target, status=42),
                                 [f"lookup {tag}-2", "services", f"deploy --skip-push --version {tag}-2"])
                self.assertEqual(self.deploy(ROLLBACK, target=target, status=42),
                                 [f"deploy --skip-push --version {tag}-1"])
                self.assertEqual(self.record.read_text(), ACTIVE + "\n")

    def test_missing_target_stops_before_services_even_if_base_and_peer_exist(self):
        self.images.write_text("release-abcdef0-2\nprod-storefront-abcdef0-2\n")
        for mode in ("--recover", "--check-recovery"):
            self.assertEqual(self.deploy(mode, status=1), ["lookup dev-storefront-abcdef0-2"])
        self.assertEqual(self.deploy("--check-recovery", ROLLBACK, target="prod", status=1),
                         ["lookup prod-storefront-abcdef0-2", "lookup prod-storefront-abcdef0-1"])
        self.assertEqual(self.record.read_text(), ACTIVE + "\n")

    def test_lookup_failure_and_invalid_arguments_fail_closed(self):
        self.assertEqual(self.deploy("--check-recovery", ACTIVE, status=1), ["lookup dev-storefront-abcdef0-2"])
        self.assertEqual(self.deploy("--recover", ROLLBACK, status=1), [])
        self.assertEqual(self.deploy("--check-recovery", "latest", status=1), ["lookup dev-storefront-abcdef0-2"])
        self.assertEqual(self.deploy("--check-recovery", ROLLBACK, ACTIVE, status=1), [])
        self.images.unlink()
        self.assertEqual(self.deploy("--recover", status=1), ["lookup dev-storefront-abcdef0-2"])
        self.assertEqual(self.record.read_text(), ACTIVE + "\n")

    def test_seed_only_for_missing_record_and_first_activation_only_on_boot(self):
        self.record.write_text("invalid\n")
        self.assertEqual(self.deploy("--check-recovery", seed=ACTIVE, status=1), [])
        self.record.unlink()
        self.assertEqual(self.deploy("--check-recovery", seed=ACTIVE), ["lookup dev-storefront-abcdef0-2"])
        self.assertEqual(self.deploy("--check-recovery", status=1), [])
        self.assertEqual(self.deploy("--recover"), [])
        self.assertFalse(self.record.exists())


if __name__ == "__main__":
    unittest.main()
