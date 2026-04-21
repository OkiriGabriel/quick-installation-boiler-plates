# Prometheus (Docker)

Runs **Prometheus** with a bind-mounted `prometheus.yml`.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `PROM_IMAGE` | `prom/prometheus:latest` | Docker image |
| `PROMETHEUS_HTTP_PORT` | `9090` | Host port → container `9090` |
| `PROMETHEUS_CONFIG_DIR` | `~/prometheus-config` | Host directory containing `prometheus.yml` |
| `SCRAPE_INTERVAL` | `15s` | Used only when creating **new** `prometheus.yml` |

If `prometheus.yml` **already exists**, it is **not** overwritten — edit it to add scrape targets (e.g. Node Exporter on `host.docker.internal:9100` or the host IP, depending on your setup).

### Example

```bash
export PROMETHEUS_HTTP_PORT='9090'
export PROMETHEUS_CONFIG_DIR="${HOME}/prometheus-config"
./install.sh
```

Then edit `${PROMETHEUS_CONFIG_DIR}/prometheus.yml` and restart the container:

```bash
docker restart prometheus
```

## Prerequisites

- Docker; user in `docker` group

## Usage

```bash
chmod +x install.sh
./install.sh
```

UI: `http://localhost:9090` (or your chosen host port).

## References

- https://prometheus.io/docs/prometheus/latest/configuration/
