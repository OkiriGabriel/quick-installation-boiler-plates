#!/bin/bash
# =============================================================================
# Linux EC2 Discovery Script
# =============================================================================
# Auto-discovers all running Linux EC2 instances in the region
# Completely READ-ONLY — no changes made to any server
#
# Collects:
#   - OS version
#   - Running services
#   - Mount points and disk usage
#   - Attached volumes (lsblk)
#   - What processes are writing to volumes
#   - Recommended new volume sizes
#
# Output:
#   - discovery-report.csv  (one row per volume)
#   - discovery-report.json (full detail)
#   - Uploaded to S3
#
# Usage:
#   bash discovery.sh
#
# Requirements:
#   - AWS CLI configured
#   - Instances must have SSM Agent installed and running
#   - IAM permissions: ssm:SendCommand, ssm:GetCommandInvocation,
#                      ec2:DescribeInstances, ec2:DescribeVolumes,
#                      s3:PutObject
# =============================================================================

set -euo pipefail

# ------------------------------------------------------------------
# CONFIG — update these
# ------------------------------------------------------------------
REGION="eu-west-1"
S3_BUCKET="your-ebs-reports-bucket"
S3_PREFIX="linux-discovery/"
BUFFER_PCT=30           # add 30% buffer on top of used space
MIN_SIZE_GB=20          # minimum new volume size
PARALLEL_LIMIT=10       # max servers to query at once
SSM_TIMEOUT=120         # seconds to wait for SSM response

# Output files
TIMESTAMP=$(date -u +%Y%m%d-%H%M%S)
REPORT_DIR="discovery-${TIMESTAMP}"
CSV_FILE="${REPORT_DIR}/discovery-report.csv"
JSON_FILE="${REPORT_DIR}/discovery-report.json"
LOG_FILE="${REPORT_DIR}/discovery.log"
SUMMARY_FILE="${REPORT_DIR}/summary.txt"

mkdir -p "$REPORT_DIR"

# ------------------------------------------------------------------
# LOGGING
# ------------------------------------------------------------------
log() { echo "$(date +%H:%M:%S)  $*" | tee -a "$LOG_FILE"; }
log_section() {
  log ""
  log "========================================"
  log "$*"
  log "========================================"
}

# ------------------------------------------------------------------
# Auto-discover running Linux EC2 instances
# Covers: Amazon Linux, Ubuntu, CentOS, RHEL, Debian, SUSE, etc.
# Excludes: Windows (AWS sets Platform="windows" only for Windows)
# ------------------------------------------------------------------
discover_linux_instances() {
  log "Auto-discovering running Linux EC2 instances in $REGION..."

  aws ec2 describe-instances \
    --region "$REGION" \
    --filters "Name=instance-state-name,Values=running" \
    --query 'Reservations[*].Instances[*].{
      InstanceId:InstanceId,
      Platform:Platform,
      Name:Tags[?Key==`Name`]|[0].Value
    }' \
    --output json 2>/dev/null | \
  python3 -c "
import json, sys
data = json.load(sys.stdin)
for group in data:
    for inst in group:
        # AWS only sets Platform for Windows; Linux instances have null/missing
        if (inst.get('Platform') or '').lower() == 'windows':
            continue
        iid = inst.get('InstanceId', '')
        name = inst.get('Name') or iid
        if iid:
            print(f'{iid} {name}')
"
}

SERVERS=()
SERVER_NAMES=()

while IFS=" " read -r instance_id server_name; do
  [ -z "$instance_id" ] && continue
  SERVERS+=("$instance_id")
  SERVER_NAMES+=("$server_name")
done < <(discover_linux_instances)

if [ ${#SERVERS[@]} -eq 0 ]; then
  log "ERROR: No running Linux instances found in $REGION"
  exit 1
fi

log "Found ${#SERVERS[@]} running Linux instances"

# ------------------------------------------------------------------
# Send SSM command and get result
# ------------------------------------------------------------------
run_ssm_get_output() {
  local instance_id=$1
  local commands=$2
  local timeout=${3:-$SSM_TIMEOUT}

  local cmd_id
  cmd_id=$(aws ssm send-command \
    --instance-ids "$instance_id" \
    --document-name "AWS-RunShellScript" \
    --region "$REGION" \
    --timeout-seconds "$timeout" \
    --parameters "commands=[\"$commands\"]" \
    --query "Command.CommandId" \
    --output text 2>/dev/null) || echo ""

  [ -z "$cmd_id" ] && echo "ERROR: Failed to send SSM command" && return 1

  local deadline=$((SECONDS + timeout))
  while [ $SECONDS -lt $deadline ]; do
    local status
    status=$(aws ssm get-command-invocation \
      --command-id "$cmd_id" \
      --instance-id "$instance_id" \
      --region "$REGION" \
      --query "Status" \
      --output text 2>/dev/null || echo "Pending")

    case "$status" in
      Success)
        aws ssm get-command-invocation \
          --command-id "$cmd_id" \
          --instance-id "$instance_id" \
          --region "$REGION" \
          --query "StandardOutputContent" \
          --output text 2>/dev/null
        return 0
        ;;
      Failed|Cancelled|TimedOut)
        echo "ERROR: SSM command failed with status $status"
        return 1
        ;;
      *)
        sleep 5
        ;;
    esac
  done

  echo "ERROR: SSM timed out"
  return 1
}

# ------------------------------------------------------------------
# Calculate new volume size
# ------------------------------------------------------------------
calc_new_size() {
  local used_gb=$1
  python3 -c "
import math
used = $used_gb
buffered = used * (1 + $BUFFER_PCT / 100)
rounded = math.ceil(buffered)
print(max(rounded, $MIN_SIZE_GB))
"
}

# ------------------------------------------------------------------
# Get EC2 instance details from AWS
# ------------------------------------------------------------------
get_instance_details() {
  local instance_id=$1

  aws ec2 describe-instances \
    --instance-ids "$instance_id" \
    --region "$REGION" \
    --query 'Reservations[0].Instances[0].{
      InstanceType:InstanceType,
      PrivateIpAddress:PrivateIpAddress,
      State:State.Name,
      AZ:Placement.AvailabilityZone,
      Tags:Tags
    }' \
    --output json 2>/dev/null || echo "{}"
}

# ------------------------------------------------------------------
# Get volumes attached to instance
# ------------------------------------------------------------------
get_instance_volumes() {
  local instance_id=$1

  aws ec2 describe-instances \
    --instance-ids "$instance_id" \
    --region "$REGION" \
    --query 'Reservations[0].Instances[0].BlockDeviceMappings[*].{
      Device:DeviceName,
      VolumeId:Ebs.VolumeId
    }' \
    --output json 2>/dev/null || echo "[]"
}

# ------------------------------------------------------------------
# Get volume details
# ------------------------------------------------------------------
get_volume_details() {
  local volume_id=$1

  aws ec2 describe-volumes \
    --volume-ids "$volume_id" \
    --region "$REGION" \
    --query 'Volumes[0].{
      Size:Size,
      VolumeType:VolumeType,
      State:State,
      AZ:AvailabilityZone,
      Iops:Iops,
      Throughput:Throughput
    }' \
    --output json 2>/dev/null || echo "{}"
}

# ------------------------------------------------------------------
# Discover a single server
# ------------------------------------------------------------------
discover_server() {
  local instance_id=$1
  local server_name=$2
  local output_file="${REPORT_DIR}/server-${instance_id}.json"

  log "Discovering: $server_name ($instance_id)"

  # Check SSM is available
  local ssm_status
  ssm_status=$(aws ssm describe-instance-information \
    --filters "Key=InstanceIds,Values=$instance_id" \
    --region "$REGION" \
    --query "InstanceInformationList[0].PingStatus" \
    --output text 2>/dev/null || echo "Unknown")

  if [ "$ssm_status" != "Online" ]; then
    log "WARNING: SSM not online for $instance_id (status: $ssm_status) — skipping"
    echo "{\"instance_id\":\"$instance_id\",\"server_name\":\"$server_name\",\"ssm_status\":\"$ssm_status\",\"error\":\"SSM not available\"}" > "$output_file"
    return
  fi

  # ------------------------------------------------------------------
  # Collect all info via single SSM command (efficient)
  # ------------------------------------------------------------------
  local discovery_output
  discovery_output=$(run_ssm_get_output "$instance_id" \
'#!/bin/bash
echo "=== OS ==="
cat /etc/os-release 2>/dev/null || cat /etc/redhat-release 2>/dev/null || echo "Unknown"

echo "=== HOSTNAME ==="
hostname

echo "=== UPTIME ==="
uptime

echo "=== DISK USAGE ==="
df -h --output=source,fstype,size,used,avail,pcent,target 2>/dev/null | grep -v tmpfs | grep -v devtmpfs

echo "=== BLOCK DEVICES ==="
lsblk -o NAME,SIZE,TYPE,MOUNTPOINT,FSTYPE 2>/dev/null

echo "=== RUNNING SERVICES ==="
systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | head -30 || \
  service --status-all 2>&1 | grep "+" | head -30 || echo "Cannot determine services"

echo "=== TOP PROCESSES ==="
ps aux --sort=-%cpu | head -10

echo "=== WHAT IS WRITING TO DISK ==="
lsof +D / 2>/dev/null | grep -v "COMMAND\|grep" | awk "{print \$1,\$2,\$9}" | sort -u | head -20 || \
  echo "lsof not available"

echo "=== LARGE DIRECTORIES ==="
du -h --max-depth=2 / 2>/dev/null | sort -rh | head -20 || \
  du -sh /* 2>/dev/null | sort -rh | head -20

echo "=== CRON JOBS ==="
crontab -l 2>/dev/null || echo "No crontab"
ls /etc/cron.d/ 2>/dev/null || echo "No cron.d"

echo "=== DOCKER CONTAINERS ==="
docker ps 2>/dev/null || echo "Docker not running or not installed"

echo "=== NETWORK CONNECTIONS ==="
ss -tlnp 2>/dev/null | head -20 || netstat -tlnp 2>/dev/null | head -20 || echo "Cannot determine connections"

echo "=== DISK IO ==="
iostat -x 1 2 2>/dev/null | tail -20 || echo "iostat not available"

echo "=== FSTAB ==="
cat /etc/fstab 2>/dev/null

echo "=== END ==="' 120)

  # ------------------------------------------------------------------
  # Get AWS-level details
  # ------------------------------------------------------------------
  local instance_details
  instance_details=$(get_instance_details "$instance_id")

  local instance_type az private_ip state
  instance_type=$(echo "$instance_details" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('InstanceType','unknown'))" 2>/dev/null || echo "unknown")
  az=$(echo "$instance_details" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('AZ','unknown'))" 2>/dev/null || echo "unknown")
  private_ip=$(echo "$instance_details" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('PrivateIpAddress','unknown'))" 2>/dev/null || echo "unknown")
  state=$(echo "$instance_details" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('State','unknown'))" 2>/dev/null || echo "unknown")

  # Get attached volumes
  local volumes_json
  volumes_json=$(get_instance_volumes "$instance_id")

  # ------------------------------------------------------------------
  # Parse disk usage from SSM output
  # ------------------------------------------------------------------
  local disk_section
  disk_section=$(echo "$discovery_output" | awk '/=== DISK USAGE ===/,/=== BLOCK DEVICES ===/' | grep -v "===" | grep -v "^$" | grep -v "^Filesystem")

  # ------------------------------------------------------------------
  # Build JSON output
  # ------------------------------------------------------------------
  python3 << PYEOF > "$output_file"
import json, re, math

instance_id = "$instance_id"
server_name = "$server_name"
instance_type = "$instance_type"
az = "$az"
private_ip = "$private_ip"
state = "$state"
buffer_pct = $BUFFER_PCT
min_size = $MIN_SIZE_GB

raw_output = """$discovery_output"""

# Parse OS
os_match = re.search(r'PRETTY_NAME="([^"]+)"', raw_output)
os_version = os_match.group(1) if os_match else "Unknown"
if os_version == "Unknown":
    rh_match = re.search(r'=== OS ===\n(.+)\n', raw_output)
    os_version = rh_match.group(1) if rh_match else "Unknown"

# Parse hostname
hostname_match = re.search(r'=== HOSTNAME ===\n(.+)\n', raw_output)
hostname = hostname_match.group(1).strip() if hostname_match else instance_id

# Parse disk usage
volumes = []
disk_section = re.search(r'=== DISK USAGE ===(.*?)=== BLOCK DEVICES ===', raw_output, re.DOTALL)
if disk_section:
    for line in disk_section.group(1).strip().split('\n'):
        parts = line.split()
        if len(parts) >= 7 and parts[0] != 'Filesystem':
            source = parts[0]
            fstype = parts[1]
            size_str = parts[2]
            used_str = parts[3]
            avail_str = parts[4]
            pct_str = parts[5]
            mount = parts[6]

            # Skip system mounts
            if mount in ['/', '/boot', '/boot/efi'] and source.startswith('/dev/xvda'):
                continue
            if mount.startswith('/sys') or mount.startswith('/proc') or mount.startswith('/dev/loop'):
                continue

            # Convert sizes to GB
            def to_gb(s):
                s = s.upper()
                try:
                    if s.endswith('T'): return float(s[:-1]) * 1024
                    elif s.endswith('G'): return float(s[:-1])
                    elif s.endswith('M'): return float(s[:-1]) / 1024
                    elif s.endswith('K'): return float(s[:-1]) / 1024 / 1024
                    else: return float(s)
                except: return 0

            size_gb = to_gb(size_str)
            used_gb = to_gb(used_str)
            avail_gb = to_gb(avail_str)
            pct_used = int(pct_str.replace('%','')) if pct_str != '-' else 0

            # Calculate new size
            new_size_gb = max(math.ceil(used_gb * (1 + buffer_pct/100)), min_size)
            saving_gb = round(size_gb - new_size_gb, 1)
            saving_pct = round((saving_gb / size_gb * 100), 1) if size_gb > 0 else 0

            volumes.append({
                "mount_point": mount,
                "device": source,
                "fstype": fstype,
                "current_size_gb": round(size_gb, 1),
                "used_gb": round(used_gb, 1),
                "avail_gb": round(avail_gb, 1),
                "pct_used": pct_used,
                "recommended_new_size_gb": new_size_gb,
                "saving_gb": saving_gb,
                "saving_pct": saving_pct,
                "worth_reducing": saving_gb > 50  # only flag if saving > 50GB
            })

# Parse running services
services = []
svc_section = re.search(r'=== RUNNING SERVICES ===(.*?)=== TOP PROCESSES ===', raw_output, re.DOTALL)
if svc_section:
    for line in svc_section.group(1).strip().split('\n'):
        if line.strip() and not line.startswith('Cannot'):
            svc = line.split()[0] if line.split() else ''
            if svc and svc.endswith('.service'):
                services.append(svc.replace('.service',''))

# Parse docker containers
docker_running = 'docker ps' in raw_output and 'CONTAINER ID' in raw_output

# Parse top processes
top_section = re.search(r'=== TOP PROCESSES ===(.*?)=== WHAT IS WRITING', raw_output, re.DOTALL)
top_processes = []
if top_section:
    for line in top_section.group(1).strip().split('\n')[1:6]:
        parts = line.split()
        if len(parts) >= 11:
            top_processes.append({
                "user": parts[0],
                "cpu": parts[2],
                "mem": parts[3],
                "command": ' '.join(parts[10:])[:50]
            })

# Build final JSON
result = {
    "instance_id": instance_id,
    "server_name": server_name,
    "hostname": hostname,
    "private_ip": private_ip,
    "instance_type": instance_type,
    "availability_zone": az,
    "state": state,
    "os_version": os_version,
    "ssm_status": "Online",
    "running_services": services,
    "docker_running": docker_running,
    "top_processes": top_processes,
    "volumes": volumes,
    "total_current_gb": round(sum(v['current_size_gb'] for v in volumes), 1),
    "total_new_gb": round(sum(v['recommended_new_size_gb'] for v in volumes), 1),
    "total_saving_gb": round(sum(v['saving_gb'] for v in volumes), 1),
    "volumes_worth_reducing": sum(1 for v in volumes if v['worth_reducing']),
    "raw_discovery": raw_output[:5000]  # first 5000 chars for reference
}

print(json.dumps(result, indent=2))
PYEOF

  log "  ✅ Done: $server_name — $(python3 -c "import json; d=json.load(open('$output_file')); print(f\"Total saving: {d['total_saving_gb']}GB across {len(d['volumes'])} volumes\")" 2>/dev/null || echo "parsed")"
}

# ------------------------------------------------------------------
# Generate CSV from all JSON files — clean Excel-friendly format
# ------------------------------------------------------------------
generate_csv() {
  log "Generating CSV report..."

  python3 << PYEOF > "$CSV_FILE"
import json, glob, csv, sys

files = sorted(glob.glob("${REPORT_DIR}/server-*.json"))

# CSV columns — clean and Excel friendly
headers = [
    "Instance ID",
    "Server Name",
    "Hostname",
    "Private IP",
    "Instance Type",
    "Availability Zone",
    "OS Version",
    "SSM Status",
    "Mount Point",
    "Device",
    "Filesystem",
    "Current Size (GB)",
    "Used (GB)",
    "Available (GB)",
    "Used %",
    "Recommended New Size (GB)",
    "Saving (GB)",
    "Saving %",
    "Worth Reducing",
    "Running Services",
    "Docker Running",
    "Error"
]

rows = []

for f in files:
    try:
        with open(f) as fp:
            d = json.load(fp)

        instance_id   = d.get("instance_id", "")
        server_name   = d.get("server_name", "")
        hostname      = d.get("hostname", "")
        private_ip    = d.get("private_ip", "")
        instance_type = d.get("instance_type", "")
        az            = d.get("availability_zone", "")
        os_version    = d.get("os_version", "")
        ssm_status    = d.get("ssm_status", "Unknown")
        services      = " | ".join(d.get("running_services", [])[:8])
        docker        = "Yes" if d.get("docker_running") else "No"
        error         = d.get("error", "")

        if error:
            rows.append([
                instance_id, server_name, "", "", "", "", "",
                ssm_status, "", "", "", "", "", "", "", "", "", "",
                "", "", "", error
            ])
        elif not d.get("volumes"):
            rows.append([
                instance_id, server_name, hostname, private_ip,
                instance_type, az, os_version, ssm_status,
                "No data volumes found", "", "", "", "", "", "",
                "", "", "", "", services, docker, ""
            ])
        else:
            for v in d["volumes"]:
                rows.append([
                    instance_id,
                    server_name,
                    hostname,
                    private_ip,
                    instance_type,
                    az,
                    os_version,
                    ssm_status,
                    v.get("mount_point", ""),
                    v.get("device", ""),
                    v.get("fstype", ""),
                    v.get("current_size_gb", ""),
                    v.get("used_gb", ""),
                    v.get("avail_gb", ""),
                    str(v.get("pct_used", "")) + "%",
                    v.get("recommended_new_size_gb", ""),
                    v.get("saving_gb", ""),
                    str(v.get("saving_pct", "")) + "%",
                    "Yes" if v.get("worth_reducing") else "No",
                    services,
                    docker,
                    ""
                ])
    except Exception as e:
        rows.append(["ERROR", f, "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", str(e)])

writer = csv.writer(sys.stdout)
writer.writerow(headers)
writer.writerows(rows)
PYEOF

  log "CSV saved: $CSV_FILE"
  log "Rows: $(wc -l < "$CSV_FILE")"
}

# ------------------------------------------------------------------
# Generate summary
# ------------------------------------------------------------------
generate_summary() {
  log "Generating summary..."

  python3 << PYEOF > "$SUMMARY_FILE"
import json, os, glob

files = glob.glob("${REPORT_DIR}/server-*.json")
total_servers = len(files)
ssm_ok = 0
ssm_fail = 0
total_current_gb = 0
total_new_gb = 0
total_saving_gb = 0
volumes_to_reduce = 0
os_counts = {}
service_counts = {}
errors = []

for f in files:
    try:
        with open(f) as fp:
            d = json.load(fp)

        if d.get("error"):
            ssm_fail += 1
            errors.append(f"{d['instance_id']}: {d['error']}")
            continue

        ssm_ok += 1
        total_current_gb += d.get("total_current_gb", 0)
        total_new_gb += d.get("total_new_gb", 0)
        total_saving_gb += d.get("total_saving_gb", 0)
        volumes_to_reduce += d.get("volumes_worth_reducing", 0)

        os_ver = d.get("os_version", "Unknown")
        os_counts[os_ver] = os_counts.get(os_ver, 0) + 1

        for svc in d.get("running_services", []):
            service_counts[svc] = service_counts.get(svc, 0) + 1

    except Exception as e:
        errors.append(f"{f}: {e}")

print("=" * 60)
print("EBS DISCOVERY SUMMARY")
print("=" * 60)
print(f"Total servers:        {total_servers}")
print(f"SSM accessible:       {ssm_ok}")
print(f"SSM failed:           {ssm_fail}")
print()
print(f"Total current storage: {total_current_gb:.1f} GB ({total_current_gb/1024:.1f} TB)")
print(f"Total after reduction: {total_new_gb:.1f} GB ({total_new_gb/1024:.1f} TB)")
print(f"Total savings:         {total_saving_gb:.1f} GB ({total_saving_gb/1024:.1f} TB)")
print(f"Volumes worth reducing: {volumes_to_reduce}")
print()
print("OS Distribution:")
for os, count in sorted(os_counts.items(), key=lambda x: -x[1]):
    print(f"  {count:3d}x  {os}")
print()
print("Top Running Services:")
for svc, count in sorted(service_counts.items(), key=lambda x: -x[1])[:15]:
    print(f"  {count:3d}x  {svc}")
print()
if errors:
    print("Errors:")
    for e in errors:
        print(f"  - {e}")
print("=" * 60)
PYEOF

  cat "$SUMMARY_FILE"
}

# ------------------------------------------------------------------
# Generate combined JSON
# ------------------------------------------------------------------
generate_json() {
  log "Generating combined JSON..."
  python3 << PYEOF > "$JSON_FILE"
import json, glob

files = glob.glob("${REPORT_DIR}/server-*.json")
results = []
for f in sorted(files):
    try:
        with open(f) as fp:
            results.append(json.load(fp))
    except:
        pass

print(json.dumps({"timestamp": "$TIMESTAMP", "total_servers": len(results), "servers": results}, indent=2))
PYEOF
  log "JSON saved: $JSON_FILE"
}

# ------------------------------------------------------------------
# Push results to S3
# ------------------------------------------------------------------
push_to_s3() {
  log_section "Uploading results to S3"
  local s3_path="s3://${S3_BUCKET}/${S3_PREFIX}${TIMESTAMP}/"

  aws s3 cp "$CSV_FILE" "${s3_path}discovery-report.csv" --region "$REGION" && \
    log "CSV uploaded ✅"
  aws s3 cp "$JSON_FILE" "${s3_path}discovery-report.json" --region "$REGION" && \
    log "JSON uploaded ✅"
  aws s3 cp "$SUMMARY_FILE" "${s3_path}summary.txt" --region "$REGION" && \
    log "Summary uploaded ✅"
  aws s3 cp "$LOG_FILE" "${s3_path}discovery.log" --region "$REGION" && \
    log "Log uploaded ✅"

  # Upload individual server files
  for json_file in "$REPORT_DIR"/server-*.json; do
    [ -f "$json_file" ] || continue
    aws s3 cp "$json_file" "${s3_path}servers/$(basename "$json_file")" --region "$REGION" 2>/dev/null || true
  done

  log ""
  log "All results uploaded to: $s3_path"
  log ""
  log "View CSV:"
  log "  aws s3 cp ${s3_path}discovery-report.csv . --region $REGION && cat discovery-report.csv"
  log ""
  log "View summary:"
  log "  aws s3 cp ${s3_path}summary.txt . --region $REGION && cat summary.txt"
}

# =============================================================================
# MAIN
# =============================================================================

log_section "EBS Discovery Script — $(date)"
log "Region: $REGION"
log "S3 Bucket: $S3_BUCKET"
log "Buffer: ${BUFFER_PCT}%"
log "Output: $REPORT_DIR/"
log ""

# Check AWS CLI works
aws sts get-caller-identity --region "$REGION" > /dev/null 2>&1 || {
  log "ERROR: AWS CLI not configured or no permissions"
  exit 1
}

log "AWS credentials verified ✅"

# ------------------------------------------------------------------
# Process servers in parallel batches
# ------------------------------------------------------------------
log_section "Discovering ${#SERVERS[@]} Linux servers (${PARALLEL_LIMIT} at a time)"

PIDS=()
COUNT=0
TOTAL=${#SERVERS[@]}

for i in "${!SERVERS[@]}"; do
  instance_id="${SERVERS[$i]}"
  server_name="${SERVER_NAMES[$i]}"

  # Launch discovery in background
  discover_server "$instance_id" "$server_name" &
  PIDS+=($!)
  COUNT=$((COUNT + 1))

  # Wait if we hit parallel limit
  if [ ${#PIDS[@]} -ge "$PARALLEL_LIMIT" ]; then
    log "Waiting for batch to complete (${#PIDS[@]} running)..."
    for pid in "${PIDS[@]}"; do
      wait "$pid" 2>/dev/null || true
    done
    PIDS=()
    log "Batch complete — ${COUNT}/${TOTAL} servers processed"
  fi
done

# Wait for remaining
if [ ${#PIDS[@]} -gt 0 ]; then
  log "Waiting for final batch..."
  for pid in "${PIDS[@]}"; do
    wait "$pid" 2>/dev/null || true
  done
fi

log "All servers discovered ✅"

# ------------------------------------------------------------------
# Generate reports
# ------------------------------------------------------------------
log_section "Generating Reports"
generate_csv
generate_json
generate_summary

# ------------------------------------------------------------------
# Upload to S3
# ------------------------------------------------------------------
push_to_s3

log_section "Discovery Complete"
log "Local reports: $REPORT_DIR/"
log "S3 reports:    s3://${S3_BUCKET}/${S3_PREFIX}${TIMESTAMP}/"
log ""
log "Next steps:"
log "  1. Review discovery-report.csv"
log "  2. Check summary.txt for overview"
log "  3. Identify which servers/volumes to reduce"
log "  4. Run ebs_reducer_linux.sh"