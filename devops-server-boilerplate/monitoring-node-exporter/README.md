# Node Exporter (Docker)

Runs **Prometheus Node Exporter** with `--net host` (metrics on **port 9100** on the host).

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `NODE_EXPORTER_IMAGE` | `prom/node-exporter:latest` | Docker image |

Listening address is not exposed via Docker port mapping; the process binds on the host network namespace (`:9100`).

### Prometheus scrape

Add a job to `prometheus.yml` (on the Prometheus host), for example:

```yaml
- job_name: node
  static_configs:
    - targets: ['<server-ip>:9100']
```

If Prometheus runs **inside Docker** on the same machine, use the host gateway IP or `host.docker.internal` (Docker Desktop) / bridge IP (Linux).

## Prerequisites

- Docker; user in `docker` group

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://github.com/prometheus/node_exporter
