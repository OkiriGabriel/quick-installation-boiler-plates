#!/usr/bin/env bash
# Boilerplate: GitLab Runner on Ubuntu (official repo)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — registration is interactive or use `gitlab-runner register` with flags
# GITLAB_URL / REGISTRATION_TOKEN: only for scripted register (see README)
# =============================================================================
GITLAB_URL="${GITLAB_URL:-https://gitlab.com/}"
# REGISTRATION_TOKEN="${REGISTRATION_TOKEN:-}"  # from GitLab UI: Settings → CI/CD → Runners

curl -L "https://packages.gitlab.com/install/repositories/runner/gitlab-runner/script.deb.sh" | sudo bash
sudo apt-get install -y gitlab-runner
gitlab-runner --version

echo "Register (interactive): sudo gitlab-runner register"
echo "Or set GITLAB_URL and REGISTRATION_TOKEN and see README for a non-interactive example."
