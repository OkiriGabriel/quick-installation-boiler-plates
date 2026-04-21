#!/usr/bin/env bash
# Boilerplate: RabbitMQ in Docker (management UI)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running
# =============================================================================
RABBIT_USER="${RABBIT_USER:-admin}"
RABBIT_PASS="${RABBIT_PASS:-change_me_password}"
RABBIT_IMAGE="${RABBIT_IMAGE:-rabbitmq:management}"
RABBIT_AMQP_PORT="${RABBIT_AMQP_PORT:-5672}"
RABBIT_MGMT_PORT="${RABBIT_MGMT_PORT:-15672}"
DATA_DIR="${DATA_DIR:-/opt/rabbitmq/data}"
CONTAINER_NAME="${CONTAINER_NAME:-rabbitmq}"

sudo mkdir -p "${DATA_DIR}"
sudo chown -R "${USER}:${USER}" "${DATA_DIR}" 2>/dev/null || true

docker rm -f "${CONTAINER_NAME}" 2>/dev/null || true
docker pull "${RABBIT_IMAGE}"
docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  -e RABBITMQ_DEFAULT_USER="${RABBIT_USER}" \
  -e RABBITMQ_DEFAULT_PASS="${RABBIT_PASS}" \
  -v "${DATA_DIR}:/var/lib/rabbitmq" \
  -p "${RABBIT_AMQP_PORT}:5672" \
  -p "${RABBIT_MGMT_PORT}:15672" \
  "${RABBIT_IMAGE}"
