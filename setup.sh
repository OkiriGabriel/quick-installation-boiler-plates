#!/usr/bin/env bash
# =============================================================================
# Ubuntu Server Setup: Docker, Nginx, AWS CLI, GitHub Actions Runner
# Run as a non-root user with sudo privileges
# Usage: bash setup-server.sh
# =============================================================================

set -euo pipefail

# --- Colour helpers ----------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${BLUE}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# --- Preflight checks --------------------------------------------------------
[[ $EUID -eq 0 ]] && error "Do NOT run this script as root. Run as a regular sudo user."
command -v sudo &>/dev/null || error "sudo is not installed."
CURRENT_USER="$USER"
info "Running setup for user: ${CURRENT_USER}"

# =============================================================================
# 1. System update
# =============================================================================
info "Updating system packages..."
sudo apt-get update -y && sudo apt-get upgrade -y
sudo apt-get install -y \
    ca-certificates curl gnupg lsb-release \
    unzip git jq apt-transport-https software-properties-common
success "System updated."

# =============================================================================
# 2. Install Docker
# =============================================================================
info "Installing Docker..."

# Remove any old versions
sudo apt-get remove -y docker docker-engine docker.io containerd runc 2>/dev/null || true

# Add Docker's official GPG key & repo
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg

echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

sudo apt-get update -y
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# Enable & start Docker
sudo systemctl enable docker
sudo systemctl start docker

# Add current user to docker group (no sudo needed for docker commands)
sudo usermod -aG docker "${CURRENT_USER}"
success "Docker installed. User '${CURRENT_USER}' added to 'docker' group."
warn "You must log out and back in (or run 'newgrp docker') for Docker group to take effect."

# =============================================================================
# 3. Install Nginx
# =============================================================================
info "Installing Nginx..."
sudo apt-get install -y nginx
sudo systemctl enable nginx
sudo systemctl start nginx

# Allow current user to reload/restart Nginx via sudoers (no password)
SUDOERS_NGINX="/etc/sudoers.d/nginx-${CURRENT_USER}"
echo "${CURRENT_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl reload nginx, /usr/bin/systemctl restart nginx" \
    | sudo tee "${SUDOERS_NGINX}" > /dev/null
sudo chmod 0440 "${SUDOERS_NGINX}"

success "Nginx installed. User '${CURRENT_USER}' can reload/restart Nginx without a password."

# =============================================================================
# 4. Install AWS CLI v2
# =============================================================================
info "Installing AWS CLI v2..."
ARCH=$(uname -m)
if [[ "$ARCH" == "x86_64" ]]; then
    AWS_URL="https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip"
elif [[ "$ARCH" == "aarch64" ]]; then
    AWS_URL="https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip"
else
    error "Unsupported architecture: $ARCH"
fi

curl -fsSL "$AWS_URL" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp/awscli
sudo /tmp/awscli/aws/install --update
rm -rf /tmp/awscliv2.zip /tmp/awscli

aws --version
success "AWS CLI v2 installed."

# =============================================================================
# 5. Install Certbot (Let's Encrypt SSL)
# =============================================================================
info "Installing Certbot..."
sudo apt-get install -y certbot python3-certbot-nginx
success "Certbot installed."

# =============================================================================
# 6. Grant permissions for GitHub Actions runner (non-root)
# =============================================================================
info "Configuring permissions for GitHub Actions runner..."

# Allow the user to manage Docker and Nginx without a password prompt
SUDOERS_RUNNER="/etc/sudoers.d/github-runner-${CURRENT_USER}"
cat <<EOF | sudo tee "${SUDOERS_RUNNER}" > /dev/null
# Allow GitHub Actions runner to manage Docker and Nginx without a password
${CURRENT_USER} ALL=(ALL) NOPASSWD: /usr/bin/docker
${CURRENT_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl start nginx
${CURRENT_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl stop nginx
${CURRENT_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl restart nginx
${CURRENT_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl reload nginx
EOF
sudo chmod 0440 "${SUDOERS_RUNNER}"

success "Runner permissions set. '${CURRENT_USER}' can run Docker and manage Nginx without a password."

# =============================================================================
# 7. Summary
# =============================================================================
echo ""
echo -e "${GREEN}============================================================${NC}"
echo -e "${GREEN} Setup complete! Summary:${NC}"
echo -e "${GREEN}============================================================${NC}"
docker --version         2>/dev/null && echo -e "  ${GREEN}✔${NC} $(docker --version)"          || echo -e "  ${YELLOW}⚠${NC}  Docker (re-login required to use without sudo)"
nginx -v                 2>&1        && true
aws --version            2>/dev/null && echo -e "  ${GREEN}✔${NC} $(aws --version)"
certbot --version        2>/dev/null && echo -e "  ${GREEN}✔${NC} $(certbot --version)"
echo -e "  ${GREEN}✔${NC} GitHub runner sudoers → /etc/sudoers.d/github-runner-${CURRENT_USER}"
echo -e "${YELLOW}  ⚠  Log out and back in so the 'docker' group takes effect.${NC}"
echo ""
