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
"$analyzer_env/bin/python" scripts/analyze-storefront-logs.py \
  --environment dev --from 2026-12-08 --to 2026-12-11
```

Choose `dev` or `prod`. Both dates are inclusive in Europe/Vilnius time. The
script reads all CloudWatch pages in the date range. Redirect stdout to a file
in your system temporary directory if you want to keep the Markdown report.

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

The script keeps raw CloudWatch messages in memory and stages only the fields
needed for the report. It replaces checkout references with temporary numbers
before writing the intermediate file and removes the file at the end. IPs,
referrer paths and queries, user agents, and customer and journey identifiers
are excluded from the projection. The storefront's functional journey cookie is
for operational correlation under the [storefront logging contract](https://github.com/ruduo-net/terrahorse-web/blob/main/docs/app-runtime-contract.md).
