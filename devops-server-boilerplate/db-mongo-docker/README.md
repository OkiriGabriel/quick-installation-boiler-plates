# MongoDB (Docker)

Runs **MongoDB** with root user credentials on first init.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `MONGO_USER` | `app_user` | Root username (`MONGO_INITDB_ROOT_USERNAME`) |
| `MONGO_PASSWORD` | `change_me_password` | Root password |
| `MONGO_IMAGE` | `mongo:latest` | Docker image |
| `MONGO_HOST_PORT` | `27017` | Host port |
| `DATA_DIR` | `/opt/mongo/data` | Host data directory |
| `CONTAINER_NAME` | `mongo` | Container name |

### Example

```bash
export MONGO_USER='admin'
export MONGO_PASSWORD='strong-secret'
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

- https://hub.docker.com/_/mongo
