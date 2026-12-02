#!/usr/bin/env bash
# One-time setup for a fresh Debian/Ubuntu e2-micro (1 GB RAM). Run as a sudo-capable user:
#   curl -fsSL <raw url of this file> | bash      (or copy it over and run it)
# Then: cd ~/richforever/deploy && cp .env.example .env && edit .env && docker compose up -d
set -euo pipefail

SWAP_SIZE="${SWAP_SIZE:-2G}"

echo "== swap ($SWAP_SIZE): the collector and Docker need headroom on 1 GB"
if ! swapon --show | grep -q /swapfile; then
  sudo fallocate -l "$SWAP_SIZE" /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile
  sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf >/dev/null
  sudo sysctl -p /etc/sysctl.d/99-swappiness.conf
fi

echo "== Docker"
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$USER"
  echo "Log out and back in so the docker group applies."
fi

echo "== automatic security updates"
sudo apt-get update -y
sudo apt-get install -y unattended-upgrades git
sudo dpkg-reconfigure -f noninteractive unattended-upgrades

echo "== repo"
if [ ! -d "$HOME/richforever" ]; then
  git clone https://github.com/1anderson2jacob/richforever.git "$HOME/richforever"
fi

cat <<'EOF'

Next:
  1. Open ports 80 and 443 in the VPC firewall (GCP: allow http/https on the VM), or use a Cloudflare Tunnel.
  2. Point your domain's A record at this VM's external IP.
  3. cd ~/richforever/deploy && cp .env.example .env && nano .env
  4. docker compose up -d && docker compose logs -f collector
  5. curl -s localhost:8080/healthz
EOF
