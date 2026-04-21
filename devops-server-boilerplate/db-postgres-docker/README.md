# PostgreSQL (Docker)

Runs **PostgreSQL** with a persistent data volume.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `POSTGRES_USER` | `app_user` | Database superuser name |
| `POSTGRES_PASSWORD` | `change_me_password` | Superuser password |
| `POSTGRES_DB` | `app_db` | Database created on first start |
| `POSTGRES_IMAGE` | `postgres:latest` | Docker image (pin in production) |
| `POSTGRES_HOST_PORT` | `5432` | Host port |
| `DATA_DIR` | `/opt/postgres/data` | Host data directory |
| `CONTAINER_NAME` | `postgres` | Container name |

### Example

```bash
export POSTGRES_PASSWORD='secret'
export POSTGRES_DB='myapp'
./install.sh
```

## Prerequisites

- Docker; user in `docker` group

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://hub.docker.com/_/postgres
