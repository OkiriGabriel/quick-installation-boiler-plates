# Grafana (Docker)

Runs **Grafana** with a persistent volume.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `GRAFANA_IMAGE` | `grafana/grafana:latest` | Docker image |
| `GRAFANA_HTTP_PORT` | `3000` | Host port → container `3000` |
| `GRAFANA_DATA_DIR` | `~/grafana-data` | Grafana data/plugins on host |
| `GF_SECURITY_ADMIN_USER` | `admin` | Initial admin username |
| `GF_SECURITY_ADMIN_PASSWORD` | `change_me_admin` | Initial admin password — **change after login** |

### Example

```bash
export GF_SECURITY_ADMIN_PASSWORD='use-a-long-random-secret'
export GRAFANA_HTTP_PORT='3000'
./install.sh
```

Optional [Grafana env vars](https://grafana.com/docs/grafana/latest/setup-grafana/configure-grafana/#override-configuration-with-environment-variables) can be added by editing `install.sh` and passing extra `-e` flags to `docker run`.

## Prerequisites

- Docker; user in `docker` group

## Usage

```bash
chmod +x install.sh
./install.sh
```

Open `http://localhost:${GRAFANA_HTTP_PORT}`.

## References

- https://grafana.com/docs/grafana/latest/setup-grafana/installation/docker/
