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

## Start the dashboard on a Mac

Double-click `scripts/storefront-logs.command` in Finder or run it from the
repository root.

```bash
./scripts/storefront-logs.command
```

The launcher uses Python 3.14 (`brew install python@3.14` if needed). On the
first run it installs DuckDB in an isolated environment under your Mac's
Library/Caches folder. Leave the Terminal window open while you use the
[local dashboard](http://127.0.0.1:8765/). Press **Control-C** there to stop it.

Pick an environment and dates, then click **Sync from CloudWatch**. The
dashboard uses the Mac's AWS CLI v2 and the `lapkritinis-admin` aws-vault
profile. Complete MFA in the launcher's Terminal window if prompted.

**Load local report** works offline. Dates are inclusive in Europe/Vilnius time.
Syncing the same dates again picks up newly arrived events and skips duplicates.
The DuckDB cache is at
`~/Library/Application Support/TerraHorse/storefront-logs.duckdb`. Pass
`--database /path/to/storefront-logs.duckdb` to the launcher to use another file.

## Run a standalone Markdown report

After running the launcher once, you can use its Python environment to print a
Markdown report for a specific date range.

```bash
"$HOME/Library/Caches/TerraHorse/storefront-logs-venv/bin/python" \
  scripts/analyze-storefront-logs.py --environment dev --from 2026-12-08 --to 2026-12-11
```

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
