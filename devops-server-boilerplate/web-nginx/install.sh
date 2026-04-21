#!/usr/bin/env bash
# Boilerplate: Nginx (Ubuntu/Debian) — install, optional site + sites-enabled symlink
set -euo pipefail

[[ "${EUID}" -eq 0 ]] && { echo "Run as a normal user with sudo, not as root."; exit 1; }

# =============================================================================
# CONFIG — site file under /etc/nginx/sites-available, symlink → sites-enabled
# =============================================================================
NGINX_SITE_NAME="${NGINX_SITE_NAME:-my-site}"
NGINX_SERVER_NAME="${NGINX_SERVER_NAME:-localhost}"
# Document root on disk (created if missing)
NGINX_WEB_ROOT="${NGINX_WEB_ROOT:-/var/www/${NGINX_SITE_NAME}/html}"
# Create sites-available file + ln -s to sites-enabled + placeholder page
CREATE_SITE="${CREATE_SITE:-true}"
# Remove Ubuntu/Debian default site symlink so only your vhost answers on :80 (optional)
NGINX_DISABLE_DEFAULT="${NGINX_DISABLE_DEFAULT:-false}"

sudo apt-get update -y
sudo apt-get install -y nginx
sudo systemctl enable --now nginx

AVAILABLE="/etc/nginx/sites-available/${NGINX_SITE_NAME}"
ENABLED="/etc/nginx/sites-enabled/${NGINX_SITE_NAME}"

if [[ "${CREATE_SITE}" == "true" ]]; then
  sudo mkdir -p "${NGINX_WEB_ROOT}"
  echo "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>${NGINX_SITE_NAME}</title></head><body><h1>${NGINX_SITE_NAME}</h1><p>Nginx boilerplate</p></body></html>" \
    | sudo tee "${NGINX_WEB_ROOT}/index.html" >/dev/null
  sudo chown -R www-data:www-data "$(dirname "${NGINX_WEB_ROOT}")"

  sudo tee "${AVAILABLE}" >/dev/null <<EOF
server {
    listen 80;
    listen [::]:80;

    server_name ${NGINX_SERVER_NAME};

    root ${NGINX_WEB_ROOT};
    index index.html;

    location / {
        try_files \$uri \$uri/ =404;
    }
}
EOF

  sudo ln -sf "${AVAILABLE}" "${ENABLED}"

  if [[ "${NGINX_DISABLE_DEFAULT}" == "true" ]] && [[ -L /etc/nginx/sites-enabled/default ]]; then
    sudo rm -f /etc/nginx/sites-enabled/default
  fi

  sudo nginx -t
  sudo systemctl reload nginx
fi

systemctl is-active nginx
echo "Site config: ${AVAILABLE}"
echo "Enabled link:  ${ENABLED} -> ${AVAILABLE}"
