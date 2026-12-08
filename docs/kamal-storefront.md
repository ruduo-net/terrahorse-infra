# TerraHorse EC2 deployments with Kamal

Kamal deploys the storefront, Product Editor and shipment as roles of one immutable
ECR image. Saleor, its worker and Dashboard, PostgreSQL, Valkey, the origin proxy
and cloudflared are accessories with independent updates. Terraform selects
the deployment mode and optional roles per environment. Production selects Compose.

## On the instance

Connect through Systems Manager and use the pinned upstream CLI from the host.

```sh
sudo kamal version
sudo kamal app details
sudo kamal accessory details all
sudo kamal accessory logs saleor-api
```

The controller uses the local Docker socket and SSHKit's local backend. The host
keeps SSH masked. The upstream interactive exec and log-follow modes use SSH.
For a local interactive session, use Docker directly after identifying the container
with Kamal.

GitHub Actions passes the immutable release to the host over SSM Run Command.
The same entry point works from an EC2 shell and verifies all selected app roles
and the shipment asset origin.

```sh
sudo /usr/local/sbin/terrahorse-deploy release-SHORT_SHA-RUN_ID
```

To restore a prior app release, use its ECR release identifier with the same command.
An app deploy leaves all accessory containers running. Update an individual
accessory explicitly, for example `sudo kamal accessory reboot tunnel`. The attached
EBS volume holds PostgreSQL, Valkey, media, and the private Saleor TLS certificate.
The origin proxy only joins Kamal's proxy network. Product Editor and shipment
reach Saleor and Valkey on a separate network with no PostgreSQL attachment.

## Replace the dev host

1. Merge the Web dispatcher change that selects Kamal from `EC2_DEPLOYER`. Review
   the infra plan and apply Terraform manually. Keep deployment runs out of the
   window between apply and the new host becoming ready.
2. Replace the dev host and wait for cloud-init to attach and mount the existing EBS
   volume. Leave the old host stopped during the EBS handoff. The new launch
   includes Kamal and leaves the legacy reconciler and timer out of user data.
3. On the new host, boot the accessories in order. Confirm PostgreSQL is ready
   before starting Saleor. The data volume retains the existing database and
   Dashboard users.

```sh
sudo kamal accessory boot db
sudo kamal accessory exec db --reuse 'pg_isready -U saleor -d saleor'
sudo kamal accessory boot cache
sudo kamal accessory boot saleor-api
sudo kamal accessory exec saleor-api --reuse 'python3 manage.py migrate --noinput'
sudo kamal accessory boot saleor-worker
sudo kamal accessory boot dashboard
sudo kamal accessory boot origins
sudo /usr/local/sbin/terrahorse-deploy release-SHORT_SHA-RUN_ID
sudo kamal accessory boot tunnel
```

4. Verify public storefront health, a real product, Saleor GraphQL, Dashboard,
   Product Editor, shipment and the shipment asset URL. Run a protected Web release
   and confirm the SSM result and invoice job. Check that the release left the
   accessory container IDs unchanged.
5. After verification, delete the dev `deploy/desired`, `deploy/deployment` and
   `deploy/status` Parameter Store entries. They were created by the old
   deployment workflow and reconciler. The production Compose path still uses
   its own coordination keys.
