# TerraHorse dev storefront Kamal pilot

This runs a loopback-only shadow storefront on the existing dev EC2 host. Its proxy listens on loopback ports 18080 and 18443. Requests to port 18080 need the host header `kamal-pilot.test`. The current dev storefront still serves on port 3000 through Cloudflare. The pilot joins the existing Compose network and trusts the mounted certificate for Saleor's private GraphQL endpoint. It uses a pilot-only HMAC key and never receives payment or email credentials.

## Deploy and recover an image

Use upstream Kamal 2.12.0. Run it from this checkout so it can resolve `.kamal/secrets`. The config is for a Dockerized Kamal controller with a host-side Systems Manager SSH tunnel on port 40222. Use EC2 Instance Connect for temporary client authentication, and pin the dev instance's verified SSH host key in the controller. Provide a short-lived ECR password as `KAMAL_REGISTRY_PASSWORD` and an independent 32-character or longer test key as `COMMERCE_EVENT_HMAC_KEY`.

Publish the existing ARM64 storefront image to the dedicated pilot ECR repository with the OCI image label `service=terrahorse-dev-kamal-pilot`. This label is required by Kamal to validate and prune its own images. The pilot variants verified here used an image derived from each existing ECR digest with just the service label added.

```bash
ref=pilot-d27d769
PILOT_IMAGE_VERSION="$ref" kamal deploy -c kamal/dev-storefront.yml --skip-push --version "$ref"
```

From the dev host, verify the expected version in the health response after each deploy or rollback. The product request exercises the private Saleor connection.

```bash
curl -fsS -H 'Host: kamal-pilot.test' http://127.0.0.1:18080/health
curl -fsS -H 'Host: kamal-pilot.test' \
  http://127.0.0.1:18080/api/catalog/product/lt/agrobs-alpengruen-mash
```

Use `kamal rollback` for a retained container. Kamal 2.12.0 can return success when the requested container no longer exists, so check the served version. If the container was pruned, deploy its immutable ECR tag again with the same command above. Keep two stopped containers because a failed candidate can occupy a retention slot.

## Scope of the replacement

The pilot deploys directly from ECR. There is no release-bundle image, SSM desired-state pointer, or background reconciler in this path. Kamal owns storefront health checks, traffic switching, retained releases, and image cleanup. PostgreSQL, Valkey, the Saleor API and worker, and the existing deployment pipeline continue to use their existing services.

## Public dev cutover

1. Publish an explicitly labeled storefront image in CI and give Kamal a dedicated repository or service label so its pruning is scoped to the images it owns. Use the existing GitHub OIDC and Systems Manager boundary for deploy requests.
2. Stage the Kamal candidate on a separate loopback port using the current dev checkout, webhook, and email configuration. Resolve secrets on the dev host and mount the existing invoice runtime directory read-only. Verify the served version, real catalog data, a sandbox checkout and payment callback, and invoice reachability before changing routing.
3. Disable Compose ownership of the storefront in the normal dev release and host startup paths. Future backend releases should still manage Saleor and its backing services. Switch only the storefront origin to Kamal after rehearsal, keeping the same public hostname and callback URLs.
4. Verify the same commerce checks through the public dev hostname. To back out, restore the Compose storefront using the saved immutable image and environment, point traffic back to it, and verify health and checkout. Keep the backend and production deployment paths available throughout.

The checked-in configuration is for the pilot. Its test HMAC key and limited runtime configuration are unsuitable for the public dev hostname.

## Observed on dev

Two ECR versions served through the Kamal proxy. A deliberately unhealthy candidate failed its gate, and all 43 checks during that failure served the previous version. The next valid switch returned no failed health responses in 36 samples. The older version was successfully re-deployed from ECR after pruning, then a retained version was restored using `kamal rollback`. The final pilot read AlpenGrün Mash over Saleor's internal TLS connection and the public dev storefront's host health check continued to pass.
