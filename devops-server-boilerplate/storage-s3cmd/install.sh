#!/usr/bin/env bash
# Boilerplate: s3cmd (S3-compatible CLI)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — after install, create ~/.s3cfg interactively or copy from a secrets manager
# Example env for non-interactive (provider-specific): see README
# =============================================================================

sudo apt-get update -y
sudo apt-get install -y s3cmd
s3cmd --version

echo "Configure credentials and endpoint:"
echo "  s3cmd --configure"
echo "Or create ~/.s3cfg — see README for minimal template fields."
