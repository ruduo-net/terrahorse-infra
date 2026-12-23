# Tailscale SSH for Kamal releases

The web workflow still delivers releases through SSM Run Command. This phase
prepares the hosts and the trusted runner without selecting a new transport.
Parameter Store, invoice reconciliation and operator access stay on Systems
Manager. The existing deploy role retains its SSM shell permissions during
migration. Review those permissions when retiring Run Command.

## Bootstrap ruduo.net once

1. Apply [the AWS root](../aws/tailscale.tf) with `tailscale_enrollment = {}`.
   Keep the account-wide [AWS issuer](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_providers_outbound.html)
   enabled through rollback. Read its URL with
   `aws-vault exec lapkritinis-admin -- terraform -chdir=aws output -raw outbound_identity_issuer`.
2. In [Access controls](https://console.tailscale.com/admin/acls) on `ruduo.net`,
   add `"tag:terrahorse-terraform": []` under the existing `tagOwners`.
   Preserve the other entries. Never assign this tag to a device or grant it SSH.
3. In [Trust credentials](https://console.tailscale.com/admin/settings/trust-credentials),
   create an [OpenID Connect identity](https://tailscale.com/docs/features/workload-identity-federation)
   using that issuer, the exact subject `arn:aws:iam::462432303731:role/admin-role`,
   the generated audience and only `tag:terrahorse-terraform`. Grant write access
   to Federated identities, Auth Keys and Policy File. Include the required
   [dependent scopes](https://tailscale.com/docs/reference/trust-credentials)
   `devices:posture_attributes` and `devices:core:read`. This authorizes the
   operator role to edit the **entire tailnet policy**. Keep it separate from
   EC2, the release job and PR runners.
4. Set `terraform_client_id` to the public client ID in a private
   `tailnet/override.tf` locals block. The [provider](../tailnet/provider.tf)
   uses the operator's AWS session to request a five-minute token. Keep the
   AWS and tailnet states separate. Neither an SSH key nor a client secret is needed.

## Review and adopt the shared policy

Run Terraform from the repository root with the usual operator session.

```sh
aws-vault exec lapkritinis-admin -- terraform -chdir=tailnet init
aws-vault exec lapkritinis-admin -- terraform -chdir=tailnet plan
```

With the initial empty deployment set and review hash, expect only new
outputs. After applying that discovery plan, save a private copy for review
in a worktree outside synced folders.
The encrypted tailnet state and any local plans contain the complete policy.

```sh
umask 077
aws-vault exec lapkritinis-admin -- terraform -chdir=tailnet output -raw policy_snapshot > tailnet/ruduo.hujson
aws-vault exec lapkritinis-admin -- terraform -chdir=tailnet output -raw policy_sha256
```

Copy this snapshot to `tailnet/ruduo.hujson.tftpl`. Preserve existing rules,
comments and the Terraform owner tag. Escape any literal `${` and `%{` in the
original as `$${` and `%%{`. Insert `${tagOwners}` inside the tagOwners object
and `${grants}`, `${ssh}`, `${tests}` and `${sshTests}` inside their respective
arrays. Add missing sections and put each placeholder last, separated from
existing entries by a comma. These placeholders
insert [the TerraHorse fragment](tailscale-deploy.hujson), including cross-environment
denial tests. Review wildcard access and resolve overlaps before proceeding.
Only the matching deployment tag should reach a host on TCP 22 as `th-deploy`.

Add the reviewed snapshot's SHA-256 and the selected deployments to the
same ignored `tailnet/override.tf`. Keep the private template and locals
available to authorized operators outside Git.

```hcl
locals {
  terraform_client_id    = "PUBLIC_ID"
  reviewed_policy_sha256 = "REVIEWED_SHA256"
  deployments            = toset(["dev"])
}
```

The [provider](https://registry.terraform.io/providers/tailscale/tailscale/latest/docs/resources/acl)
replaces the entire policy on update. Review the rendered diff privately
before applying. Run the following in a private terminal with `umask 077`.

```sh
set -o pipefail
echo 'base64encode(local.policy)' | aws-vault exec lapkritinis-admin -- terraform -chdir=tailnet console | jq -r . | base64 --decode > tailnet/ruduo.hujson.rendered
diff -u tailnet/ruduo.hujson tailnet/ruduo.hujson.rendered
```

The plan should import the existing policy, validate the tests and create
two identities and one String parameter per selected deployment. Avoid
concurrent edits between plan and apply. Before further changes, get the
latest policy from Access controls or use a reviewed Terraform refresh-only
apply. The snapshot output can predate an update. Reconcile any changes in
the template and update the reviewed hash. Keep the placeholders in place
of previously generated rules to avoid duplicate entries.

## Deployment identities

[Terraform](../tailnet/identities.tf) grants each identity only Auth Keys write
with its single tag and generated audience `api.tailscale.com/<client-id>`.

| Identity | Issuer | Exact subject | Tag |
| --- | --- | --- | --- |
| Host | AWS issuer output | `arn:aws:iam::462432303731:role/terrahorse-ec2-ENV` | `tag:terrahorse-ENV-host` |
| Job | `https://token.actions.githubusercontent.com` | `repo:ruduo-net@166593019/terrahorse-web@1297533275:environment:aws-ENV` | `tag:terrahorse-ENV-deploy` |

The job identity requires both `ref=refs/heads/main` and
`workflow_ref=ruduo-net/terrahorse-web/.github/workflows/ci-cd-aws.yaml@refs/heads/main`.
Verify the subject against the environment's current OIDC configuration.
Keep the deployment environment and promotion guards in the workflow.

## Enroll and verify

Start with one environment. Once its identities exist, the AWS root can read
the two public client IDs from `/terrahorse/tailscale/ENV/clients` in Parameter
Store. Set the corresponding local in [aws/tailscale.tf](../aws/tailscale.tf).

```hcl
tailscale_enrollment = { dev = true }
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

Return the workflow to SSM. Review the current policy and update the
snapshot hash. Remove the environment from the tailnet deployment set to
revoke its rules and identities and remove its client IDs. Keep the AWS enrollment
entry set to `false` for one infrastructure rollout. Retirement skips the ID lookup.
Check the association on each host to confirm the sudo rule is gone and tailscaled
is stopped and disabled. Remove any remaining device in Tailscale, then remove the
entry. The tags remain defined for cross-environment denial tests.
Deleting the association alone leaves a registered device active. The
disabled package, restricted user and unbuffered Kamal output may remain on disk.
