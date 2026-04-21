#!/usr/bin/env bash
# Boilerplate: Grafana via Docker
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running
# =============================================================================
GRAFANA_IMAGE="${GRAFANA_IMAGE:-grafana/grafana:latest}"
GRAFANA_HTTP_PORT="${GRAFANA_HTTP_PORT:-3000}"
GRAFANA_DATA_DIR="${GRAFANA_DATA_DIR:-${HOME}/grafana-data}"
GF_SECURITY_ADMIN_USER="${GF_SECURITY_ADMIN_USER:-admin}"
GF_SECURITY_ADMIN_PASSWORD="${GF_SECURITY_ADMIN_PASSWORD:-change_me_admin}"

mkdir -p "${GRAFANA_DATA_DIR}"

docker rm -f grafana 2>/dev/null || true
docker pull "${GRAFANA_IMAGE}"
docker run -d \
  --name grafana \
  --restart unless-stopped \
  -p "${GRAFANA_HTTP_PORT}:3000" \
  -e GF_SECURITY_ADMIN_USER="${GF_SECURITY_ADMIN_USER}" \
  -e GF_SECURITY_ADMIN_PASSWORD="${GF_SECURITY_ADMIN_PASSWORD}" \
  -v "${GRAFANA_DATA_DIR}:/var/lib/grafana" \
  "${GRAFANA_IMAGE}"
echo "Open http://localhost:${GRAFANA_HTTP_PORT} (${GF_SECURITY_ADMIN_USER} / ${GF_SECURITY_ADMIN_PASSWORD}) — change password immediately."
