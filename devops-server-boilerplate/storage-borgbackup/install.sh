#!/usr/bin/env bash
# Boilerplate: BorgBackup (deduplicating backups)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

sudo apt-get update -y
sudo apt-get install -y borgbackup
borg --version
