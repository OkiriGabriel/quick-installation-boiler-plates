#!/usr/bin/env bash
# Boilerplate: common CLI utilities
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

sudo apt-get update -y
sudo apt-get install -y \
  git curl wget jq unzip zip \
  htop tmux rsync \
  ca-certificates gnupg lsb-release \
  build-essential
