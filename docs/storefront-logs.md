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
For a running production Compose host, check the
`terrahorse-prod-storefront-logs` Systems Manager association.

In each active environment, send a GET to the storefront's `/lt` page with a
unique `X-Request-Id` and find that ID in the corresponding log group. After the
next deployment, repeat with a different ID and verify both records remain
available in separate streams.
