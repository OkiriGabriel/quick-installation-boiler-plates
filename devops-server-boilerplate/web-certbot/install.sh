#!/usr/bin/env bash
# Boilerplate: Certbot with Nginx plugin (Ubuntu/Debian)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — used to print the exact certbot command after install (no auto-issue)
# Point DNS A/AAAA records here before running certbot
# =============================================================================
CERTBOT_EMAIL="${CERTBOT_EMAIL:-you@example.com}"
# Space-separated hostnames (first is primary -d, rest get extra -d)
CERTBOT_DOMAINS="${CERTBOT_DOMAINS:-example.com www.example.com}"

sudo apt-get update -y
sudo apt-get install -y certbot python3-certbot-nginx
certbot --version

CERTBOT_D_ARGS=()
if [[ -n "${CERTBOT_DOMAINS// }" ]]; then
  for d in ${CERTBOT_DOMAINS}; do
    CERTBOT_D_ARGS+=(-d "${d}")
  done
fi

echo ""
if [[ ${#CERTBOT_D_ARGS[@]} -eq 0 ]]; then
  echo "Set CERTBOT_EMAIL and CERTBOT_DOMAINS in CONFIG (or export them), then re-run to print the certbot command."
else
  echo "When DNS points to this server and Nginx serves those names, run:"
  echo "  sudo certbot --nginx --non-interactive --agree-tos -m '${CERTBOT_EMAIL}' ${CERTBOT_D_ARGS[*]}"
  echo "(Omit --non-interactive for first run if you prefer prompts.)"
fi
echo ""
