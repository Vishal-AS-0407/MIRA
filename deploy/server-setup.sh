#!/usr/bin/env bash
# One-time setup of a fresh Oracle Cloud Ubuntu VM for MIRA. Run on the server as the `ubuntu` user:
#   bash server-setup.sh <domain> [old-domain ...]
# Old domains, if given, permanently redirect to <domain>.
# Installs Node 24 and Caddy (HTTPS with automatic Let's Encrypt certificates), opens ports 80/443 in the VM's own
# firewall, adds swap, and installs the `mira` systemd service. Safe to run again.
set -euo pipefail
DOMAIN="${1:?usage: server-setup.sh <domain> [old-domain ...]}"
shift
OLD_DOMAINS="$*"
APP=/opt/mira

echo "==> packages"
sudo apt-get update -y
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates gnupg debian-keyring debian-archive-keyring apt-transport-https iptables-persistent openssl

echo "==> Node.js 24"
if ! node -v 2>/dev/null | grep -q '^v24\.'; then
  curl -fsSL https://deb.nodesource.com/setup_24.x | sudo -E bash -
  sudo apt-get install -y nodejs
fi
node -v && npm -v

echo "==> Caddy"
if ! command -v caddy >/dev/null; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | sudo tee /etc/apt/sources.list.d/caddy-stable.list >/dev/null
  sudo apt-get update -y
  sudo apt-get install -y caddy
fi

echo "==> firewall (Oracle's Ubuntu images reject everything except SSH by default)"
for port in 80 443; do
  sudo iptables -C INPUT -p tcp --dport "$port" -m conntrack --ctstate NEW -j ACCEPT 2>/dev/null ||
    sudo iptables -I INPUT 5 -p tcp --dport "$port" -m conntrack --ctstate NEW -j ACCEPT
done
sudo iptables -C INPUT -p udp --dport 443 -j ACCEPT 2>/dev/null || sudo iptables -I INPUT 5 -p udp --dport 443 -j ACCEPT
sudo netfilter-persistent save

echo "==> swap (2 GB, for the web build)"
if ! swapon --show | grep -q /swapfile; then
  sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
  grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

echo "==> app folders"
sudo mkdir -p "$APP/releases" "$APP/shared/uploads"
sudo chown -R ubuntu:ubuntu "$APP"

# Production settings. They take precedence over server/.env (dotenv never overrides variables already set).
if [ ! -f "$APP/prod.env" ]; then
  cat > "$APP/prod.env" <<ENV
NODE_ENV=production
PORT=8787
PUBLIC_WEB_URL=https://$DOMAIN
PUBLIC_SERVER_URL=https://$DOMAIN
MONGODB_DB=MIRA
SC_ENABLED=1
JWT_SECRET=$(openssl rand -hex 32)
ENV
  chmod 600 "$APP/prod.env"
else
  sed -i "s#^PUBLIC_WEB_URL=.*#PUBLIC_WEB_URL=https://$DOMAIN#; s#^PUBLIC_SERVER_URL=.*#PUBLIC_SERVER_URL=https://$DOMAIN#" "$APP/prod.env"
fi

echo "==> systemd service"
sudo tee /etc/systemd/system/mira.service >/dev/null <<UNIT
[Unit]
Description=MIRA API and web app
After=network-online.target
Wants=network-online.target

[Service]
User=ubuntu
WorkingDirectory=$APP/current
EnvironmentFile=$APP/prod.env
ExecStart=/usr/bin/npm start
Restart=always
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable mira >/dev/null

echo "==> Caddy site"
sudo tee /etc/caddy/Caddyfile >/dev/null <<CADDY
$DOMAIN {
	encode zstd gzip
	reverse_proxy 127.0.0.1:8787 {
		# Chat and call rings are a long-lived event stream: pass every byte through at once.
		flush_interval -1
	}
}
CADDY
for old in $OLD_DOMAINS; do
  printf '\n%s {\n\tredir https://%s{uri} permanent\n}\n' "$old" "$DOMAIN" | sudo tee -a /etc/caddy/Caddyfile >/dev/null
done
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
sudo systemctl reload caddy || sudo systemctl restart caddy

echo "==> done. Next: deploy the app with deploy/deploy.sh from your Mac."
