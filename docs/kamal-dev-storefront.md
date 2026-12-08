# TerraHorse dev storefront deployments with Kamal

GitHub Actions publishes the immutable ARM64 storefront image to ECR and sends the backend release to EC2 through Systems Manager. The replacement dev EC2 host runs Saleor and its dependencies with Compose. Once that backend release is active, deploy its matching storefront image from a Session Manager shell on the instance.

Kamal health-checks the candidate before switching the storefront origin at `127.0.0.1:3000`. It keeps two stopped containers for rollback. The storefront joins Saleor's private Docker network, mounts the invoice credentials directory read-only, and sends logs to `/terrahorse/dev/storefront`.

## Deploy a release

Connect to the replacement dev instance through Systems Manager in `eu-north-1` and run the command on EC2.

```bash
sudo /usr/local/sbin/terrahorse-deploy-dev-storefront release-SHORT_SHA-RUN_ID
```

The command refreshes the storefront environment from Parameter Store and deploys the corresponding `dev-storefront-SHORT_SHA-RUN_ID` image. The pinned upstream Kamal controller runs Docker commands through SSHKit's local backend. The controller uses the host Docker socket and runs with networking disabled. The host's standard SSH service is masked.

Confirm that `https://dev.terrahorse.lt/health` reports the selected release and check a real product. The existing GitHub invoice verification requires that same storefront release to be active. If it ran before the storefront deploy, rerun it after the version check.

To restore an older storefront, run the same command with its release identifier. The immutable image can be pulled again from ECR.
