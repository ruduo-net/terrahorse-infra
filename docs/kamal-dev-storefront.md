# TerraHorse dev storefront deployments with Kamal

Kamal deploys the storefront directly from immutable ARM64 images in TerraHorse's existing ECR repository. It health-checks the new container before switching traffic, retains two stopped containers for rollback, and prunes images labeled for the dev storefront. Standard storefront updates use this path without an EC2 release bundle or a background release reconciler.

The storefront stays on the existing dev EC2 host. Kamal's proxy is a loopback-only origin at `127.0.0.1:18080` for `dev.terrahorse.lt`. The app uses the existing private Saleor network and TLS certificate and mounts the invoice runtime directory read-only. Saleor, its worker, PostgreSQL, Valkey, and the production release process keep their own deployment paths.

## Deploy a release

CI publishes a prebuilt image under an immutable tag with the image label `service=terrahorse-dev-storefront`. Only dev storefront images carry that label, so Kamal's cleanup is scoped to its own releases.

Run `scripts/render-dev-storefront-env.sh` as root on the dev host through Systems Manager before deploying. It reads the storefront settings from the existing dev Parameter Store path and writes a Docker environment file under `/run/terrahorse-dev-storefront`. The application's secrets stay on the host. Refresh this file whenever deploying a release, including a redeploy of an older image.

The operator runs upstream Kamal 2.12.0 from this checkout. The configuration uses a Dockerized controller, a local Systems Manager SSH tunnel on port 40222, an EC2 Instance Connect key at `/root/.ssh/terrahorse-dev-storefront` inside the controller, and the dev host key pinned in its known-hosts file. Supply a short-lived ECR credential as `KAMAL_REGISTRY_PASSWORD`.

```bash
ref=dev-storefront-RELEASE_ID
STOREFRONT_RELEASE="$ref" kamal deploy -c kamal/dev-storefront.yml --skip-push --version "$ref"
```

From the dev host, confirm the served version and a real product before relying on the release.

```bash
curl -fsS -H 'Host: dev.terrahorse.lt' http://127.0.0.1:18080/health
curl -fsS -H 'Host: dev.terrahorse.lt' \
  http://127.0.0.1:18080/api/catalog/product/lt/agrobs-alpengruen-mash
```

Use `kamal rollback` for a retained container and verify the resulting version in `/health`. If it was pruned, deploy its immutable ECR tag again. Two stopped containers leave room for a failed release as well as a rollback target.

## Switch the public dev origin

1. Publish a labeled image and stage the same revision as the serving storefront. Verify the dev checkout and invoice paths, complete a sandbox payment and callback, and check storefront log collection.
2. Remove storefront ownership from the normal dev Compose release and startup paths. Future backend releases continue to manage their own containers. Move the Cloudflare storefront origin to Kamal's loopback port and preserve the hostname and callback URLs.
3. Repeat the checks against public dev. For cutover recovery, restore the previous Compose storefront at its saved image digest and point the origin back to it. Verify health and checkout.

## Verified on dev

Kamal switched between two ECR images, kept the previous release serving through 43 checks while rejecting an unhealthy image, and recovered an older release from ECR after pruning. A checkout created through Kamal was readable through both deployment paths and was deleted afterward. The existing public traffic remained on Compose throughout these checks.
