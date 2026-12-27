"""Exercise the hosted shipment origins without provider or app credentials."""
import json
from pathlib import Path
import re
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen
import uuid


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True, stderr=subprocess.STDOUT).strip()


def main():
    config = Path(__file__).resolve().parents[1] / "kamal" / "origins.conf"
    # Use the deployed image without evaluating the Kamal ERB template.
    template = config.with_name("storefront.yml").read_text()
    match = re.search(r"^  origins:\n(?:    .*\n)*?    image: (\S+)$", template, re.MULTILINE)
    if not match:
        raise ValueError("Expected a literal image under Kamal's origins accessory")
    image = match.group(1)
    prefix = "shipment-origins-" + uuid.uuid4().hex[:8]
    containers = []
    docker("pull", image)
    docker("network", "create", prefix)
    try:
        with tempfile.TemporaryDirectory() as temporary:
            upstream = Path(temporary) / "upstream.conf"
            upstream.write_text('''
pid /tmp/nginx.pid; events {}
error_log stderr warn;
http {
  access_log off;
  client_body_temp_path /tmp/client;
  proxy_temp_path /tmp/proxy;
  fastcgi_temp_path /tmp/fastcgi;
  uwsgi_temp_path /tmp/uwsgi;
  scgi_temp_path /tmp/scgi;
  server {
    listen 80;
    location / {
      default_type application/json;
      return 200 '{"path":"$uri","host":"$http_host","authorization":"$http_authorization","cookie":"$http_cookie"}';
    }
  }
}
''')
            upstream.chmod(0o644)

            def start(name, conf, extras):
                container = prefix + "-" + name
                containers.append(container)
                docker("run", "-d", "--name", container, "--network", prefix,
                       "--user", "101:101", "--read-only", "--cap-drop", "ALL",
                       "--security-opt", "no-new-privileges",
                       "--tmpfs", "/tmp:size=16m,mode=1777,nosuid,nodev,noexec",
                       "-v", str(conf) + ":/etc/nginx/proof.conf:ro",
                       *extras, "--entrypoint", "nginx", image,
                       "-c", "/etc/nginx/proof.conf", "-g", "daemon off;")
                return container

            start("upstream", upstream, ["--network-alias", "kamal-proxy"])
            origins = start("origins", config, [
                "-p", "127.0.0.1::3210", "-p", "127.0.0.1::3200", "-p", "127.0.0.1::3100"
            ])

            headers = {"Host": "storefront.example.test", "Authorization": "Bearer synthetic", "Cookie": "synthetic=1"}

            def request(origin_port, path, method="GET"):
                port = docker("port", origins, f"{origin_port}/tcp").split(":")[-1]
                return urlopen(Request(f"http://127.0.0.1:{port}{path}", headers=headers, method=method), timeout=2)

            for _ in range(25):
                try:
                    with request(3210, "/health"):
                        break
                except URLError:
                    time.sleep(0.2)
            else:
                raise AssertionError("Shipment origins did not start")

            asset = "/shipment-operator/assets/_nuxt/release/widget.js"
            with request(3210, asset) as response:
                assert json.load(response) == {"path": "/_nuxt/release/widget.js",
                                               "host": "shipment.kamal", "authorization": "", "cookie": ""}
            with request(3210, asset, "HEAD") as response:
                assert response.status == 200
            with request(3200, "/en/shipment-operator") as response:
                assert json.load(response) == {"path": "/en/shipment-operator",
                                               "host": "shipment.kamal", "authorization": "Bearer synthetic",
                                               "cookie": "synthetic=1"}
            tracking = "/api/shipment-operator/tracking"
            with request(3200, tracking, "POST") as response:
                forwarded = json.load(response)
                assert forwarded["path"] == tracking and forwarded["host"] == "shipment.kamal"
            with request(3100, "/health") as response:
                assert json.load(response)["host"] == headers["Host"]
            for target, method, status in [("/graphql/", "GET", 404),
                ("/shipment-operator/assets/_nuxt/../api/shipment-operator/order", "GET", 404),
                (asset, "POST", 403)]:
                try:
                    with request(3210, target, method):
                        raise AssertionError("Unexpected allowed asset route")
                except HTTPError as error:
                    assert error.code == status, error.code
            print("Shipment origins preserve app routing, isolate asset paths and strip asset credentials.")
    except Exception:
        for name in containers:
            subprocess.run(["docker", "logs", name])
        raise
    finally:
        for name in reversed(containers):
            docker("rm", "-f", name)
        docker("network", "rm", prefix)


if __name__ == "__main__":
    main()
