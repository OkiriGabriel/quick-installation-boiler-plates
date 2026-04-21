#!/usr/bin/env bash
# Boilerplate: SSH hardening hints — DO NOT blind-copy; test with second session open
set -euo pipefail

# =============================================================================
# CONFIG — substitute into the snippet below before copying to the server
# =============================================================================
SSH_ALLOW_USERS="${SSH_ALLOW_USERS:-yourdeployuser}"

cat <<TXT
Typical file: /etc/ssh/sshd_config.d/99-hardening.conf
(Edit manually, then: sudo sshd -t && sudo systemctl reload ssh)

  PermitRootLogin no
  PasswordAuthentication no
  PubkeyAuthentication yes
  AllowUsers ${SSH_ALLOW_USERS}

Keep a second terminal logged in before reloading sshd.
TXT
