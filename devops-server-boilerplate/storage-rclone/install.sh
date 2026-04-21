#!/usr/bin/env bash
# Boilerplate: rclone
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user, not as root."; exit 1; }

curl https://rclone.org/install.sh | sudo bash
rclone version
