# Nginx

Installs Nginx and (by default) adds a **server block** under `/etc/nginx/sites-available/`, enables it with a **symlink** into `/etc/nginx/sites-enabled/`, writes a placeholder `index.html`, then runs **`nginx -t`** and **`systemctl reload nginx`**.

## Why `ln` under `/etc/nginx`?

On Debian/Ubuntu, vhosts live in:

| Path | Role |
|------|------|
| `/etc/nginx/sites-available/<name>` | Real config file (edit this) |
| `/etc/nginx/sites-enabled/<name>` | Symlink to `sites-available` — only enabled sites are loaded |

The script uses:

```bash
sudo ln -sf /etc/nginx/sites-available/<name> /etc/nginx/sites-enabled/<name>
```

(`-f` replaces an existing symlink.)

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `NGINX_SITE_NAME` | `my-site` | Basename for `sites-available` / `sites-enabled` |
| `NGINX_SERVER_NAME` | `localhost` | `server_name` (space-separated FQDNs when you go to production) |
| `NGINX_WEB_ROOT` | `/var/www/<site>/html` | Document root (created, owned `www-data`) |
| `CREATE_SITE` | `true` | Set to `false` to only install Nginx (no vhost / no `ln`) |
| `NGINX_DISABLE_DEFAULT` | `false` | If `true`, removes `/etc/nginx/sites-enabled/default` (optional; use one default vhost for :80) |

### Example (your domain)

```bash
export NGINX_SITE_NAME='myapp'
export NGINX_SERVER_NAME='example.com www.example.com'
export NGINX_WEB_ROOT='/var/www/myapp/html'
./install.sh
```

Then edit TLS / Certbot when DNS is ready:

```bash
sudo nano /etc/nginx/sites-available/myapp
sudo nginx -t && sudo systemctl reload nginx
```

### Only install the package (no site)

```bash
CREATE_SITE=false ./install.sh
```

## Manual equivalents (if you do it by hand)

```bash
sudo nano /etc/nginx/sites-available/my-site
sudo ln -sf /etc/nginx/sites-available/my-site /etc/nginx/sites-enabled/my-site
sudo nginx -t
sudo systemctl reload nginx
```

## Prerequisites

- Ubuntu or Debian
- `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://nginx.org/en/docs/
- https://wiki.debian.org/Nginx#Configuration
