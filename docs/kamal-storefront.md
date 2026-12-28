# TerraHorse EC2 deployments with Kamal

Kamal deploys the storefront and optional shipment role from one immutable
ECR image. Saleor, its worker and Dashboard, PostgreSQL, Valkey, the origin proxy
and cloudflared are accessories with independent updates. Both EC2 environments
use the same host configuration. Terraform selects optional app roles per environment.

The HTTPS origin for each shop comes from its storefront hostname in
`aws/cloudflare.tf`. Terraform uses that origin for localized links, Saleor's
storefront URL and Montonio payment callbacks. Set `PAYMENT_CALLBACK_ORIGIN`
in the environment's configuration only when notifications must go to a different
public HTTPS origin. If you change that origin, update the existing host's pinned
endpoint before deploying with the new setting.

Set `MONTONIO_MODE` to `sandbox` or `production` in `aws/ec2-parameters.tf`
and use credentials for that mode. Terraform derives the payment and shipping
URLs together in `aws/ec2-apps.tf`. Checkout uses the shipping origin for pickup
points. The shipment role uses the same origin with `/api/v2` appended.
Both roles check the mode and both URLs against the host settings before
replacing any environment files.

Kamal reads `/terrahorse/<environment>/ec2/config` once per render from AWS
Systems Manager Parameter Store. Every selected service uses that same snapshot
of the non-secret settings from `aws/ec2-parameters.tf`. Each role still fetches
only its required secrets. While holding the deployment lock, Kamal stages all
selected environment files in a private directory. If any read or validation
fails, the previous files stay in place. After validation, Kamal replaces each
file individually.

Terraform provisions the renderer on new hosts. Before applying a launch
template update, follow [Replace a host](#replace-a-host). If updating a host
in place, update the SSM configuration first. Before the next release, refresh
the `endpoints` in `/etc/terrahorse/kamal/storefront.json` from Terraform, including
`MONTONIO_MODE` and both derived URLs. Old pins reject a changed shipping origin.
Then install `kamal/runtime-env.jq` at `/etc/terrahorse/kamal/runtime-env.jq`
before updating `/usr/local/sbin/terrahorse-render-kamal-env` from
`scripts/render-kamal-env.sh`. Run
`python3 scripts/render-kamal-env.test.py` to check rendering with local fixtures.

## Optional storefront apps

`aws/ec2-apps.tf` derives the SSM configuration and Kamal settings from three
independent flags in `aws/ec2-locals.tf`. Dev enables all three. Production
currently enables none.

- `enable_shipment_operator` selects the shipment role and its routes. It uses
  the Dashboard API URL as its public Saleor endpoint and connects to Saleor
  privately through the storefront's API endpoint.
  Supply a verified store UUID in `montonio_shipping_store_ids` for each
  deployment using [automatic tracking](shipment-dev.md#tracking-and-fulfillment).
- `enable_invoices` gives the web container its invoice bucket and read-only
  credential mount. Bucket creation alone does not activate invoicing.
  Hosted [invoice credentials](invoice-dev.md) and app support remain dev-only.
- `enable_customer_accounts` selects [email sign-in and profiles](#customer-accounts)
  for the web container.

Before changing selections, check the host settings and origin ports, provider
endpoints and credentials. The web repository's dev release workflow separately
reconciles invoices. Coordinate that step before disabling invoicing.

Run `python3 scripts/storefront-apps.test.py` to check all eight combinations
with Terraform and jq using synthetic configuration.

## Customer accounts

Before enabling accounts, an administrator must provision two SSM `SecureString`
parameters under `/terrahorse/<environment>/ec2/`. Set `SALEOR_ACCOUNT_APP_TOKEN`
to the token of a dedicated Saleor app with only `MANAGE_USERS`. Set
`ACCOUNT_HMAC_KEY` to a unique random key of at least 32 characters per environment.
Keep both values out of Terraform, command output and logs.

When enabled, Terraform sets `account_redis_url` to `redis://cache:6379/3` in
Kamal's host settings. The storefront renderer supplies the two secrets,
`CUSTOMER_ACCOUNTS_ENABLED=true` and `ACCOUNT_REDIS_URL` to the web role only.
Account codes use the existing SMTP relay. Google sign-in and SMS verification
remain disabled.

On an existing host with the current renderer, add `account_redis_url` with
the value above to `/etc/terrahorse/kamal/storefront.json` and deploy through
the release pipeline.
To disable accounts, set `enable_customer_accounts` to `false` for future hosts,
remove `account_redis_url` from the existing host settings and deploy again.

## Storefront HSTS trial

Cloudflare sets `Strict-Transport-Security: max-age=2592000` on HTTPS
responses for `dev.terrahorse.lt` and `terrahorse.lt`. Each rule matches one
exact hostname. An HTTPS response renews the browser policy for that host for
30 days.

Terraform imports the zone's existing `http_response_headers_transform` ruleset.
On first adoption, review a full plan. It should import the existing ruleset,
keep the E2E `X-Robots-Tag: noindex, nofollow` rule first with its existing
reference, and append the two storefront HSTS rules.

After applying, check each hostname's public HTTPS response for a single
`Strict-Transport-Security: max-age=2592000` header. To end the trial on one host,
serve `max-age=0` over HTTPS to clear the policy for returning browsers.
If the header is removed, an existing policy expires 30 days after the browser
last received the 30-day header.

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
The origin proxy only joins Kamal's proxy network. The shipment role reaches
Saleor and Valkey on a separate network with no PostgreSQL attachment.

## Replace a host

Dev and production use the same rolling refresh policy. When Terraform changes
a group's launch template version, Auto Scaling replaces its running host.
Plan for downtime while the old host releases the EBS volume and the new host
attaches it and recovers the services.

For an Alpine database, also complete the [PostgreSQL migration](#move-an-existing-postgresql-19-cluster-to-chainguard)
before applying this change.

Before stopping a working host or applying a change that could refresh it,
pause releases and run this check on the **current host**. Use the previous
verified deployment for this target as the rollback release.

```sh
sudo /usr/local/sbin/terrahorse-deploy --check-recovery release-SHORT_SHA-RUN_ID
```

The check reads the mounted volume's release record and looks up both exact
Kamal image tags in ECR under the deployment lock. Omit the argument only
when there is no previous deployment. It changes no services or release records.
If either lookup fails, leave the host running. Restore a verified release
through the deployment pipeline and repeat the check. Repeat it also if
another release ran before replacement.

An existing instance keeps its installed scripts. For an older host, run the
reviewed `scripts/deploy.sh` from this repository on the host with
`sudo bash scripts/deploy.sh --check-recovery release-SHORT_SHA-RUN_ID`.

After applying, monitor the instance refresh and verify the recovered services
before resuming releases. Terraform can finish while recovery is still running.

On first boot, cloud-init verifies the mounted volume and starts Docker. It runs
`terrahorse-deploy --recover` up to three times. Recovery checks the recorded
image again before starting accessories or running migrations. It requires the existing
PostgreSQL 19 cluster and uses the same Kamal configuration as regular deployments.
It waits for PostgreSQL and Valkey, runs Saleor migrations, checks GraphQL, starts
the worker, Dashboard and origins, and waits for invoice credentials when enabled.
It opens the tunnel after local app checks pass and verifies the public release.

Each deployment records its release atomically in
`/opt/terrahorse/data/<service>.release` after the selected app roles and assets
pass their local checks. This file records the host release independently of
subsequent CI steps such as invoice reconciliation.

The `terrahorse` repository expires only untagged images more than seven days
past their push date. Removing the last tag from an older image can make it
eligible immediately. Tagged builds accumulate storage because ECR cannot
see deployment records on EBS. The policy cannot restore expired images.
Before any manual cleanup, account for every target, including stopped hosts.
Keep the recorded release, any recovery seed and the previous verified release
for each target, including the base and target-specific images. If any record
is unavailable or a release is in progress, defer cleanup. The separate
`terrahorse-release` bundle policy does not govern host recovery.

Both environments read the recorded release from EBS. Leave `recovery_seed`
unset (`null`) unless adopting a volume that predates release recording.
For that first recovery only, use the exact previously verified release and
clear the seed after success. An invalid record stops recovery. With no
record or seed, a fresh environment waits for explicit activation.

Check `cloud-init status --long` and `/var/log/cloud-init-output.log` over SSM.
After correcting a failed prerequisite, retry with
`sudo /usr/local/sbin/terrahorse-deploy --recover`. The command reuses running
accessories and a healthy app at the expected version. If a release was
interrupted, rerun its deployment job to finish the pipeline checks.

## Move an existing PostgreSQL 19 cluster to Chainguard

Complete this **before applying the host change** in each environment with an existing
release. Allow downtime. Alpine and Wolfi sort some text differently. Restore logically
so PostgreSQL builds fresh indexes. Keep the original `19/docker` directory intact.
A new environment with no data follows [First activation](#first-activation).

1. Follow [Replace a host](#replace-a-host) through the recovery check. Confirm a
   tested backup and space on the data volume for both clusters and restore WAL.
   Verify the source is PostgreSQL 19, the target is at least the source minor version,
   and all installed extensions are available. This procedure assumes `saleor` is the
   only application database and owner, with no extra roles or tablespaces.
2. On the old host, set `image` to the exact `db.image` digest in the incoming
   `kamal/storefront.yml`. Pull it before downtime. Pause releases and stop the
   tunnel, apps, Saleor API and worker. Drain all database clients and keep writes
   stopped through host replacement. Leave the old database running for the dump.
3. Run in a root Bash session on that host. The staging container uses the existing
   database environment file and has no external network.

```bash
set -euo pipefail
mountpoint -q /opt/terrahorse/data
root=/opt/terrahorse/data/postgres/19
service=$(jq -er .service /etc/terrahorse/kamal/storefront.json)
db="$service-db"
test "$(docker inspect -f '{{.State.Running}}' "$db")" = true
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/postgresql"}}{{.Source}}{{end}}{{end}}' "$db")" = /opt/terrahorse/data/postgres
test "$(cat "$root/docker/PG_VERSION")" = 19
test ! -e "$root/chainguard"
test ! -e "$root/staging"
mkdir -m 0700 "$root/staging"
docker run -d --name pg-restore --network none --env-file /run/terrahorse-kamal/db.env \
  -v "$root/staging:/var/lib/postgresql/data" "$image"
for i in {1..60}; do
  docker exec pg-restore pg_isready -h 127.0.0.1 -U saleor -d saleor && break
  sleep 2
done
docker exec pg-restore pg_isready -h 127.0.0.1 -U saleor -d saleor
docker exec "$db" pg_dump -Fc -U saleor -d saleor |
  docker exec -i pg-restore pg_restore --single-transaction --exit-on-error -U saleor -d saleor
docker exec pg-restore vacuumdb -U saleor -d saleor --analyze-only
```

Compare row counts for migrations, products, orders and accounts, installed extensions
and index validity on both databases. If any step fails, stop here. Leave the target
unpublished, investigate and resume the original services if aborting. After verification,
stop the staging server and publish the directory on the same filesystem.

```bash
docker stop -t 90 pg-restore
docker rm pg-restore
test "$(cat "$root/staging/PG_VERSION")" = 19
test ! -e "$root/chainguard"
mv -T "$root/staging" "$root/chainguard"
```

Apply through the normal Terraform workflow and verify recovery, catalog searches,
checkout and worker health. The new host mounts `19/chainguard` at
`/var/lib/postgresql/data`. Recovery stops if this cluster is missing.

Before any writes to the new database, roll back with the previous host configuration
and original data. Once the new cluster has accepted writes, freeze writers again
and reverse the logical restore into a fresh Alpine cluster. Verify it before routing
traffic. Never resume writes to an out-of-date copy.

## First activation

For a new environment without an existing release, wait for cloud-init to
mount the data volume and prepare the host. Boot the accessories in order.
The database and tunnel can each be started or updated independently.
Confirm PostgreSQL is ready before starting Saleor.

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

Verify public storefront health, a real product, Saleor GraphQL, and Dashboard.
If shipment is enabled, verify the role and its linked JavaScript asset.
Confirm a subsequent release leaves the accessory container IDs unchanged.

## Production activation

Production is configured with zero desired instances and `PROD_DEPLOY_ENABLED=false`.
Provision the host through a manual Terraform apply when production activation
is approved. Boot the accessories and migrate Saleor before running the first
guarded production release.

On a fresh Saleor database, provision the Dashboard administrator and the
production commerce and catalog apps. The protected production workflow
requires `SALEOR_CATALOG_APP_TOKEN` in the `aws-prod` GitHub Environment.
Verify the endpoints and credentials before enabling the release workflow with
a separate Terraform apply.

After the guarded production release, verify catalog changes on the production
storefront.
