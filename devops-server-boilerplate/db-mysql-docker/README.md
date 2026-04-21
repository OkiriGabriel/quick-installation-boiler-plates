# MySQL (Docker)

Runs **MySQL** in Docker with a persistent data directory.

## Configuration

All variables can be set **in `install.sh`** (CONFIG block) or **exported** before running.

| Variable | Default | Description |
|----------|---------|-------------|
| `MYSQL_ROOT_PASSWORD` | `change_me_root` | Root password (required) |
| `MYSQL_DATABASE` | `app_db` | Database created on first start |
| `MYSQL_USER` | `app_user` | Application user |
| `MYSQL_PASSWORD` | `change_me_password` | Application user password |
| `MYSQL_IMAGE` | `mysql:lts` | Docker image tag |
| `MYSQL_HOST_PORT` | `3306` | Host port mapped to MySQL |
| `DATA_DIR` | `/opt/mysql/data` | Host path for `/var/lib/mysql` |
| `CONTAINER_NAME` | `mysql` | Container name |

### Example

```bash
export MYSQL_ROOT_PASSWORD='strong-root'
export MYSQL_DATABASE='myapp'
export MYSQL_USER='myapp'
export MYSQL_PASSWORD='strong-app'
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

- https://hub.docker.com/_/mysql
