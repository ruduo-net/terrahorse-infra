# TerraHorse dev storefront deployments with Kamal

The replacement dev EC2 host runs the storefront with Kamal. The existing GitHub Actions release request still arrives through Systems Manager. The host reconciles the Saleor stack, then uses Kamal to deploy the corresponding immutable ARM64 storefront image from ECR. Kamal health-checks the new container before switching traffic, retains two stopped containers for rollback, and prunes images labeled for the dev storefront.

The proxy listens on `127.0.0.1:3000` for `dev.terrahorse.lt`, so the Cloudflare origin and public callback URLs stay the same. The storefront joins Saleor's private Docker network, trusts its existing TLS certificate, mounts the invoice credentials directory read-only, and sends logs to `/terrahorse/dev/storefront`. Compose continues to own the backend services. The current dev host keeps its original deployment path until replacement.

## Release a storefront

CI publishes `terrahorse:dev-storefront-<short-sha>-<run-id>` with the service label `terrahorse-dev-storefront` and the digest of the original storefront image. The host checks both labels against the selected release and reports the normal `release-<short-sha>-<run-id>` version through `/health`. The invoice deployment checks that version and the same underlying image.

The deployment command renders the existing dev Parameter Store settings on the host. It runs the pinned upstream Kamal controller with a temporary EC2 Instance Connect key to the same host's SSH service on loopback. GitHub keeps its existing Systems Manager access. The EC2 role may grant a key only for `ec2-user` on tagged TerraHorse dev hosts.

## Replace the dev host

1. Confirm the latest dev release succeeded and its matching Kamal image is in ECR. Confirm the persistent dev EBS data volume has a current backup and remains configured to survive termination.
2. Apply the infrastructure changes and replace the dev instance using the current launch template in the data volume's availability zone. The boot process attaches the existing data volume and deploys the current desired release. It preserves the volume's filesystem and file ownership. Expect a service interruption while the single host is replaced.
3. Confirm the deployment receipt refers to the new instance. Check `/health`, a real catalog product, a sandbox checkout and payment callback, invoice reachability, and storefront logs before declaring the replacement complete.

Kamal keeps the previous storefront serving if a new container fails its health check. To redeploy an older release, submit its retained release-bundle digest through the dev Systems Manager deployment command with a fresh deployment ID. The matching Kamal image must still be retained in ECR. The production deployment continues to use its existing Compose path.
