# Apache Kafka (Docker Compose)

Single-node **KRaft** broker. **`install.sh` regenerates `docker-compose.yml`** from the CONFIG block (on-disk compose matches defaults until you run the script).

## Configuration

Set in **`install.sh`** (CONFIG section) or export before running.

| Variable | Default | Description |
|----------|---------|-------------|
| `KAFKA_IMAGE` | `apache/kafka:latest` | Broker image |
| `KAFKA_HOST_PORT` | `9092` | Host port → container `9092` |
| `CLUSTER_ID` | *(fixed dev ID)* | KRaft cluster id; for a new cluster use `kafka-storage random-uuid` per Kafka docs |
| `KAFKA_ADVERTISED_HOST` | `localhost` | Hostname/IP clients should use |
| `KAFKA_ADVERTISED_PORT` | same as `KAFKA_HOST_PORT` | Port in advertised URL (usually host port) |
| `KAFKA_ADVERTISED_LISTENERS` | built from host/port | Override full `PLAINTEXT://...` string for advanced setups |

### Examples

**Local development (default):**

```bash
./install.sh
```

**Remote clients (replace with your server IP or DNS):**

```bash
export KAFKA_ADVERTISED_HOST='kafka.example.com'
export KAFKA_ADVERTISED_PORT='9092'
./install.sh
```

**Fully custom listener string:**

```bash
export KAFKA_ADVERTISED_LISTENERS='PLAINTEXT://10.0.0.5:9092'
./install.sh
```

## Prerequisites

- Docker Compose v2

## Usage

```bash
chmod +x install.sh
./install.sh
```

## Files

- `install.sh` — CONFIG + generates `docker-compose.yml`
- `docker-compose.yml` — overwritten when `install.sh` runs

## References

- https://hub.docker.com/r/apache/kafka
