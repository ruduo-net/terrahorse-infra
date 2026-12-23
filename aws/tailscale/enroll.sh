#!/bin/bash
# State Manager supplies the account, environment and public federation settings.
set -euo pipefail
umask 022

cloud-init status --wait
caller=$(aws sts get-caller-identity --query Arn --output text)
instance=${caller#"$role_prefix"}
[[ "$instance" =~ ^i-[0-9a-f]{17}$ ]] || { echo "Unexpected instance role" >&2; exit 1; }
shell=/usr/local/sbin/terrahorse-deploy-shell
home=/var/empty/th-deploy
rule=/etc/sudoers.d/terrahorse-deploy
if [[ "$enabled" = false ]]; then
  [[ -e "$shell" ]] || exit 0
  rm -f "$rule"
  if systemctl is-active --quiet tailscaled && tailscale logout; then
    rm -f "$home/client"
  else
    echo "Revoke the offline device in the tailnet." >&2
  fi
  systemctl disable --now tailscaled
  exit 0
fi

test -x /usr/local/sbin/terrahorse-deploy
test -s /etc/terrahorse/kamal/local.rb
test "$(systemctl is-enabled sshd.service || true)" = masked
if [[ ! -e "$shell" ]] && { id th-deploy &>/dev/null || test -e /var/lib/tailscale/tailscaled.state; }; then
  echo "Refusing to take over an existing account or tailnet" >&2
  exit 1
fi
if [[ -e "$home/client" && $(<"$home/client") != "$client_id" ]]; then
  echo "Retire the existing Tailscale identity before switching clients." >&2
  exit 1
fi

curl -fsS --max-time 30 https://pkgs.tailscale.com/stable/amazon-linux/2023/tailscale.repo \
  -o /etc/yum.repos.d/tailscale.repo
dnf -y install 'tailscale >= 1.106.6'

install -d -m 0755 "$home" /etc/systemd/system/tailscaled.service.d
printf '%s\n' "$instance" > "$home/instance"
printf '%s\n' "$client_id" > "$home/client"
printf '%s' "$deploy_shell" | base64 --decode > "$shell.tmp"
bash -n "$shell.tmp"
chmod 0755 "$shell.tmp"
mv -f "$shell.tmp" "$shell"
if ! id th-deploy &>/dev/null; then
  useradd --system --user-group --home-dir "$home" --no-create-home --shell "$shell" th-deploy
fi
test "$(id -Gn th-deploy)" = th-deploy
test "$(getent passwd th-deploy | cut -d: -f6-)" = "$home:$shell"

echo 'th-deploy ALL=(root) TIMEOUT=4m NOPASSWD: /usr/local/sbin/terrahorse-deploy ^release-[a-f0-9]{7}-[0-9]+$' > "$rule.tmp"
chmod 0440 "$rule.tmp"
visudo -cf "$rule.tmp"
mv -f "$rule.tmp" "$rule"

# Our local Kamal initializer runs inside a non-TTY container on every deploy.
initializer=/etc/terrahorse/kamal/local.rb
grep -Fxq '$stdout.sync = true' "$initializer" || printf '\n$stdout.sync = true\n' >> "$initializer"

# SSH port forwarding and SFTP would bypass the account's command restriction.
cat > /etc/systemd/system/tailscaled.service.d/terrahorse.conf <<'UNIT'
[Service]
Environment=TS_SSH_DISABLE_FORWARDING=1 TS_SSH_DISABLE_SFTP=1 TS_SSH_DISABLE_PTY=1
UNIT
systemctl daemon-reload
trap 'rm -f "$rule"; systemctl disable --now tailscaled' ERR
systemctl restart tailscaled
tailscale up --timeout=90s --ssh=false --accept-dns=false --accept-routes=false \
  --hostname="$host_name-$instance" --advertise-tags="tag:$host_name" \
  --client-id="$client_id?ephemeral=false&preauthorized=true" \
  --audience="api.tailscale.com/$client_id" --auth-exchange-attempts=3
tailscale status --json | jq -e --arg host "$host_name-$instance" --arg tag "tag:$host_name" \
  '.BackendState == "Running" and .Self.HostName == $host and .Self.Tags == [$tag]' >/dev/null
tailscale set --ssh
systemctl enable tailscaled
