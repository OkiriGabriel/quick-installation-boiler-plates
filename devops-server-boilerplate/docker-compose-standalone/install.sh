#!/usr/bin/env bash
# Boilerplate: Docker Compose v2 is usually "docker compose" plugin.
# If you only need the legacy standalone binary, use this.
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

sudo apt-get update -y
sudo apt-get install -y docker-compose-plugin
docker compose version || true
