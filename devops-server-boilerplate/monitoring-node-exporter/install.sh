#!/usr/bin/env bash
# Boilerplate: Node Exporter (host metrics) via Docker — listens on host :9100 (--net host)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with docker access, not as root."; exit 1; }

# =============================================================================
# CONFIG — with --net host, metrics are on host port 9100 (Prometheus target: host:9100)
# =============================================================================
NODE_EXPORTER_IMAGE="${NODE_EXPORTER_IMAGE:-prom/node-exporter:latest}"

docker rm -f node-exporter 2>/dev/null || true
docker pull "${NODE_EXPORTER_IMAGE}"
docker run -d \
  --name node-exporter \
  --restart unless-stopped \
  --net host \
  --pid host \
  -v /:/host:ro,rslave \
  "${NODE_EXPORTER_IMAGE}" \
  --path.rootfs=/host

echo "Scrape http://<server-ip>:9100/metrics from Prometheus (host networking)."
