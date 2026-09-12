# DevOps server boilerplate

Repo index: [`../README.md`](../README.md). EBS reduction: [`../ebs-reduction/README.md`](../ebs-reduction/README.md).

For **Windows** workstations/agents (winget + PowerShell), see **[`../devops-windows-boilerplate`](../devops-windows-boilerplate/README.md)**.

Minimal Ubuntu/Debian-oriented `install.sh` scripts for common server software. Commands and package sources follow **current upstream docs** where possible (Docker apt `docker.sources`, NodeSource LTS, HashiCorp apt, GitHub “latest” for kubectl and restic).

**Convention:** run scripts as a normal user with `sudo`, not as `root`, unless a README says otherwise.

**Configuration:** items that need secrets, ports, domains, or paths include a **`# CONFIG`** block at the top of `install.sh` and a **Configuration** section in that folder’s **README**. Prefer `export VAR=value ./install.sh` over editing files when you rotate credentials.

| Folder | What it installs |
|--------|------------------|
| [runtime-node](runtime-node/README.md) | Node.js (latest LTS via NodeSource) |
| [runtime-python](runtime-python/README.md) | Python 3, pip, venv |
| [runtime-java](runtime-java/README.md) | OpenJDK 21 LTS |
| [runtime-ruby](runtime-ruby/README.md) | rbenv + ruby-build |
| [docker](docker/README.md) | Docker Engine + Compose plugin (official apt repo) |
| [docker-compose-standalone](docker-compose-standalone/README.md) | Compose v2 plugin (if Docker not yet installed) |
| [kubernetes-kubectl](kubernetes-kubectl/README.md) | kubectl (stable / latest from dl.k8s.io) |
| [kubernetes-k3s](kubernetes-k3s/README.md) | k3s pointers |
| [web-nginx](web-nginx/README.md) | Nginx |
| [web-certbot](web-certbot/README.md) | Certbot + nginx plugin |
| [db-mysql-docker](db-mysql-docker/README.md) | MySQL in Docker (`mysql:lts` by default) |
| [db-postgres-docker](db-postgres-docker/README.md) | PostgreSQL in Docker (`postgres:latest`) |
| [db-redis-docker](db-redis-docker/README.md) | Redis in Docker (`redis:alpine`) |
| [db-mongo-docker](db-mongo-docker/README.md) | MongoDB in Docker (`mongo:latest`) |
| [cicd-github-runner-sudoers](cicd-github-runner-sudoers/README.md) | sudoers for CI user (docker + nginx) |
| [cicd-gitlab-runner](cicd-gitlab-runner/README.md) | GitLab Runner (official package repo) |
| [cloud-aws-cli](cloud-aws-cli/README.md) | AWS CLI v2 (current installer zip) |
| [cloud-terraform](cloud-terraform/README.md) | Terraform (HashiCorp apt) |
| [cloud-ansible](cloud-ansible/README.md) | Ansible (`ansible-core` from apt) |
| [monitoring-prometheus](monitoring-prometheus/README.md) | Prometheus (Docker, `latest`) |
| [monitoring-grafana](monitoring-grafana/README.md) | Grafana (Docker, `latest`) |
| [monitoring-node-exporter](monitoring-node-exporter/README.md) | Node Exporter (Docker, `latest`) |
| [monitoring-loki-promtail](monitoring-loki-promtail/README.md) | Loki + Promtail (Docker, `latest`) |
| [monitoring-netdata](monitoring-netdata/README.md) | Netdata kickstart |
| [security-ufw](security-ufw/README.md) | UFW (optional enable) |
| [security-fail2ban](security-fail2ban/README.md) | Fail2ban |
| [security-ssh-hardening](security-ssh-hardening/README.md) | SSH hardening notes |
| [security-crowdsec](security-crowdsec/README.md) | CrowdSec install pointer |
| [utils-base](utils-base/README.md) | git, curl, jq, build tools, etc. |
| [storage-s3cmd](storage-s3cmd/README.md) | s3cmd |
| [storage-rclone](storage-rclone/README.md) | rclone |
| [storage-borgbackup](storage-borgbackup/README.md) | BorgBackup |
| [storage-restic](storage-restic/README.md) | restic (latest GitHub release) |
| [queue-rabbitmq-docker](queue-rabbitmq-docker/README.md) | RabbitMQ (`rabbitmq:management`) |
| [queue-kafka-docker](queue-kafka-docker/README.md) | Kafka KRaft (`apache/kafka:latest` + compose) |

## Usage

```bash
chmod +x install.sh
./install.sh
```

Docker-based scripts assume Docker is installed and your user can run `docker` (see [docker](docker/README.md)).

## Versions

“Latest” is resolved by **upstream** (apt repos, Docker Hub tags, GitHub releases API). For production, **pin** image tags, package versions, or digests after you validate in staging.
