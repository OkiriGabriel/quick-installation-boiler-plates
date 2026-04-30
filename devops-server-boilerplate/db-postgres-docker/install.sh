#!/usr/bin/env bash
# Boilerplate: PostgreSQL in Docker with persistent volume
set -euo pipefail

# [[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running
# =============================================================================
POSTGRES_USER="${POSTGRES_USER:-app_user}"
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-change_me_password}"
POSTGRES_DB="${POSTGRES_DB:-app_db}"
POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:latest}"
POSTGRES_HOST_PORT="${POSTGRES_HOST_PORT:-5432}"
DATA_DIR="${DATA_DIR:-/opt/postgres/data}"
CONTAINER_NAME="${CONTAINER_NAME:-postgres}"

sudo mkdir -p "${DATA_DIR}"
sudo chown -R "${USER}:${USER}" "${DATA_DIR}" 2>/dev/null || true

docker rm -f "${CONTAINER_NAME}" 2>/dev/null || true
docker pull "${POSTGRES_IMAGE}"
docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  -e POSTGRES_USER="${POSTGRES_USER}" \
  -e POSTGRES_PASSWORD="${POSTGRES_PASSWORD}" \
  -e POSTGRES_DB="${POSTGRES_DB}" \
  -v "${DATA_DIR}:/var/lib/postgresql/data" \
  -p "${POSTGRES_HOST_PORT}:5432" \
  "${POSTGRES_IMAGE}"
