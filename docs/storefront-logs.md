# Hosted storefront log retention

The Terraform-managed dev and production storefronts send their application and
request logs to CloudWatch Logs in Stockholm. Each environment has its own log
group, `/terrahorse/dev/storefront` or `/terrahorse/prod/storefront`. CloudWatch
keeps logs for two years (731 days). Each container gets its own stream, and
removing the container leaves its stream available. Keep log-reading access
restricted to operators.

Docker uses its `awslogs` driver with a bounded non-blocking buffer. During an
extended CloudWatch interruption the buffer can fill and skip logs while the
storefront continues serving traffic.

## Verify the rollout

The Kamal storefront uses its environment's log group from the first deploy.

In each active environment, send a GET to the storefront's `/lt` page with a
unique `X-Request-Id` and find that ID in the corresponding log group. After the
next deployment, repeat with a different ID and verify both records remain
available in separate streams.

## Run the dashboard in Docker

Start Docker Desktop, then run this from the repository root. Stop any
standalone dashboard before starting the container with the same cache.

```bash
scripts/storefront-logs-docker.sh up
```

Open [the local dashboard](http://127.0.0.1:8765/) to read cached reports. To
enable **Sync from CloudWatch**, load a temporary session using the Mac's AWS
CLI v2 and `lapkritinis-admin` aws-vault profile.

```bash
scripts/storefront-logs-docker.sh login
```

Complete MFA in the terminal if prompted, then choose an environment and dates
and click **Sync from CloudWatch**. The temporary session lives in the
container's memory-backed filesystem. Run `login` again when the AWS session
expires or the container restarts. The Mac's keychain stays on the Mac.

**Load local report** reads the cached records without contacting AWS.
Syncing the same dates again picks up newly arrived events and skips duplicates.
Dates are inclusive in Europe/Vilnius time. The container uses the existing
DuckDB file at `~/Library/Application Support/TerraHorse/storefront-logs.duckdb`
on macOS. Stop the container with `scripts/storefront-logs-docker.sh down`.
The cache stays on your Mac.

## Run a standalone report

The original command prints a Markdown report from CloudWatch for a specific
date range. Install DuckDB in a Python environment to run it outside Docker.

```bash
analyzer_env=$(mktemp -d)
python3 -m venv "$analyzer_env"
"$analyzer_env/bin/python" -m pip install 'duckdb>=1.4,<2'
"$analyzer_env/bin/python" scripts/analyze-storefront-logs.py \
  --environment dev --from 2026-12-08 --to 2026-12-11
```

Pass `--web` to run the dashboard directly from that environment, or add
`--database /path/to/storefront-logs.duckdb` to choose another dashboard cache.

The report shows referrer hosts and missing referrers on successful content-page
requests, slow pages with sample size and latency percentiles, HTTP and
application errors, and checkout and payment events. An observed referrer is a
request signal. Requests can come from automated clients and testing. An absent
referrer leaves the source unknown. The access logs do not include campaign query
values.

Checkout milestones count distinct checkouts with a corresponding event within
the selected dates. A checkout can appear in more than one outcome, and checkouts
that span the date boundary can show only some stages. The report also shows
shipping choices and counts events that lack a checkout reference. Use Saleor to
confirm paid orders.

In **Checkout journeys**, choose one of the most recent 100 checkouts with
activity in the loaded date range. The timeline shows the first recorded page
and its referrer host, successful storefront page requests, and cart, checkout
and payment events. Cart entries include the product, variant and resulting
quantity when logged. A missing referrer leaves the source unknown. A TerraHorse
referrer means the first recorded page followed another page on the site.

A checkout's page history requires a commerce action and an access record with
the same journey reference and request ID. The page timeline ends at the last
confirmed action for that browser journey and is cut off at neighboring
checkouts that share the same journey. The selected dates and available logs
limit what you can see. Sync previously downloaded dates again after updating
the dashboard to backfill journeys. If a checkout spans several days, sync those
days together so both the browsing and the matching commerce requests are
available. Once synced, journey views work offline.

Raw CloudWatch messages stay in memory. The local database stores the fields
needed for reporting, event IDs for deduplication, and locally re-keyed checkout
and linked journey references. IPs, referrer paths and queries, user agents,
raw correlation values, and customer identifiers are excluded from the stored
records. The storefront's functional journey cookie supports checkout
diagnostics under the [storefront logging contract](https://github.com/ruduo-net/terrahorse-web/blob/main/docs/app-runtime-contract.md).
