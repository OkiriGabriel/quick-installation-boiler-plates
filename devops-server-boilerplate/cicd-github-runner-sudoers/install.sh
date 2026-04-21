#!/usr/bin/env bash
# Boilerplate: passwordless sudo for CI / deploy user (docker + nginx)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — user to grant (default: current user). Override: CI_USER=deploy ./install.sh
# Docker / systemctl paths are resolved at install time (adjust if yours differ)
# =============================================================================
CI_USER="${CI_USER:-${SUDO_USER:-$USER}}"
DOCKER_BIN="${DOCKER_BIN:-$(command -v docker)}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-$(command -v systemctl)}"
# Optional extra docker-related binaries (uncomment in sudoers below if you use them)
DOCKER_COMPOSE_BIN="$(command -v docker-compose 2>/dev/null || true)"

FILE="/etc/sudoers.d/github-runner-${CI_USER}"

{
  echo "# GitHub Actions / deploy user — review paths in production"
  echo "${CI_USER} ALL=(ALL) NOPASSWD: ${DOCKER_BIN}"
  if [[ -n "${DOCKER_COMPOSE_BIN}" ]]; then
    echo "${CI_USER} ALL=(ALL) NOPASSWD: ${DOCKER_COMPOSE_BIN}"
  fi
  echo "${CI_USER} ALL=(ALL) NOPASSWD: ${SYSTEMCTL_BIN} reload nginx"
  echo "${CI_USER} ALL=(ALL) NOPASSWD: ${SYSTEMCTL_BIN} restart nginx"
  echo "${CI_USER} ALL=(ALL) NOPASSWD: ${SYSTEMCTL_BIN} start nginx"
  echo "${CI_USER} ALL=(ALL) NOPASSWD: ${SYSTEMCTL_BIN} stop nginx"
  echo "${CI_USER} ALL=(ALL) NOPASSWD: ${SYSTEMCTL_BIN} status nginx"
} | sudo tee "${FILE}" >/dev/null

sudo chmod 0440 "${FILE}"
sudo visudo -cf "${FILE}"
