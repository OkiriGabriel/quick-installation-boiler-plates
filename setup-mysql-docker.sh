#!/usr/bin/env bash
# =============================================================================
# MySQL via Docker Setup
# Run as a non-root user with sudo privileges
# Usage: bash setup-mysql-docker.sh
# =============================================================================

set -euo pipefail

# --- Colour helpers ----------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${BLUE}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# =============================================================================
# Configuration — edit these before running
# =============================================================================
MYSQL_CONTAINER_NAME="mysql"
MYSQL_VERSION="8.0"
MYSQL_ROOT_PASSWORD="change_me_root"        # ← change this
MYSQL_DATABASE="app_db"                      # ← your database name
MYSQL_USER="app_user"                        # ← your app user
MYSQL_PASSWORD="change_me_password"          # ← change this
MYSQL_PORT="3306"                            # host port to expose
MYSQL_DATA_DIR="/opt/mysql/data"             # persistent data volume on host

# =============================================================================
# Preflight checks
# =============================================================================
[[ $EUID -eq 0 ]] && error "Do NOT run as root. Use a sudo-enabled user."
command -v docker &>/dev/null || error "Docker is not installed. Run setup-server.sh first."

info "Checking Docker is running..."
docker info &>/dev/null || error "Docker daemon is not running. Start it with: sudo systemctl start docker"

# Warn if default passwords are still set
if [[ "$MYSQL_ROOT_PASSWORD" == "change_me_root" || "$MYSQL_PASSWORD" == "change_me_password" ]]; then
    warn "You are using default passwords. Edit the Configuration section at the top of this script before running in production."
    read -rp "Continue anyway? [y/N]: " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || exit 0
fi

# =============================================================================
# 1. Create persistent data directory
# =============================================================================
info "Creating data directory at ${MYSQL_DATA_DIR}..."
sudo mkdir -p "${MYSQL_DATA_DIR}"
sudo chown -R "$USER":"$USER" "${MYSQL_DATA_DIR}"
success "Data directory ready."

# =============================================================================
# 2. Pull MySQL image
# =============================================================================
info "Pulling MySQL ${MYSQL_VERSION} image..."
docker pull "mysql:${MYSQL_VERSION}"
success "Image pulled."

# =============================================================================
# 3. Remove existing container if it exists
# =============================================================================
if docker ps -a --format '{{.Names}}' | grep -q "^${MYSQL_CONTAINER_NAME}$"; then
    warn "Container '${MYSQL_CONTAINER_NAME}' already exists. Removing it..."
    docker rm -f "${MYSQL_CONTAINER_NAME}"
fi

# =============================================================================
# 4. Run MySQL container
# =============================================================================
info "Starting MySQL container '${MYSQL_CONTAINER_NAME}'..."
docker run -d \
    --name "${MYSQL_CONTAINER_NAME}" \
    --restart unless-stopped \
    -e MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD}" \
    -e MYSQL_DATABASE="${MYSQL_DATABASE}" \
    -e MYSQL_USER="${MYSQL_USER}" \
    -e MYSQL_PASSWORD="${MYSQL_PASSWORD}" \
    -p "${MYSQL_PORT}":3306 \
    -v "${MYSQL_DATA_DIR}":/var/lib/mysql \
    "mysql:${MYSQL_VERSION}" \
    --character-set-server=utf8mb4 \
    --collation-server=utf8mb4_unicode_ci

success "MySQL container started."

# =============================================================================
# 5. Wait for MySQL to be ready
# =============================================================================
info "Waiting for MySQL to be ready..."
RETRIES=20
until docker exec "${MYSQL_CONTAINER_NAME}" mysqladmin ping -uroot -p"${MYSQL_ROOT_PASSWORD}" --silent 2>/dev/null; do
    RETRIES=$((RETRIES - 1))
    [[ $RETRIES -eq 0 ]] && error "MySQL did not become ready in time. Check: docker logs ${MYSQL_CONTAINER_NAME}"
    sleep 3
done
success "MySQL is ready."

# =============================================================================
# 6. Summary
# =============================================================================
echo ""
echo -e "${GREEN}============================================================${NC}"
echo -e "${GREEN} MySQL Docker Setup Complete!${NC}"
echo -e "${GREEN}============================================================${NC}"
echo -e "  Container : ${MYSQL_CONTAINER_NAME}"
echo -e "  Image     : mysql:${MYSQL_VERSION}"
echo -e "  Host port : ${MYSQL_PORT}"
echo -e "  Database  : ${MYSQL_DATABASE}"
echo -e "  User      : ${MYSQL_USER}"
echo -e "  Data dir  : ${MYSQL_DATA_DIR}"
echo ""
echo -e "${BLUE}  Useful commands:${NC}"
echo -e "  Connect as root  : docker exec -it ${MYSQL_CONTAINER_NAME} mysql -uroot -p"
echo -e "  Connect as user  : docker exec -it ${MYSQL_CONTAINER_NAME} mysql -u${MYSQL_USER} -p ${MYSQL_DATABASE}"
echo -e "  View logs        : docker logs -f ${MYSQL_CONTAINER_NAME}"
echo -e "  Stop             : docker stop ${MYSQL_CONTAINER_NAME}"
echo -e "  Start            : docker start ${MYSQL_CONTAINER_NAME}"
echo ""
