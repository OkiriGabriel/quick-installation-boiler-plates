# Redis (Docker)

Runs **Redis** with AOF persistence. Optional password via `REDIS_PASSWORD`.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `REDIS_IMAGE` | `redis:alpine` | Docker image |
| `REDIS_HOST_PORT` | `6379` | Host port |
| `REDIS_PASSWORD` | *(empty)* | If set, enables `AUTH` / `--requirepass` |
| `DATA_DIR` | `/opt/redis/data` | AOF/data directory on host |
| `CONTAINER_NAME` | `redis` | Container name |

### Example (with password)

```bash
export REDIS_PASSWORD='your-redis-secret'
./install.sh
```

Connect: `redis-cli -h 127.0.0.1 -p 6379 -a your-redis-secret`

## Prerequisites

- Docker; user in `docker` group

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://hub.docker.com/_/redis
