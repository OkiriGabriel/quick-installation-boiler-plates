#!/usr/bin/env bash
# Boilerplate: MySQL in Docker with persistent volume
set -euo pipefail

# [[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo (docker group), not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running:
#   export MYSQL_ROOT_PASSWORD='...' && ./install.sh
# =============================================================================
MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:-change_me_root}"
MYSQL_DATABASE="${MYSQL_DATABASE:-app_db}"
MYSQL_USER="${MYSQL_USER:-app_user}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-change_me_password}"
MYSQL_IMAGE="${MYSQL_IMAGE:-mysql:lts}"
MYSQL_HOST_PORT="${MYSQL_HOST_PORT:-3306}"
DATA_DIR="${DATA_DIR:-/opt/mysql/data}"
CONTAINER_NAME="${CONTAINER_NAME:-mysql}"

sudo mkdir -p "${DATA_DIR}"
sudo chown -R "${USER}:${USER}" "${DATA_DIR}" 2>/dev/null || sudo chown -R 999:999 "${DATA_DIR}"

docker rm -f "${CONTAINER_NAME}" 2>/dev/null || true
docker pull "${MYSQL_IMAGE}"
docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  -e MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD}" \
  -e MYSQL_DATABASE="${MYSQL_DATABASE}" \
  -e MYSQL_USER="${MYSQL_USER}" \
  -e MYSQL_PASSWORD="${MYSQL_PASSWORD}" \
  -v "${DATA_DIR}:/var/lib/mysql" \
  -p "${MYSQL_HOST_PORT}:3306" \
  "${MYSQL_IMAGE}" \
  --character-set-server=utf8mb4 \
  --collation-server=utf8mb4_unicode_ci

echo "Waiting for MySQL..."
for _ in {1..60}; do
  docker exec "${CONTAINER_NAME}" mysqladmin ping -h localhost -u root -p"${MYSQL_ROOT_PASSWORD}" --silent && break
  sleep 2
done
