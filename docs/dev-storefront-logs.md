# Dev storefront log retention

The hosted dev storefront sends its existing stdout and stderr logs to
[`/terrahorse/dev/storefront`](https://eu-north-1.console.aws.amazon.com/cloudwatch/home?region=eu-north-1#logsV2:log-groups/log-group/$252Fterrahorse$252Fdev$252Fstorefront)
in CloudWatch Logs. CloudWatch keeps logs for two years (731 days). Each
storefront container gets its own stream, and removing the container leaves
its stream available.
Keep log-reading access restricted to operators.

The dev host uses Docker's `awslogs` driver with a bounded non-blocking buffer.
During an extended CloudWatch interruption the buffer can fill and skip logs
while the storefront continues serving traffic.

## Verify the rollout

After applying Terraform, check that the `terrahorse-dev-storefront-logs` SSM
association succeeded on the dev host. The next ordinary reconciliation
recreates the storefront to apply the logging driver.

Send a GET to `https://dev.terrahorse.lt/lt` with a unique `X-Request-Id` and
find that ID in CloudWatch. After the next dev deployment, repeat with a
different ID and verify both records remain available in separate streams.
