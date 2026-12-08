# TerraHorse storefront deployments with Kamal

GitHub Actions publishes the immutable ARM64 storefront image to ECR and sends the backend release to EC2 through Systems Manager. EC2 environments that explicitly select Kamal run Saleor and its dependencies with Compose and deploy the storefront separately. Dev selects Kamal and production selects Compose.

Kamal health-checks the candidate before switching the storefront origin at `127.0.0.1:3000` and keeps two stopped containers for rollback. The storefront joins Saleor's private Docker network, mounts the invoice credentials directory read-only, and writes to the environment's CloudWatch log group.

## Deploy a release

Once the backend release is active, connect to the target EC2 instance through Systems Manager and run:

```bash
sudo /usr/local/sbin/terrahorse-deploy-storefront release-SHORT_SHA-RUN_ID
```

The same command reads the host's Terraform-provisioned settings and Parameter Store namespace in every Kamal environment. It checks the instance role and configured endpoints, then deploys `ENVIRONMENT-storefront-SHORT_SHA-RUN_ID`. Kamal requires the image's `service` label to match the configured service name, such as `terrahorse-dev-storefront`. The pinned upstream controller uses SSHKit's local backend through the host Docker socket and runs with networking disabled.

Confirm that the target storefront's `/health` reports the selected release and check a real product. The dev invoice verification requires that same storefront release to be active. If it ran before the storefront deploy, rerun it after the version check.

To restore an older storefront, run the same command with its release identifier. The immutable image can be pulled again from ECR.
