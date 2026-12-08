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

After applying Terraform, check that the `terrahorse-dev-storefront-logs` and
`terrahorse-prod-storefront-logs` Systems Manager associations succeed on their
respective running hosts. The existing dev host picks up the logging driver on
its next Compose reconciliation. The dev Kamal deployment uses the same log
group once Terraform has provisioned it and Kamal starts a new container. A
production host picks up the logging driver on first launch or the next
production storefront deployment.

In each active environment, send a GET to the storefront's `/lt` page with a
unique `X-Request-Id` and find that ID in the corresponding log group. After the
next deployment, repeat with a different ID and verify both records remain
available in separate streams.
