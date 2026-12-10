# TerraHorse EC2 deployments with Kamal

Kamal deploys the storefront, Product Editor and shipment as roles of one immutable
ECR image. Saleor, its worker and Dashboard, PostgreSQL, Valkey, the origin proxy
and cloudflared are accessories with independent updates. Both EC2 environments
use the same host configuration. Terraform selects optional app roles per environment.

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

## Product preview framing

Storefronts with a Product Editor receive its URL and the Saleor Dashboard URL
from the environment's SSM configuration. The preview loads inside both origins.
Verify it from the Dashboard after deploying a framing change.

## Host settings updates

Terraform publishes the public storefront settings in the SSM String parameter
`/terrahorse/<environment>/kamal/storefront-settings`. Cloud-init installs the
release tools on new hosts. An environment-specific Systems Manager State
Manager association installs the same tools on existing hosts. After the first
apply, check that the association succeeded for each running host.

A release fetches the settings under the deployment lock before selecting its
image tag or rendering container environment files. The host checks its instance
role and the parameter's environment and validates the settings before replacing
`/etc/terrahorse/kamal/storefront.json` atomically. An unchanged file keeps its
inode. A fetch or validation failure stops the release and preserves the previous
file. Credentials continue to use their existing protected parameters.

To change the public settings, update Terraform and apply it. The next deployment
picks up the new values. To roll back a settings change, restore the previous
Terraform values, apply and deploy again.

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

## Start a new host

Apply Terraform manually and wait for cloud-init to attach and mount the
environment's EBS volume. When replacing a host, stop the old instance before
moving the volume. The existing PostgreSQL and Valkey data and Saleor TLS
certificate stay on that volume.

Boot the accessories in order. The database and tunnel can each be started or
updated independently. Confirm PostgreSQL is ready before starting Saleor.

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
For environments with Product Editor or shipment enabled, verify those roles
and the linked shipment asset too. Confirm a subsequent release leaves the
accessory container IDs unchanged.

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
