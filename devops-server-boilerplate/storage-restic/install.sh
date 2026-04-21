#!/usr/bin/env bash
# Boilerplate: restic — latest GitHub release (or pin RESTIC_VERSION)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — RESTIC_VERSION empty = resolve latest from GitHub API
# After install: restic init -r <repo>  (S3, local path, etc. — see README)
# =============================================================================
RESTIC_VERSION="${RESTIC_VERSION:-}"

sudo apt-get update -y
sudo apt-get install -y curl bzip2 jq

ARCH="$(uname -m)"
case "${ARCH}" in
  x86_64)  RESTIC_ARCH=amd64 ;;
  aarch64) RESTIC_ARCH=arm64 ;;
  *) echo "Unsupported arch: ${ARCH}"; exit 1 ;;
esac

if [[ -n "${RESTIC_VERSION}" ]]; then
  VER="${RESTIC_VERSION#v}"
else
  VER="$(curl -fsSL https://api.github.com/repos/restic/restic/releases/latest | jq -r '.tag_name' | sed 's/^v//')"
fi

curl -fsSL "https://github.com/restic/restic/releases/download/v${VER}/restic_${VER}_linux_${RESTIC_ARCH}.bz2" -o /tmp/restic.bz2
bunzip2 -f /tmp/restic.bz2
sudo mv /tmp/restic /usr/local/bin/restic
sudo chmod 755 /usr/local/bin/restic
restic version

echo "Next: choose backend and init repo — see README (e.g. restic -r /backup init)."
