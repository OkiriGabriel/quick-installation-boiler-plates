#!/usr/bin/env bash
# Boilerplate: Redis in Docker
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running
# Set REDIS_PASSWORD to enable AUTH (empty = no password, dev only)
# =============================================================================
REDIS_IMAGE="${REDIS_IMAGE:-redis:alpine}"
REDIS_HOST_PORT="${REDIS_HOST_PORT:-6379}"
REDIS_PASSWORD="${REDIS_PASSWORD:-}"
DATA_DIR="${DATA_DIR:-/opt/redis/data}"
CONTAINER_NAME="${CONTAINER_NAME:-redis}"

sudo mkdir -p "${DATA_DIR}"
sudo chown -R "${USER}:${USER}" "${DATA_DIR}" 2>/dev/null || true

docker rm -f "${CONTAINER_NAME}" 2>/dev/null || true
docker pull "${REDIS_IMAGE}"

REDIS_ARGS=(redis-server --appendonly yes)
if [[ -n "${REDIS_PASSWORD}" ]]; then
  REDIS_ARGS+=(--requirepass "${REDIS_PASSWORD}")
fi

docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  -v "${DATA_DIR}:/data" \
  -p "${REDIS_HOST_PORT}:6379" \
  "${REDIS_IMAGE}" "${REDIS_ARGS[@]}"
