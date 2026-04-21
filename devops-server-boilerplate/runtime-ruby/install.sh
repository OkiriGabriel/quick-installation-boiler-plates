#!/usr/bin/env bash
# Boilerplate: Ruby via rbenv (per-user; run as deploy user)
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user, not root."; exit 1; }

# =============================================================================
# CONFIG — set RUBY_VERSION to install and set global (e.g. 3.3.6). Leave empty to only install rbenv.
# Latest stable list: rbenv install -l  or  https://www.ruby-lang.org/en/downloads/
# =============================================================================
RUBY_VERSION="${RUBY_VERSION:-}"

sudo apt-get update -y
sudo apt-get install -y git curl libssl-dev libreadline-dev zlib1g-dev \
  build-essential libyaml-dev libreadline-dev libncurses5-dev libffi-dev libgdbm-dev

if [[ ! -d "${HOME}/.rbenv" ]]; then
  git clone https://github.com/rbenv/rbenv.git "${HOME}/.rbenv"
fi
cd "${HOME}/.rbenv" && src/configure && make -C src
grep -q 'rbenv/bin' "${HOME}/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/.rbenv/bin:$PATH"' >> "${HOME}/.bashrc"
grep -q 'rbenv init' "${HOME}/.bashrc" 2>/dev/null || echo 'eval "$(rbenv init - bash)"' >> "${HOME}/.bashrc"
export PATH="${HOME}/.rbenv/bin:${PATH}"
eval "$(rbenv init - bash)"

if [[ ! -d "${HOME}/.rbenv/plugins/ruby-build" ]]; then
  git clone https://github.com/rbenv/ruby-build.git "${HOME}/.rbenv/plugins/ruby-build"
fi

if [[ -n "${RUBY_VERSION}" ]]; then
  rbenv install -s "${RUBY_VERSION}"
  rbenv global "${RUBY_VERSION}"
  ruby -v
else
  echo "Set RUBY_VERSION (e.g. RUBY_VERSION=3.3.6 ./install.sh) or run: rbenv install <ver> && rbenv global <ver>"
fi
