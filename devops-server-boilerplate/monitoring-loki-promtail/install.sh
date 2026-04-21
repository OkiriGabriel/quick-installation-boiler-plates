#!/usr/bin/env bash
# Boilerplate: Loki + Promtail — Docker Compose; writes compose + promtail config
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running
# PROMTAIL_LOG_GLOB: paths inside the promtail container (host paths under /var/log by default)
# =============================================================================
LOKI_IMAGE="${LOKI_IMAGE:-grafana/loki:latest}"
PROMTAIL_IMAGE="${PROMTAIL_IMAGE:-grafana/promtail:latest}"
LOKI_HTTP_PORT="${LOKI_HTTP_PORT:-3100}"
STACK_DIR="${LOKI_STACK_DIR:-${HOME}/loki-stack}"
PROMTAIL_LOG_GLOB="${PROMTAIL_LOG_GLOB:-/var/log/*.log}"

mkdir -p "${STACK_DIR}"
cd "${STACK_DIR}"

cat > docker-compose.yml <<YAML
services:
  loki:
    image: ${LOKI_IMAGE}
    ports:
      - "${LOKI_HTTP_PORT}:3100"
    command: -config.file=/etc/loki/local-config.yaml
  promtail:
    image: ${PROMTAIL_IMAGE}
    volumes:
      - /var/log:/var/log:ro
      - ./promtail-config.yml:/etc/promtail/config.yml:ro
    command: -config.file=/etc/promtail/config.yml
    depends_on:
      - loki
YAML

cat > promtail-config.yml <<EOF
server:
  http_listen_port: 9080
clients:
  - url: http://loki:3100/loki/api/v1/push
positions:
  filename: /tmp/positions.yaml
scrape_configs:
  - job_name: syslog
    static_configs:
      - targets: [localhost]
        labels:
          job: varlogs
          __path__: "${PROMTAIL_LOG_GLOB}"
EOF

docker compose pull
docker compose up -d
echo "Loki UI/metrics on host port ${LOKI_HTTP_PORT} — add Grafana datasource (same Docker network: http://loki:3100)."
