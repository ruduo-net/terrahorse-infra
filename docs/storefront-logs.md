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

## Analyze a date range locally

Use AWS CLI v2 and the `lapkritinis-admin` aws-vault profile. Install DuckDB in an
isolated Python environment.

```bash
analyzer_env=$(mktemp -d)
python3 -m venv "$analyzer_env"
"$analyzer_env/bin/python" -m pip install 'duckdb>=1.4,<2'
"$analyzer_env/bin/python" scripts/analyze-storefront-logs.py --web
```

Open [the local dashboard](http://127.0.0.1:8765/). Choose an environment and
dates, then select **Sync from CloudWatch**. If aws-vault prompts for MFA,
complete it in the terminal running the dashboard.

**Load local report** reads the cached records without contacting AWS.
Syncing the same dates again picks up newly arrived events and skips duplicates.
Dates are inclusive in Europe/Vilnius time. On macOS, the private DuckDB file is
`~/Library/Application Support/TerraHorse/storefront-logs.duckdb`. Use
`--database /path/to/storefront-logs.duckdb` to choose another file.

The original command still prints a Markdown report from CloudWatch for a
specific date range.

```bash
"$analyzer_env/bin/python" scripts/analyze-storefront-logs.py \
  --environment dev --from 2026-12-08 --to 2026-12-11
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

Raw CloudWatch messages stay in memory. The local database stores the fields
needed for reporting, event IDs for deduplication, and locally keyed checkout
references for counting distinct checkouts across syncs. IPs, referrer paths
and queries, user agents, and customer and journey identifiers are excluded
from the stored records. The storefront's functional journey cookie is
for operational correlation under the [storefront logging contract](https://github.com/ruduo-net/terrahorse-web/blob/main/docs/app-runtime-contract.md).
