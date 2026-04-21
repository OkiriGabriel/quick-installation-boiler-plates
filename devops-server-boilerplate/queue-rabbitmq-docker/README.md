# RabbitMQ (Docker)

Runs **RabbitMQ** with the management plugin (web UI).

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `RABBIT_USER` | `admin` | Default broker user |
| `RABBIT_PASS` | `change_me_password` | Default broker password |
| `RABBIT_IMAGE` | `rabbitmq:management` | Docker image |
| `RABBIT_AMQP_PORT` | `5672` | AMQP port on host |
| `RABBIT_MGMT_PORT` | `15672` | Management UI on host |
| `DATA_DIR` | `/opt/rabbitmq/data` | Persistent data |
| `CONTAINER_NAME` | `rabbitmq` | Container name |

### Example

```bash
export RABBIT_USER='app'
export RABBIT_PASS='secret'
export RABBIT_MGMT_PORT='15672'
./install.sh
```

- AMQP: `localhost:${RABBIT_AMQP_PORT}`
- UI: `http://localhost:${RABBIT_MGMT_PORT}`

## Prerequisites

- Docker; user in `docker` group

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://hub.docker.com/_/rabbitmq
