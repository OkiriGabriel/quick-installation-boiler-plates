#!/usr/bin/env bash
# Boilerplate: UFW — SSH + HTTP/S (review before enabling)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — set UFW_AUTO_ENABLE=true only after SSH works from another session
# EXTRA_UFW_ALLOW: space-separated ufw rule fragments, e.g. "8080/tcp 8443/tcp"
# =============================================================================
UFW_AUTO_ENABLE="${UFW_AUTO_ENABLE:-false}"
EXTRA_UFW_ALLOW="${EXTRA_UFW_ALLOW:-}"

sudo apt-get update -y
sudo apt-get install -y ufw
sudo ufw allow OpenSSH
sudo ufw allow 'Nginx Full'

for rule in ${EXTRA_UFW_ALLOW}; do
  sudo ufw allow "${rule}"
done

if [[ "${UFW_AUTO_ENABLE}" == "true" ]]; then
  sudo ufw --force enable
  echo "UFW enabled (SSH + Nginx Full${EXTRA_UFW_ALLOW:+ + extras})."
else
  echo "UFW rules added but firewall not enabled. When ready: sudo ufw --force enable"
  echo "Or re-run with: UFW_AUTO_ENABLE=true ./install.sh"
fi
