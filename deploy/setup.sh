#!/usr/bin/env bash
# Sets up, or updates, Boogawise on an Ubuntu/Debian x86_64 server. `run deploy`
# uploads a bundle (server/, web/, Caddyfile, boogawise.service,
# boogawise.env, and data/ the first time) and runs this from it as root.
# Safe to run again: each run installs the new version and keeps the data.
#
#   /opt/boogawise            the server program (Godot headless + SQLite)
#   /srv/boogawise/web        the web app, served by Caddy
#   /var/lib/boogawise        data: database, photos, server.log
#   /var/lib/boogawise-backups  daily encrypted backups (last 14)
#   /etc/boogawise.env        settings and secrets (only root can read it)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
say() { printf '\n== %s\n' "$*"; }

say "Packages"
if ! command -v caddy >/dev/null 2>&1; then
	apt-get update -q
	apt-get install -y -q debian-keyring debian-archive-keyring apt-transport-https curl gpg
	curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
	curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
	apt-get update -q
	apt-get install -y -q caddy
fi
echo "caddy $(caddy version | cut -d' ' -f1)"

say "User and folders"
id boogawise >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/boogawise --shell /usr/sbin/nologin boogawise
mkdir -p /opt/boogawise /srv/boogawise /var/lib/boogawise /var/lib/boogawise-backups
chown boogawise: /var/lib/boogawise /var/lib/boogawise-backups
chmod 750 /var/lib/boogawise /var/lib/boogawise-backups

systemctl stop boogawise 2>/dev/null || true

if [ -d "$HERE/data" ]; then
	if [ -e /var/lib/boogawise/boogawise.db ] || [ -e /var/lib/boogawise/splitbooga.db ]; then
		echo "Data: this server already has a database; the uploaded copy is ignored."
	else
		say "Data: moving in the uploaded database and photos"
		cp -a "$HERE/data/." /var/lib/boogawise/
		chown -R boogawise: /var/lib/boogawise
	fi
fi

say "Program and web app"
cp -a "$HERE/server/." /opt/boogawise/
chmod 755 /opt/boogawise/boogawise_server.x86_64
rm -rf /srv/boogawise/web.new /srv/boogawise/web.old
cp -a "$HERE/web" /srv/boogawise/web.new
[ -d /srv/boogawise/web ] && mv /srv/boogawise/web /srv/boogawise/web.old
mv /srv/boogawise/web.new /srv/boogawise/web
rm -rf /srv/boogawise/web.old

say "Settings"
install -m 600 -o root -g root "$HERE/boogawise.env" /etc/boogawise.env
install -m 644 "$HERE/boogawise.service" /etc/systemd/system/boogawise.service
install -m 644 "$HERE/Caddyfile" /etc/caddy/Caddyfile

say "Firewall: ports 80 and 443"
# Some clouds' Ubuntu images only let SSH in (iptables); open the web ports at the top.
if command -v iptables >/dev/null 2>&1; then
	for port in 80 443; do
		iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport "$port" -j ACCEPT
	done
	iptables -C INPUT -p udp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p udp --dport 443 -j ACCEPT  # HTTP/3
	if command -v netfilter-persistent >/dev/null 2>&1; then netfilter-persistent save >/dev/null 2>&1 || true; fi
fi
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
	ufw allow 80/tcp >/dev/null; ufw allow 443 >/dev/null
fi

say "Starting"
systemctl daemon-reload
systemctl enable boogawise >/dev/null 2>&1
systemctl restart boogawise
systemctl enable caddy >/dev/null 2>&1
systemctl reload caddy 2>/dev/null || systemctl restart caddy
for i in $(seq 1 30); do
	if curl -fsS http://127.0.0.1:8081/healthz >/dev/null 2>&1; then
		echo "server: running"
		exit 0
	fi
	sleep 1
done
echo "server: did not answer; last log lines:"
journalctl -u boogawise -n 30 --no-pager || true
exit 1
