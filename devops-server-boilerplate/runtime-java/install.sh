#!/usr/bin/env bash
# Boilerplate: OpenJDK 21 LTS (Ubuntu/Debian); use openjdk-17-jdk if you must stay on 17
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

sudo apt-get update -y
sudo apt-get install -y openjdk-21-jdk
java -version
