#!/usr/bin/env bash
# Boilerplate: Prometheus via Docker (single host)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — edit defaults here or export variables before running
# After first run, edit PROMETHEUS_YAML for scrape targets / intervals
# =============================================================================
PROM_IMAGE="${PROM_IMAGE:-prom/prometheus:latest}"
PROMETHEUS_HTTP_PORT="${PROMETHEUS_HTTP_PORT:-9090}"
CONFIG_DIR="${PROMETHEUS_CONFIG_DIR:-${HOME}/prometheus-config}"
SCRAPE_INTERVAL="${SCRAPE_INTERVAL:-15s}"

mkdir -p "${CONFIG_DIR}"
if [[ ! -f "${CONFIG_DIR}/prometheus.yml" ]]; then
  cat > "${CONFIG_DIR}/prometheus.yml" <<YAML
global:
  scrape_interval: ${SCRAPE_INTERVAL}
scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ["localhost:9090"]
YAML
fi

docker rm -f prometheus 2>/dev/null || true
docker pull "${PROM_IMAGE}"
docker run -d \
  --name prometheus \
  --restart unless-stopped \
  -p "${PROMETHEUS_HTTP_PORT}:9090" \
  -v "${CONFIG_DIR}/prometheus.yml:/etc/prometheus/prometheus.yml:ro" \
  "${PROM_IMAGE}"
