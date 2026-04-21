# Loki + Promtail (Docker Compose)

Deploys **Grafana Loki** and **Promtail**; writes `docker-compose.yml` and `promtail-config.yml` under the stack directory.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `LOKI_IMAGE` | `grafana/loki:latest` | Loki image |
| `PROMTAIL_IMAGE` | `grafana/promtail:latest` | Promtail image |
| `LOKI_HTTP_PORT` | `3100` | Host port → Loki `3100` |
| `LOKI_STACK_DIR` | `~/loki-stack` | Where compose and configs are written |
| `PROMTAIL_LOG_GLOB` | `/var/log/*.log` | Promtail `__path__` glob (inside container; `/var/log` is mounted from host) |

### Example (journal or app logs)

```bash
export PROMTAIL_LOG_GLOB='/var/log/nginx/*.log'
export LOKI_STACK_DIR="${HOME}/loki-stack"
./install.sh
```

Add Grafana datasource URL (if Grafana runs in another compose stack, use Docker network DNS or host IP).

## Prerequisites

- Docker Compose v2

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://grafana.com/docs/loki/latest/
