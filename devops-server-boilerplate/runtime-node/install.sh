#!/usr/bin/env bash
# Boilerplate: Node.js — latest **LTS** line via NodeSource (tracks current LTS automatically)
# Docs: https://github.com/nodesource/distributions
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

curl -fsSL https://deb.nodesource.com/setup_lts.x | sudo -E bash -
sudo apt-get install -y nodejs
node -v && npm -v
