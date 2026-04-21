#!/usr/bin/env bash
# Boilerplate: AWS CLI v2 (latest installer bundle for your architecture)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user, not as root."; exit 1; }

# =============================================================================
# CONFIG — after install, configure credentials (see README)
# Optional: AWS_DEFAULT_REGION, AWS_PROFILE (used by CLI at runtime, not here)
# =============================================================================

sudo apt-get update -y && sudo apt-get install -y unzip

ARCH="$(uname -m)"
case "${ARCH}" in
  x86_64)  AWSCLI_ARCH="x86_64" ;;
  aarch64) AWSCLI_ARCH="aarch64" ;;
  *) echo "Unsupported arch: ${ARCH}"; exit 1 ;;
esac

curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${AWSCLI_ARCH}.zip" -o /tmp/awscliv2.zip
unzip -q -o /tmp/awscliv2.zip -d /tmp
sudo /tmp/aws/install --update
rm -rf /tmp/aws /tmp/awscliv2.zip
aws --version

echo "Configure:"
echo "  aws configure        # access key, secret, default region, output"
echo "  # or use IAM roles / ~/.aws/credentials profiles — see README"
