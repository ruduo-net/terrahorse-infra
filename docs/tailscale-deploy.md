# Tailscale SSH for Kamal releases

The web workflow still delivers releases through SSM Run Command. This phase
prepares the hosts and the trusted runner without selecting a new transport.
Parameter Store, invoice reconciliation and operator access stay on Systems
Manager. The existing deploy role retains its SSM shell permissions during
migration. Review those permissions when retiring Run Command.

## Establish trust

1. The locals in [aws/tailscale.tf](../aws/tailscale.tf) enable the account-wide
   [AWS token issuer](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_providers_outbound.html)
   independently of host enrollment. With an empty deployment map, the first
   rollout creates only the issuer. Use the `outbound_identity_issuer` output
   to configure trust. Keep the issuer enabled through rollback.
2. Merge the entries from [the policy fragment](tailscale-deploy.hujson) into the
   intended tailnet. Check all existing ACLs, grants and SSH rules for broader
   access. Remove overlapping wildcard access and run the included policy tests
   before enrolling devices. Only the matching deployment tag should reach the
   host on TCP 22 as `th-deploy`. No PR runner or human account needs these tags.
3. Configure two [federated identities](https://tailscale.com/docs/features/workload-identity-federation)
   per environment with only Auth Keys write, the single indicated tag and
   the generated audience `api.tailscale.com/<client-id>`. Replace `ENV` below
   with the selected environment name, for example `dev`.

| Identity | Issuer | Exact subject | Tag |
| --- | --- | --- | --- |
| Host | AWS issuer output | `arn:aws:iam::462432303731:role/terrahorse-ec2-ENV` | `tag:terrahorse-ENV-host` |
| Job | `https://token.actions.githubusercontent.com` | `repo:ruduo-net@166593019/terrahorse-web@1297533275:environment:aws-ENV` | `tag:terrahorse-ENV-deploy` |

On the job identity require both `ref=refs/heads/main` and
`workflow_ref=ruduo-net/terrahorse-web/.github/workflows/ci-cd-aws.yaml@refs/heads/main`.
Verify the subject against the environment's current OIDC configuration.
Keep the deployment environment and promotion guards in the workflow.

## Enroll and verify

Start with one environment. Edit `tailscale_deployments` in the same locals
block using the two public client IDs. No SSH private key, reusable auth key
or OAuth secret is required.

```hcl
tailscale_deployments = {
  dev = { enabled = true, host_client_id = "HOST_ID", runner_client_id = "RUNNER_ID" }
}
```

[State Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-state-manager-targets-and-rate-controls.html)
runs the enrollment document on matching instances, including replacements.
It waits for cloud-init and checks the instance role before installing the
signed Amazon Linux 2023 package. Tailscale uses the EC2 role to request a
five-minute token. The tagged host is preauthorized, persists its node identity
on the instance root volume and keeps the OS SSH daemon masked. The security
group stays closed to inbound connections. Expect relayed traffic over HTTPS.

Check the association execution for the current EC2 instance and confirm the
online device `terrahorse-ENV-host-INSTANCE_ID` has only its host tag. An empty
ASG has no host to verify. Retire stale devices in Tailscale after replacement.
Updating the association restarts tailscaled, so wait for any active deployment.

Rebuild and recreate only the idle `deployment-runner` service using the
[runner maintenance procedure](pr-runner.md). Preserve its registration volume.
The image includes OpenSSH and Tailscale. It starts no permanent tailnet node.

## Workflow contract for the next phase

- Treat the GitHub environment variable `TAILSCALE_CLIENT_ID` as public configuration.
  Keep transport selection separate until the probe succeeds.
- Use a private job directory, userspace networking, in-memory state and a private
  socket for tailscaled. Use the job's GitHub OIDC token, the generated audience
  and only the deployment tag for an ephemeral node. Stop the daemon and remove
  temporary state on exit. Use the same protocol on GitHub-hosted Linux.
- Resolve exactly one running EC2 target as today, then exactly one online
  Tailscale peer matching its full hostname and host tag. Use `tailscale ssh`
  with that peer's Tailscale IP for [host key verification](https://tailscale.com/docs/features/tailscale-ssh).
  Send `probe INSTANCE_ID` as `th-deploy` and require `Ready on INSTANCE_ID`.
- Only the protected release job may send `deploy INSTANCE_ID release-SHORT_SHA-RUN_ID`.
  The login shell checks the target, streams selected Kamal commands, timings and
  health errors, and preserves the exit status. It discards raw arguments and
  container logs. Never replay a failed or disconnected release automatically
  through SSM. Verify the active release first.

## Retire access

Return the workflow to SSM and revoke the deployment grants and federated identities.
Keep the environment entry with `enabled = false` for one infrastructure rollout.
Check the association on each host to confirm the sudo rule is gone and tailscaled
is stopped and disabled. Remove any remaining device in Tailscale, then remove the
entry. Deleting the association alone leaves a registered device active. The
disabled package, restricted user and unbuffered Kamal output may remain on disk.
