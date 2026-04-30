# DevOps Commands Reference

---

## #-----------# DISK & VOLUME MANAGEMENT #-----------#

### Check Disk Space
```bash
df -h
lsblk
```

### Extend Partition After Volume Resize
```bash
# Extend the partition
sudo growpart /dev/nvme0n1 1

# Extend the filesystem (ext4)
sudo resize2fs /dev/nvme0n1p1

# Extend the filesystem (xfs)
sudo xfs_growfs /

# Verify
df -h
```

### Mount a Newly Attached Volume
```bash
# 1. Check the new volume name
lsblk

# 2. Format the volume (only on first attach — skip if already has data)
sudo mkfs.ext4 /dev/nvme1n1

# 3. Create a mount point
sudo mkdir -p /mnt/data

# 4. Mount it
sudo mount /dev/nvme1n1 /mnt/data

# 5. Verify
df -h | grep /mnt/data

# 6. Make it persist on reboot — get the UUID
sudo blkid /dev/nvme1n1

# 7. Add to /etc/fstab (replace UUID with your value)
echo 'UUID=your-uuid-here /mnt/data ext4 defaults,nofail 0 2' | sudo tee -a /etc/fstab

# 8. Test fstab is valid
sudo mount -a
```

---

## #-----------# DOCKER INSTALL #-----------#

### Fix Permission Denied on Script
```bash
# As root — fix ownership first
chown ubuntu:ubuntu /home/ubuntu/docker.sh
exit

# Back as ubuntu
chmod +x docker.sh
./docker.sh
```

### Add User to Docker Group (no sudo needed)
```bash
sudo usermod -aG docker "${USER}"
# Log out and back in, then test:
docker run --rm hello-world
```

---

## #-----------# DOCKER TROUBLESHOOTING #-----------#

### General Status
```bash
# List running containers
docker ps

# List all containers including stopped
docker ps -a

# Check container logs
docker logs <container_name>

# Follow logs live
docker logs -f <container_name>

# Last 100 lines
docker logs --tail 100 <container_name>
```

### Inspect & Debug
```bash
# Inspect container details (network, mounts, env vars)
docker inspect <container_name>

# Get a shell inside a running container
docker exec -it <container_name> bash

# Check container resource usage
docker stats

# Check docker disk usage
docker system df
```

### Container Not Starting
```bash
# Check exit code and last error
docker ps -a
docker logs <container_name>

# Try running interactively to see errors
docker run -it --rm <image_name> bash
```

### No Space Left on Device
```bash
# Clean up everything unused
docker system prune -af --volumes

# Or selectively:
docker image prune -af        # remove unused images
docker container prune -f     # remove stopped containers
docker volume prune -f        # remove unused volumes
docker network prune -f       # remove unused networks

# Check what is taking space
docker system df -v
```

### Restart / Stop / Remove
```bash
docker restart <container_name>
docker stop <container_name>
docker rm <container_name>
docker rm -f <container_name>   # force remove even if running
```

### Networking
```bash
# List networks
docker network ls

# Inspect a network
docker network inspect <network_name>

# Check what port a container is on
docker port <container_name>
```

---

## #-----------# MYSQL IN DOCKER #-----------#

### Export Credentials Before Running Script
```bash
export MYSQL_ROOT_PASSWORD="mysecurerootpassword"
export MYSQL_DATABASE="mydbname"
export MYSQL_USER="myuser"
export MYSQL_PASSWORD="mysecurepassword"

./mysql.sh
```

### Persist Credentials in ~/.bashrc
```bash
nano ~/.bashrc

# Add at the bottom:
export MYSQL_ROOT_PASSWORD="mysecurerootpassword"
export MYSQL_DATABASE="mydbname"
export MYSQL_USER="myuser"
export MYSQL_PASSWORD="mysecurepassword"

# Reload
source ~/.bashrc
```

### One-liner
```bash
MYSQL_ROOT_PASSWORD="rootpass" MYSQL_DATABASE="mydb" MYSQL_USER="myuser" MYSQL_PASSWORD="mypass" ./mysql.sh
```

### Connect to MySQL
```bash
# As app user
docker exec -it mysql mysql -u app_user -p

# As root
docker exec -it mysql mysql -u root -p
```

### Verify MySQL is Running
```bash
docker ps | grep mysql
```

---

## #-----------# POSTGRESQL IN DOCKER #-----------#

### Export Credentials Before Running Script
```bash
export POSTGRES_USER="myuser"
export POSTGRES_PASSWORD="mysecurepassword"
export POSTGRES_DB="mydbname"

./postgres.sh
```

### Persist Credentials in ~/.bashrc
```bash
nano ~/.bashrc

# Add at the bottom:
export POSTGRES_USER="myuser"
export POSTGRES_PASSWORD="mysecurepassword"
export POSTGRES_DB="mydbname"

# Reload
source ~/.bashrc
```

### Connect to PostgreSQL
```bash
docker exec -it postgres psql -U app_user -d app_db
```

---

## #-----------# CHECK WHICH DATABASE IS INSTALLED #-----------#

```bash
# Check status
sudo systemctl status postgresql
sudo systemctl status mysql

# Check both at once
systemctl list-units --type=service | grep -E 'mysql|postgresql|mariadb'

# Check installed packages
dpkg -l | grep -E 'mysql|postgresql|mariadb'
```

---

## #-----------# NGINX & CERTBOT #-----------#

### Install
```bash
sudo apt update
sudo apt install -y certbot python3-certbot-nginx
```

### Create Nginx Config
```bash
sudo nano /etc/nginx/sites-available/dev.kara-kata.com
```

```nginx
server {
    listen 80;
    server_name dev.kara-kata.com;

    location / {
        proxy_pass http://localhost:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_cache_bypass $http_upgrade;
    }
}
```

### Enable Site & Reload
```bash
sudo ln -s /etc/nginx/sites-available/dev.kara-kata.com /etc/nginx/sites-enabled/
sudo nginx -t
sudo systemctl reload nginx
```

### Issue SSL Certificate
```bash
sudo certbot --nginx -d dev.kara-kata.com
```

### Verify Auto-Renewal
```bash
sudo certbot renew --dry-run
```

### Check Certificate Expiry
```bash
sudo certbot certificates
```

### Cronjob — Renew Every 80 Days
```bash
sudo crontab -e

# Add this line:
0 0 */80 * * certbot renew --quiet --nginx && systemctl reload nginx

# Verify
sudo crontab -l
```

---

## #-----------# SHARE DB CREDENTIALS WITH DEVS #-----------#

### Option 1 — .env File (share via password manager)
```bash
nano ~/.env.mysql
```
```bash
MYSQL_ROOT_PASSWORD="mysecurerootpassword"
MYSQL_DATABASE="mydbname"
MYSQL_USER="myuser"
MYSQL_PASSWORD="mysecurepassword"
MYSQL_HOST="10.0.2.194"
MYSQL_PORT="3306"
```

### Option 2 — AWS Secrets Manager (recommended)
```bash
aws secretsmanager create-secret \
  --name "dev/mysql" \
  --secret-string '{
    "MYSQL_ROOT_PASSWORD":"mysecurerootpassword",
    "MYSQL_DATABASE":"mydbname",
    "MYSQL_USER":"myuser",
    "MYSQL_PASSWORD":"mysecurepassword",
    "MYSQL_HOST":"10.0.2.194",
    "MYSQL_PORT":"3306"
  }'

# Devs fetch it with:
aws secretsmanager get-secret-value --secret-id "dev/mysql"
```

### Option 3 — GitHub Actions Secrets
Go to: **Repo → Settings → Secrets and variables → Actions → New repository secret**

---

## #-----------# USEFUL GENERAL COMMANDS #-----------#

```bash
# Get EC2 public IP
curl ifconfig.me

# Check open ports
sudo ss -tlnp

# Check a specific port
sudo ss -tlnp | grep 3000

# Check running services
systemctl list-units --type=service --state=running

# Tail system logs
sudo journalctl -f

# Check logs for a service
sudo journalctl -u nginx -f
sudo journalctl -u docker -f
```