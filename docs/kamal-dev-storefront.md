# TerraHorse dev storefront deployments with Kamal

Run Kamal 2.12.0 from your workstation. GitHub Actions publishes the immutable ARM64 storefront image to ECR and sends the backend release to EC2 through Systems Manager. The replacement dev EC2 host runs Saleor and its dependencies with Compose. Once that backend release is active, deploy its matching storefront image with Kamal.

Kamal health-checks the candidate before switching the storefront origin at `127.0.0.1:3000`. It keeps two stopped containers for rollback. The storefront joins Saleor's private Docker network, mounts the invoice credentials directory read-only, and sends logs to `/terrahorse/dev/storefront`.

## Open the deployment connection

On your workstation, create a key for this deployment and copy the printed public key.

```bash
work=$(mktemp -d)
ssh-keygen -q -t ed25519 -N '' -f "$work/deploy"
cat "$work/deploy.pub"
```

Open a separate Session Manager shell to the replacement dev instance in `eu-north-1`. Run the following in a root shell and paste the public key when prompted. Copy the printed host public key before starting the listener. The listener binds to loopback and stops after ten minutes or when you interrupt it.

```bash
sudo -i
set -e
/usr/local/sbin/terrahorse-render-dev-storefront-env
install -d -m 0755 /run/terrahorse-kamal
trap 'rm -f /run/terrahorse-kamal/authorized_keys' EXIT
read -r -p 'Deployment public key: ' key
install -m 0644 /dev/null /run/terrahorse-kamal/authorized_keys
printf '%s\n' "$key" > /run/terrahorse-kamal/authorized_keys
cat /etc/ssh/ssh_host_ed25519_key.pub
timeout --kill-after=5s 10m /usr/sbin/sshd -D -e -f /etc/terrahorse/kamal-sshd.conf
exit
```

In another workstation terminal, forward local port 40222 to the instance. Leave this running while Kamal deploys.

```bash
instance=i-REPLACEMENT_DEV_INSTANCE_ID
aws-vault exec lapkritinis-admin -- aws ssm start-session --region eu-north-1 \
  --target "$instance" --document-name AWS-StartPortForwardingSession \
  --parameters 'portNumber=40222,localPortNumber=40222'
```

## Deploy a release

In the infra checkout on your workstation, use the open tunnel and pin the host key copied from the Session Manager shell.

```bash
read -r -p 'Dev EC2 SSH host public key: ' host_key
printf '[127.0.0.1]:40222 %s\n' "$host_key" > "$work/known_hosts"
cat > "$work/ssh_config" <<SSH
Host 127.0.0.1
  IdentityFile $work/deploy
  UserKnownHostsFile $work/known_hosts
  StrictHostKeyChecking yes
SSH

release=release-SHORT_SHA-RUN_ID
export STOREFRONT_RELEASE="$release"
export STOREFRONT_SSH_CONFIG="$work/ssh_config"
export KAMAL_REGISTRY_PASSWORD
KAMAL_REGISTRY_PASSWORD=$(aws-vault exec lapkritinis-admin -- aws ecr get-login-password --region eu-north-1)
kamal deploy -c kamal/dev-storefront.yml --skip-push --version "dev-storefront-${release#release-}"
unset KAMAL_REGISTRY_PASSWORD
```

Confirm that `https://dev.terrahorse.lt/health` reports the selected release and check a real product. The existing GitHub invoice verification requires that same storefront release to be active. If it ran before the manual storefront deploy, rerun it after the version check.

Stop the listener and forwarding session, exit the root shell, and remove the temporary workstation keys. For rollback, select the previous ECR tag and run the same deploy command with its matching `STOREFRONT_RELEASE`.
