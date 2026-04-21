#!/usr/bin/env bash
# Boilerplate: Python 3, venv, pip (Ubuntu/Debian)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

sudo apt-get update -y
sudo apt-get install -y python3 python3-pip python3-venv
python3 --version && pip3 --version
