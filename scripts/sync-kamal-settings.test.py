import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent
REGION = 'eu-north-1'
ROLE = 'arn:aws:sts::123456789012:assumed-role/terrahorse-ec2-dev/'
PARAMETER = '/terrahorse/dev/kamal/storefront-settings'
SETTINGS = {
    'region': REGION,
    'editor_host': 'editor-dev.terrahorse.lt',
    'shipment_enabled': True,
    'parameter_prefix': '/terrahorse/dev/ec2',
    'role_prefix': ROLE,
    'env_file': '/run/terrahorse-storefront/web.env',
    'registry': '123456789012.dkr.ecr.eu-north-1.amazonaws.com',
    'repository': 'terrahorse',
    'service': 'terrahorse-dev-storefront',
    'tag_prefix': 'dev-storefront',
    'log_group': '/terrahorse/dev/storefront',
    'host': 'dev.terrahorse.lt',
    'runtime_environment': 'preview',
    'endpoints': {
        'NUXT_PUBLIC_SITE_URL': 'https://dev.terrahorse.lt',
        'PAYMENT_CALLBACK_ORIGIN': 'https://dev.terrahorse.lt',
        'SALEOR_API_URL': 'https://api:8443/graphql/',
        'MONTONIO_PAYMENTS_API_URL': 'https://sandbox-stargate.montonio.com',
        'MONTONIO_SHIPPING_API_URL': 'https://sandbox-shipping.montonio.com',
    },
    'extra_env_keys': ['NUXT_PUBLIC_PRODUCT_EDITOR_URL', 'SALEOR_DASHBOARD_URL', 'INVOICE_S3_BUCKET'],
}


class SyncKamalSettingsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.config = self.directory / 'config'
        self.config.mkdir()
        source = {'region': REGION, 'environment': 'dev', 'parameter_name': PARAMETER, 'role_prefix': ROLE}
        (self.config / 'settings-source.json').write_text(json.dumps(source))
        self.target = self.config / 'storefront.json'
        self.target.write_text(json.dumps({**SETTINGS, 'extra_env_keys': ['NUXT_PUBLIC_PRODUCT_EDITOR_URL']}))
        self.script = self.directory / 'sync'
        self.script.write_text((SCRIPTS / 'sync-kamal-settings.sh').read_text().replace(
            'config_dir=/etc/terrahorse/kamal', f'config_dir="{self.config}"'
        ))
        self.script.chmod(0o755)
        aws = self.directory / 'aws'
        aws.write_text('''#!/bin/sh
set -eu
case " $* " in *" --region $EXPECTED_REGION "*) ;; *) exit 2 ;; esac
case "$1 $2" in
  'sts get-caller-identity') printf '%s\\n' "$MOCK_CALLER" ;;
  'ecr get-login-password') printf 'test-password' ;;
  'ssm get-parameter')
    case " $* " in *' --with-decryption '*) exit 2 ;; esac
    case " $* " in *" --name $EXPECTED_NAME "*) ;; *) exit 2 ;; esac
    printf '%s\\n' "$MOCK_RESPONSE"
    exit "$MOCK_STATUS" ;;
  *) exit 2 ;;
esac
''')
        aws.chmod(0o755)

    def sync(self, value=SETTINGS, *, command=None, caller=ROLE + 'i-0123456789abcdef0', status=0, **parameter):
        response = {'Parameter': {'Name': PARAMETER, 'Type': 'String', 'Value': json.dumps(value), **parameter}}
        return subprocess.run(command or [self.script], text=True, capture_output=True, timeout=15,
                              env={**os.environ, 'PATH': f"{self.directory}:{os.environ['PATH']}",
                                   'EXPECTED_REGION': REGION, 'EXPECTED_NAME': PARAMETER, 'MOCK_CALLER': caller,
                                   'MOCK_RESPONSE': json.dumps(response), 'MOCK_STATUS': str(status)})

    def test_upgrades_running_host_atomically_and_preserves_unchanged_file(self):
        with self.target.open() as old:
            result = self.sync()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn('SALEOR_DASHBOARD_URL', json.load(old)['extra_env_keys'])
        self.assertEqual(json.loads(self.target.read_text()), SETTINGS)
        metadata = self.target.stat()
        self.assertEqual(stat.S_IMODE(metadata.st_mode), 0o644)
        self.assertEqual(metadata.st_uid, 0)
        self.assertEqual(metadata.st_gid, 0)
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.target.stat().st_ino, metadata.st_ino)
        self.assertEqual(self.target.stat().st_mtime_ns, metadata.st_mtime_ns)

    def test_release_uses_reconciled_settings_and_fails_before_deploy_on_fetch_error(self):
        def executable(name, content):
            target = self.directory / name
            target.write_text(content)
            target.chmod(0o755)
            return target

        def entrypoint(name, source):
            text = (SCRIPTS / source).read_text()
            for path, replacement in {
                '/etc/terrahorse/kamal': self.config,
                '/usr/local/sbin/terrahorse-sync-kamal-settings': self.script,
                '/usr/local/sbin/terrahorse-render-kamal-env': self.directory / 'render',
                '/usr/local/bin/kamal': self.directory / 'kamal',
                '/var/lib/terrahorse-kamal': self.directory / 'work',
                '/run/terrahorse-': str(self.directory / 'run-'),
            }.items():
                text = text.replace(path, str(replacement))
            return executable(name, text)

        kamal = entrypoint('kamal', 'kamal.sh')
        deploy = entrypoint('deploy', 'deploy.sh')
        executable('mountpoint', '#!/bin/sh\nexit 0\n')
        log = self.directory / 'docker-args'
        executable('docker', f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{log}"\n')
        executable('render', "#!/bin/sh\n" +
                   "test \"$2\" = apps && jq -e '.extra_env_keys | index(\"SALEOR_DASHBOARD_URL\")' \"$1\" >/dev/null\n")
        version = 'release-abc1234-321'
        executable('curl', f'''#!/bin/sh
case "$*" in
  *'Host: dev.terrahorse.lt http://127.0.0.1:3000/health') service=storefront ;;
  *'Host: editor-dev.terrahorse.lt http://127.0.0.1:3100/health') service=product-editor ;;
  *) exit 1 ;;
esac
printf '{{"version":"{version}","status":"ok","service":"%s"}}' "$service"
''')
        settings = {**SETTINGS, 'shipment_enabled': False}
        stale = {**settings, 'tag_prefix': 'stale', 'host': 'stale.test', 'extra_env_keys': []}
        self.target.write_text(json.dumps(stale))
        for command in [[deploy, version], [kamal, 'deploy']]:
            result = self.sync(settings, command=command, status=1)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(log.exists())
        result = self.sync(settings, command=[deploy, version])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(' deploy --skip-push --version dev-storefront-abc1234-321 ', log.read_text())
        self.assertIn(f'Verified TerraHorse release {version}', result.stdout)

    def test_handles_an_environment_without_optional_services(self):
        expected = {**SETTINGS, 'editor_host': None, 'shipment_enabled': False, 'extra_env_keys': []}
        self.target.unlink()
        result = self.sync(expected)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.target.read_text()), expected)

    def test_rejects_bad_source_data_without_changing_live_settings(self):
        original = self.target.read_bytes()
        inode = self.target.stat().st_ino
        marker = 'private-fixture-marker'
        for name, options in {
            'failed fetch with valid stdout': {'status': 1},
            'malformed JSON': {'Value': '{' + marker},
            'secure parameter': {'Type': 'SecureString', 'Value': marker},
            'wrong parameter': {'Name': PARAMETER.replace('/dev/', '/prod/')},
            'wrong caller': {'caller': ROLE.replace('-dev/', '-prod/') + 'i-0123456789abcdef0'},
            'wrong environment': {'value': {**SETTINGS, 'parameter_prefix': '/terrahorse/prod/ec2'}},
            'wrong region': {'value': {**SETTINGS, 'region': 'eu-west-1'}},
            'invalid env file': {'value': {**SETTINGS, 'env_file': '/tmp/other.env'}},
            'unrecognized field': {'value': {**SETTINGS, 'unexpected': marker}},
            'private env key': {'value': {**SETTINGS, 'extra_env_keys': ['COMMERCE_EVENT_HMAC_KEY']}},
            'malformed settings': {'value': {**SETTINGS, 'endpoints': marker}},
        }.items():
            with self.subTest(name):
                result = self.sync(**options)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertEqual(self.target.read_bytes(), original)
                self.assertEqual(self.target.stat().st_ino, inode)


if __name__ == '__main__':
    unittest.main()
