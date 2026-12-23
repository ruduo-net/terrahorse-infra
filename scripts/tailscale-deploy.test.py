"""Exercise the Tailscale login shell without a tailnet or root privileges."""

from pathlib import Path
import selectors
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
INSTANCE = "i-0123456789abcdef0"
DEPLOY = f"deploy {INSTANCE} release-12abcde-123"


class DeployShellTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        (directory / "instance").write_text(INSTANCE + "\n")
        self.shell = directory / "shell"
        self.sudo = directory / "sudo"
        source = (ROOT / "aws/tailscale/deploy-shell.sh").read_text()
        self.shell.write_text(source.replace("/var/empty/th-deploy", str(directory))
                              .replace("/usr/bin/sudo", str(self.sudo)))
        self.shell.chmod(0o755)
        self.sudo.write_text("""#!/bin/bash
[[ $# = 3 && $1 = -n && $2 = /usr/local/sbin/terrahorse-deploy && $3 = release-12abcde-123 ]] || exit 99
echo '  INFO [b2ec6d29] Running docker login registry -p SECRET on localhost'
echo '::warning::SECRET' >&2
if read -r proceed; then
    echo '  INFO [b2ec6d29] Finished in 0.006 seconds with exit status 0 (successful).'
    echo "Verified TerraHorse release $3"
else
    echo 'TerraHorse release: storefront origin health check failed' >&2
    exit 43
fi
""")
        self.sudo.chmod(0o755)

    def test_only_exact_commands_for_this_instance(self):
        result = subprocess.check_output([self.shell, "-c", f"probe {INSTANCE}"], text=True)
        self.assertEqual(result, f"Ready on {INSTANCE}\n")
        for args in [[], ["-l"], ["-c", "bash"], ["-c", DEPLOY, "extra"],
                     ["-c", DEPLOY.replace("i-0", "i-1")], ["-c", DEPLOY + "; id"],
                     ["-c", DEPLOY + "\nid"], ["-c", DEPLOY + " --recover"]]:
            with self.subTest(args=args):
                self.assertEqual(subprocess.run([self.shell, *args], capture_output=True).returncode, 64)

    def test_progress_arrives_while_deploy_is_running(self):
        with subprocess.Popen([self.shell, "-c", DEPLOY], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, bufsize=0) as process, selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            self.assertTrue(selector.select(timeout=5))
            self.assertIn(b"Deploying release-", process.stdout.readline())
            self.assertTrue(selector.select(timeout=5))
            self.assertEqual(process.stdout.readline(), b"[b2ec6d29] Running docker login\n")
            output, _ = process.communicate(b"continue\n", timeout=5)
        self.assertEqual(process.returncode, 0)
        self.assertEqual(output, b"[b2ec6d29] Finished in 0.006 seconds with exit status 0\n"
                                 b"Verified TerraHorse release release-12abcde-123\n")

    def test_failure_is_sanitized_and_preserves_exit_code(self):
        result = subprocess.run([self.shell, "-c", DEPLOY], input="", text=True, capture_output=True)
        self.assertEqual(result.returncode, 43)
        self.assertIn("storefront origin health check failed", result.stderr)
        self.assertIn("(exit 43)", result.stderr)
        self.assertNotIn("SECRET", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
