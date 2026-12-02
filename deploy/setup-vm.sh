#!/usr/bin/env bash
# One-time setup for a fresh Debian/Ubuntu e2-micro (1 GB RAM), run as a sudo-capable user:
#   curl -fsSL https://raw.githubusercontent.com/1anderson2jacob/richforever/main/deploy/setup-vm.sh | bash
#
# If the repo is ever private again, clone it first with a read-only deploy key, then run this:
#   ssh-keygen -t ed25519 -N "" -f ~/.ssh/richforever_deploy -C "richforever-vm"
#   cat ~/.ssh/richforever_deploy.pub    # GitHub repo -> Settings -> Deploy keys (no write access)
#   printf 'Host github.com\n  IdentityFile ~/.ssh/richforever_deploy\n  IdentitiesOnly yes\n' >> ~/.ssh/config
#   ssh-keyscan -t ed25519 github.com >> ~/.ssh/known_hosts   # SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU
#   git clone git@github.com:1anderson2jacob/richforever.git ~/richforever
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
  git clone https://github.com/1anderson2jacob/richforever.git "$HOME/richforever" || {
    echo "Clone failed. If the repo is private, use a deploy key (see the top of this script)." >&2
    exit 1
  }
fi

cat <<'EOF'

Next:
  0. Log out and back in (docker group).
  1. Allow HTTP and HTTPS on the VM (Compute Engine -> VM -> Edit -> Networking -> Firewall).
  2. Point the domain (e.g. a DuckDNS subdomain) at this VM's external IP.
  3. cd ~/richforever/deploy && cp .env.example .env && nano .env
  4. docker compose build collector && docker compose up -d && docker compose logs -f collector
  5. curl -s localhost:8080/healthz
EOF
