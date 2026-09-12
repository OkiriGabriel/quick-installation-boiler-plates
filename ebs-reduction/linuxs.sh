#!/bin/bash
# =============================================================================
# Linux EBS Volume Reducer — Batch Script (No Temp Instances)
# =============================================================================
# Process:
#   PHASE 1 — Snapshots (all servers in batch, parallel, NO instance stop)
#   PHASE 2 — Create new smaller volumes and attach to same instance
#   PHASE 3 — Format new volumes
#   PHASE 4 — rsync bulk copy (service running, no downtime)
#   PHASE 5 — Stop service, delta rsync, swap mount, start service
#
# Usage:
#   Dry run wave 1:  bash linuxs.sh --dry-run --wave 1
#   Live run wave 1: bash linuxs.sh --wave 1
#   Single server:   bash linuxs.sh --server xxxxxx-search12
#   All waves:       bash linuxs.sh
#
# NOTE: LVM volumes (vg_log, vg_app) are flagged and skipped —
#       they need manual handling (different resize process).
# =============================================================================

set -euo pipefail

# ------------------------------------------------------------------
# CONFIG
# ------------------------------------------------------------------
REGION="eu-west-1"
DRY_RUN=false
TARGET_SERVER=""
TARGET_WAVE=""
LOG_DIR="logs"
S3_BUCKET="ebs-reports-xxxxxxxxxxxx-eu-west-1"
S3_PREFIX="linux-reduction-logs/"
RSYNC_CHECK_INTERVAL=120
RSYNC_TIMEOUT=28800
BATCH_SIZE=3

mkdir -p "$LOG_DIR"

# ------------------------------------------------------------------
# SERVER DEFINITIONS
# Format: INSTANCE_ID|OLD_VOL_ID|MOUNT_POINT|DEVICE|NEW_SIZE_GB|SERVICE|AZ|WAVE|LVM
# LVM=1 means LVM volume — will be skipped with instructions
# ------------------------------------------------------------------
declare -A SERVERS

# Wave 1 — Pilot (smallest savings, safest to test first)
# SERVERS["xxxxxx-docker"]="i-0xxxxxxxxxxxxxxx1|vol-0xxxxxxxxxxxxxxx1|/opt|/dev/nvme1n1p1|10|docker|eu-west-1a|1|0"
# SERVERS["xxxxxx-be01_cosmos"]="i-0xxxxxxxxxxxxxxx2|vol-0xxxxxxxxxxxxxxx2|/opt/cosmos|/dev/nvme1n1|10|docker|eu-west-1a|1|0"
# SERVERS["xxxxxx-be01_var"]="i-0xxxxxxxxxxxxxxx2|vol-0xxxxxxxxxxxxxxx3|/opt/cosmos_var|/dev/nvme2n1|10|docker|eu-west-1a|1|0"

# Wave 2 — Small/medium volumes
SERVERS["xxxxxx-mobiledev_log"]="i-0xxxxxxxxxxxxxxxa|vol-0xxxxxxxxxxxxxxxa|/opt/cosmos_log|/dev/nvme2n1p1|10|docker|eu-west-1a|2|0"
SERVERS["xxxxxx-mobiledev_cosmos"]="i-0xxxxxxxxxxxxxxxa|vol-0xxxxxxxxxxxxxxxb|/opt/cosmos|/dev/nvme3n1p1|10|docker|eu-west-1a|2|0"
SERVERS["xxxxxx-mobiledev_var"]="i-0xxxxxxxxxxxxxxxa|vol-0xxxxxxxxxxxxxxxc|/opt/cosmos_var|/dev/nvme1n1p1|10|docker|eu-west-1a|2|0"

# Wave 3 — Medium volumes
SERVERS["xxxxxx-fe11"]="i-0xxxxxxxxxxxxxxxb|vol-0xxxxxxxxxxxxxxxd|/opt/cosmos|/dev/nvme1n1p1|10|docker|eu-west-1a|3|0"
SERVERS["xxxxxx-fe01"]="i-0xxxxxxxxxxxxxxxc|vol-0xxxxxxxxxxxxxxxe|/opt/cosmos|/dev/nvme1n1|10|docker|eu-west-1a|3|0"
SERVERS["xxxxxx-app01"]="i-0xxxxxxxxxxxxxxxd|vol-0xxxxxxxxxxxxxxxf|/opt/cosmos|/dev/nvme1n1|29|docker|eu-west-1a|3|0"

# Wave 4 — Medium/large volume
SERVERS["xxxxxx-nifi1"]="i-0xxxxxxxxxxxxxxxe|vol-0xxxxxxxxxxxxxxxg|/opt/containers|/dev/nvme1n1p1|75|docker|eu-west-1a|4|0"
# SERVERS["xxxxxx-mongo01"]="i-0xxxxxxxxxxxxxxx3|vol-0xxxxxxxxxxxxxxx5|/opt/cosmos_var|/dev/nvme1n1|38|docker|eu-west-1a|4|0"
# SERVERS["xxxxxx-be01_log"]="i-0xxxxxxxxxxxxxxx2|vol-0xxxxxxxxxxxxxxx4|/opt/cosmos_log|/dev/nvme3n1|88|docker|eu-west-1a|4|0"

# Wave 5 — Large volumes
SERVERS["xxxxxx-ch01"]="i-0xxxxxxxxxxxxxxxf|vol-0xxxxxxxxxxxxxxxh|/opt/containers|/dev/nvme1n1p1|267|docker|eu-west-1a|5|0"
# SERVERS["xxxxxx-services"]="i-0xxxxxxxxxxxxxxx5|vol-0xxxxxxxxxxxxxxx7|/opt|/dev/nvme1n1p1|268|docker|eu-west-1a|5|0"
# SERVERS["xxxxxx-db01"]="i-abcdef12|vol-0xxxxxxxxxxxxxxx8|/dbxxxxxx|/dev/nvme2n1p1|392|slapd|eu-west-1a|5|0"

# Wave 6 — Biggest volumes
# SERVERS["xxxxxx-server01"]="i-0xxxxxxxxxxxxxxx6|vol-0xxxxxxxxxxxxxxx9|/opt|/dev/nvme1n1p1|116|docker|eu-west-1a|6|0"
SERVERS["xxxxxx-search12"]="i-0xxxxxxxxxxxxxxxg|vol-0xxxxxxxxxxxxxxxi|/data|/dev/nvme1n1|1200|docker|eu-west-1a|6|0"

# LVM volumes — flagged, will be skipped with instructions
SERVERS["xxxxxx-demofe01_log"]="i-0xxxxxxxxxxxxxxxh|vol-ab123456|/opt/cosmos_log|/dev/mapper/vg_log-lv_log|27|docker|eu-west-1a|2|1"
SERVERS["xxxxxx-demofe01_cosmos"]="i-0xxxxxxxxxxxxxxxh|vol-12abcdef|/opt/cosmos|/dev/mapper/vg_app-lv_app|10|docker|eu-west-1a|2|1"
# SERVERS["xxxxxx-be02_log"]="i-0xxxxxxxxxxxxxxx4|vol-12345678|/opt/cosmos_log|/dev/mapper/vg_log-lv_log|85|docker|eu-west-1a|4|1"
# SERVERS["xxxxxx-be02_cosmos"]="i-0xxxxxxxxxxxxxxx4|vol-abcdef12|/opt/cosmos|/dev/mapper/vg_app-lv_app|14|docker|eu-west-1a|4|1"
# SERVERS["xxxxxx-be02_docker"]="i-0xxxxxxxxxxxxxxx4|vol-0xxxxxxxxxxxxxxx6|/var/lib/docker|/dev/nvme3n1|33|docker|eu-west-1a|4|0"

# Wave order for processing
WAVES=(1 2 3 4 5 6)

# ------------------------------------------------------------------
# FIX 1 — Parse args with while/shift (space-separated args work correctly)
# ------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run)
      DRY_RUN=true
      ;;
    --server=*)
      TARGET_SERVER="${1#*=}"
      ;;
    --server)
      shift
      TARGET_SERVER="${1:-}"
      ;;
    --wave=*)
      TARGET_WAVE="${1#*=}"
      ;;
    --wave)
      shift
      TARGET_WAVE="${1:-}"
      ;;
  esac
  shift
done

# ------------------------------------------------------------------
# LOGGING
# ------------------------------------------------------------------
MAIN_LOG="$LOG_DIR/ebs-linux-$(date -u +%Y%m%d-%H%M%S).log"
log() {
  local msg
  msg="$(date +%H:%M:%S)  $*"
  echo "$msg" >&2
  echo "$msg" >> "$MAIN_LOG"
}
log_section() {
  log ""
  log "========================================"
  log "$*"
  log "========================================"
}

# ------------------------------------------------------------------
# FIX 2 — Parse server config with ":- " default to satisfy set -u
# ------------------------------------------------------------------
get_field() {
  local key=$1
  local field=$2
  local val="${SERVERS[$key]:-}"
  echo "$val" | cut -d'|' -f"$field"
}

instance_id()  { get_field "$1" 1; }
old_vol_id()   { get_field "$1" 2; }
mount_point()  { get_field "$1" 3; }
device()       { get_field "$1" 4; }
new_size_gb()  { get_field "$1" 5; }
service()      { get_field "$1" 6; }
az()           { get_field "$1" 7; }
wave()         { get_field "$1" 8; }
is_lvm()       { get_field "$1" 9; }

# ------------------------------------------------------------------
# AWS helpers
# ------------------------------------------------------------------

# ssm_json_param <script_string>
# Safely JSON-encodes a multi-line shell script into the SSM
# Build the full SSM send-command JSON request to a temp file via python3.
# Writing to file:// avoids all shell quoting: python3 json.dumps handles
# every special character (quotes, backslashes, newlines) in the script.
ssm_build_request_json() {
  local instance_id=$1
  local timeout=$2
  local commands=$3
  local out_file=$4
  python3 -c "
import sys, json
iid     = sys.argv[1]
timeout = int(sys.argv[2])
script  = sys.argv[3]
req = {
    'DocumentName': 'AWS-RunShellScript',
    'InstanceIds':  [iid],
    'TimeoutSeconds': timeout,
    'Parameters': {'commands': script.splitlines()}
}
print(json.dumps(req))
" "$instance_id" "$timeout" "$commands" > "$out_file"
}

run_ssm() {
  local instance_id=$1
  local description=$2
  local commands=$3
  local timeout=${4:-300}
  log "  SSM: $description"

  if [ "$DRY_RUN" = true ]; then
    log "  [DRY RUN] Would run: $description"
    return 0
  fi

  # Write full request JSON to a temp file — python3 json.dumps escapes
  # every character in the script so the file:// JSON is always valid.
  local tmp_json
  tmp_json=$(mktemp /tmp/ssm_request.XXXXXX.json)
  ssm_build_request_json "$instance_id" "$timeout" "$commands" "$tmp_json"

  local cmd_id
  cmd_id=$(aws ssm send-command \
    --region "$REGION" \
    --cli-input-json "file://$tmp_json" \
    --query "Command.CommandId" \
    --output text)
  rm -f "$tmp_json"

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
        local output
        output=$(aws ssm get-command-invocation \
          --command-id "$cmd_id" \
          --instance-id "$instance_id" \
          --region "$REGION" \
          --query "StandardOutputContent" \
          --output text)
        log "  $output"
        return 0
        ;;
      Failed|Cancelled|TimedOut)
        local err
        err=$(aws ssm get-command-invocation \
          --command-id "$cmd_id" \
          --instance-id "$instance_id" \
          --region "$REGION" \
          --query "StandardErrorContent" \
          --output text)
        log "  ERROR: $err"
        return 1
        ;;
      *) sleep 10 ;;
    esac
  done
  log "  ERROR: SSM timed out"
  return 1
}

create_snapshot() {
  local vol_id=$1
  local desc=$2
  if [ "$DRY_RUN" = true ]; then echo "snap-dryrun"; return; fi

  # Reuse an already-completed snapshot for this volume made by this tool
  local existing
  existing=$(aws ec2 describe-snapshots \
    --region "$REGION" \
    --filters \
      "Name=volume-id,Values=$vol_id" \
      "Name=tag:CreatedBy,Values=LinuxEBSReducer" \
      "Name=status,Values=completed" \
    --query "sort_by(Snapshots, &StartTime)[-1].SnapshotId" \
    --output text 2>/dev/null || echo "")

  if [ -n "$existing" ] && [ "$existing" != "None" ]; then
    log "  Reusing existing snapshot $existing for $vol_id "
    echo "$existing"
    return
  fi

  # Also skip creating a second one if one is already in-progress
  local pending
  pending=$(aws ec2 describe-snapshots \
    --region "$REGION" \
    --filters \
      "Name=volume-id,Values=$vol_id" \
      "Name=tag:CreatedBy,Values=LinuxEBSReducer" \
      "Name=status,Values=pending" \
    --query "sort_by(Snapshots, &StartTime)[-1].SnapshotId" \
    --output text 2>/dev/null || echo "")

  if [ -n "$pending" ] && [ "$pending" != "None" ]; then
    log "  In-progress snapshot $pending found for $vol_id — will wait for it"
    echo "$pending"
    return
  fi

  local snap_id
  snap_id=$(aws ec2 create-snapshot \
    --volume-id "$vol_id" \
    --description "$desc" \
    --region "$REGION" \
    --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=$desc},{Key=CreatedBy,Value=LinuxEBSReducer},{Key=SourceVolume,Value=$vol_id}]" \
    --query "SnapshotId" \
    --output text)
  log "  Snapshot started: $snap_id"
  echo "$snap_id"
}

wait_snapshot() {
  local snap_id=$1
  if [ "$DRY_RUN" = true ] || [ "$snap_id" = "snap-dryrun" ]; then return; fi
  log "  Waiting for snapshot $snap_id..."
  local deadline=$((SECONDS + 7200))
  while [ $SECONDS -lt $deadline ]; do
    local state progress
    state=$(aws ec2 describe-snapshots --snapshot-ids "$snap_id" --region "$REGION" \
      --query "Snapshots[0].State" --output text 2>/dev/null || echo "pending")
    progress=$(aws ec2 describe-snapshots --snapshot-ids "$snap_id" --region "$REGION" \
      --query "Snapshots[0].Progress" --output text 2>/dev/null || echo "0%")
    [ "$state" = "completed" ] && { log "  Snapshot $snap_id complete "; return; }
    log "  Snapshot $snap_id: $state ($progress)"
    sleep 30
  done
  log "ERROR: Snapshot timed out"
  exit 1
}

create_volume() {
  local size_gb=$1
  local az=$2
  local name_tag=$3
  local old_vol=$4
  if [ "$DRY_RUN" = true ]; then log "  [DRY RUN] Would create ${size_gb}GB volume"; echo "vol-dryrun"; return; fi

  # Reuse any existing LinuxEBSReducer volume already created for this old volume
  local existing
  existing=$(aws ec2 describe-volumes \
    --region "$REGION" \
    --filters \
      "Name=tag:CreatedBy,Values=LinuxEBSReducer" \
      "Name=tag:ReplacementFor,Values=$old_vol" \
    --query "sort_by(Volumes, &CreateTime)[-1].VolumeId" \
    --output text 2>/dev/null || echo "")
  if [ -n "$existing" ] && [ "$existing" != "None" ]; then
    log "  Reusing existing volume $existing for $old_vol "
    echo "$existing"
    return
  fi

  local vol_id
  vol_id=$(aws ec2 create-volume \
    --availability-zone "$az" \
    --size "$size_gb" \
    --volume-type "gp3" \
    --region "$REGION" \
    --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$name_tag},{Key=CreatedBy,Value=LinuxEBSReducer},{Key=ReplacementFor,Value=$old_vol}]" \
    --query "VolumeId" \
    --output text)
  log "  Created volume $vol_id (${size_gb}GB)"
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "  Volume $vol_id available "
  echo "$vol_id"
}

attach_volume() {
  local vol_id=$1
  local instance_id=$2
  local dev=$3
  if [ "$DRY_RUN" = true ]; then log "  [DRY RUN] Would attach $vol_id at $dev"; return; fi
  log "  Attaching $vol_id at $dev..."
  aws ec2 attach-volume \
    --volume-id "$vol_id" \
    --instance-id "$instance_id" \
    --device "$dev" \
    --region "$REGION" > /dev/null
  aws ec2 wait volume-in-use --volume-ids "$vol_id" --region "$REGION"
  log "  Attached $vol_id "
}

# Return the next free /dev/xvd? device name not already attached to the instance.
# AWS accepts /dev/xvdb through /dev/xvdz as device hints for EBS.
next_free_device() {
  local instance_id=$1
  local used
  used=$(aws ec2 describe-instances \
    --instance-ids "$instance_id" \
    --region "$REGION" \
    --query "Reservations[0].Instances[0].BlockDeviceMappings[].DeviceName" \
    --output text 2>/dev/null || echo "")
  for letter in {b..z}; do
    local candidate="/dev/xvd${letter}"
    if ! echo "$used" | grep -qF "$candidate"; then
      echo "$candidate"
      return
    fi
  done
  log "  ERROR: No free device slots on $instance_id"
  return 1
}

detach_volume() {
  local vol_id=$1
  local instance_id=$2
  if [ "$DRY_RUN" = true ]; then log "  [DRY RUN] Would detach $vol_id"; return; fi
  local state
  state=$(aws ec2 describe-volumes --volume-ids "$vol_id" --region "$REGION" \
    --query "Volumes[0].State" --output text 2>/dev/null || echo "unknown")
  [ "$state" = "available" ] && { log "  Volume $vol_id already detached "; return; }
  log "  Detaching $vol_id..."
  aws ec2 detach-volume --volume-id "$vol_id" --instance-id "$instance_id" --region "$REGION" > /dev/null
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "  Detached $vol_id "
}

# ------------------------------------------------------------------
# PHASE 1 — Take snapshots for all servers in batch (parallel)
# ------------------------------------------------------------------
phase1_snapshots() {
  local servers=("$@")
  log_section "PHASE 1 — Snapshots (${#servers[@]} servers in parallel, NO instance stop)"

  declare -gA SNAP_IDS
  local ts
  ts=$(date -u +%Y%m%d-%H%M%S)

  for server in "${servers[@]}"; do
    local iid vol_id
    iid=$(instance_id "$server")
    vol_id=$(old_vol_id "$server")

    if [ "$(is_lvm "$server")" = "1" ]; then
      log "  SKIP (LVM): $server — needs manual handling"
      SNAP_IDS[$server]="skip-lvm"
      continue
    fi

    log "  Snapshotting: $server ($vol_id)"
    local snap_id
    snap_id=$(create_snapshot "$vol_id" "ebs-reduce-${server}-${ts}")
    SNAP_IDS[$server]="$snap_id"
  done

  # Wait for all snapshots to complete
  log ""
  log "  Waiting for all snapshots to complete..."
  for server in "${servers[@]}"; do
    local snap_id="${SNAP_IDS[$server]:-}"
    [ "$snap_id" = "skip-lvm" ] || [ -z "$snap_id" ] && continue
    wait_snapshot "$snap_id"
  done

  log "  All snapshots complete "
}

# ------------------------------------------------------------------
# PHASE 2 — Create new volumes for all servers in batch
# ------------------------------------------------------------------
phase2_create_volumes() {
  local servers=("$@")
  log_section "PHASE 2 — Create new smaller volumes"

  declare -gA NEW_VOLS
  declare -gA NEW_VOL_DEV

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && { log "  SKIP (LVM): $server"; continue; }

    local iid new_size server_az old_vol
    iid=$(instance_id "$server")
    new_size=$(new_size_gb "$server")
    server_az=$(az "$server")
    old_vol=$(old_vol_id "$server")

    log "  Creating ${new_size}GB volume for $server..."
    local new_vol
    new_vol=$(create_volume "$new_size" "$server_az" "reduced-${server}" "$old_vol")
    NEW_VOLS[$server]="$new_vol"
  done
}

# ------------------------------------------------------------------
# PHASE 3 — Attach and format new volumes
# ------------------------------------------------------------------
phase3_attach_format() {
  local servers=("$@")
  log_section "PHASE 3 — Attach and format new volumes"

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && { log "  SKIP (LVM): $server"; continue; }

    local iid new_vol
    iid=$(instance_id "$server")
    new_vol="${NEW_VOLS[$server]:-}"
    [ -z "$new_vol" ] && { log "  ERROR: No new volume for $server"; continue; }

    # Skip attach if volume is already attached to this instance
    local tmp_dev vol_state
    vol_state=$(aws ec2 describe-volumes --volume-ids "$new_vol" --region "$REGION" \
      --query "Volumes[0].State" --output text 2>/dev/null || echo "unknown")

    if [ "$vol_state" = "in-use" ]; then
      local attached_iid
      attached_iid=$(aws ec2 describe-volumes --volume-ids "$new_vol" --region "$REGION" \
        --query "Volumes[0].Attachments[0].InstanceId" --output text 2>/dev/null || echo "")
      if [ "$attached_iid" = "$iid" ]; then
        tmp_dev=$(aws ec2 describe-volumes --volume-ids "$new_vol" --region "$REGION" \
          --query "Volumes[0].Attachments[0].Device" --output text)
        NEW_VOL_DEV[$server]="$tmp_dev"
        log "  $server: $new_vol already attached at $tmp_dev  (skipping attach)"
      else
        log "  ERROR: $new_vol is attached to $attached_iid not $iid — skipping $server"
        continue
      fi
    else
      log "  $server: attaching ${new_vol}..."
      tmp_dev=$(next_free_device "$iid")
      log "  Using temp device $tmp_dev"
      attach_volume "$new_vol" "$iid" "$tmp_dev"
      NEW_VOL_DEV[$server]="$tmp_dev"
    fi

    # Format the new volume — skip if it already has a filesystem
    log "  $server: formatting new volume..."
    local fmt_script
    fmt_script=$(sed -e "s|__TMP_DEV__|${tmp_dev}|g" -e "s|__VOL_ID__|${new_vol}|g" <<'REMOTE_EOF'
sleep 5
NEW_DEV=$(readlink -f __TMP_DEV__ 2>/dev/null || echo "")
if [ -z "$NEW_DEV" ] || [ ! -b "$NEW_DEV" ]; then
  VOL_SERIAL=$(echo __VOL_ID__ | tr -d '-' | cut -c1-20)
  NEW_DEV=$(lsblk -o NAME,SERIAL -p -d 2>/dev/null | awk -v s="$VOL_SERIAL" '$2 ~ s {print $1}' | head -1)
fi
echo "New device: $NEW_DEV"
if [ -z "$NEW_DEV" ] || [ ! -b "$NEW_DEV" ]; then
  echo "ERROR: could not locate block device for __VOL_ID__"; exit 1
fi
if blkid "$NEW_DEV" 2>/dev/null | grep -q TYPE=; then
  echo "Already formatted  (skipping mkfs)"
elif mkfs.xfs -f "$NEW_DEV"; then
  echo "Formatted $NEW_DEV as xfs"
else
  mkfs.ext4 "$NEW_DEV" && echo "Formatted $NEW_DEV as ext4"
fi
REMOTE_EOF
)
    run_ssm "$iid" "Format new volume on $server" "$fmt_script" 120
  done
}

# ------------------------------------------------------------------
# PHASE 4 — rsync bulk copy (service stays running)
# ------------------------------------------------------------------
phase4_rsync_bulk() {
  local servers=("$@")
  log_section "PHASE 4 — Bulk rsync (service running — no downtime)"
  log "  All ${#servers[@]} servers copying simultaneously"

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && { log "  SKIP (LVM): $server"; continue; }

    local iid mnt
    iid=$(instance_id "$server")
    mnt=$(mount_point "$server")

    log "  $server: starting rsync..."
    local p4_tmp_dev="${NEW_VOL_DEV[$server]:-}"
    local p4_vol_id="${NEW_VOLS[$server]:-}"
    local rsync_script
    rsync_script=$(sed       -e "s|__TMP_DEV__|${p4_tmp_dev}|g"       -e "s|__VOL_ID__|${p4_vol_id}|g"       -e "s|__MNT__|${mnt}|g"       -e "s|__SERVER__|${server}|g"       <<'REMOTE_EOF'
set -e
TMPMNT=/mnt/ebs_new___SERVER__
umount "$TMPMNT" 2>/dev/null || true
mkdir -p "$TMPMNT"
NEW_DEV=$(readlink -f __TMP_DEV__ 2>/dev/null || echo "")
if [ -z "$NEW_DEV" ] || [ ! -b "$NEW_DEV" ]; then
  VOL_SERIAL=$(echo __VOL_ID__ | tr -d '-' | cut -c1-20)
  NEW_DEV=$(lsblk -o NAME,SERIAL -p -d 2>/dev/null | awk -v s="$VOL_SERIAL" '$2 ~ s {print $1}' | head -1)
fi
echo "New device: $NEW_DEV"
if [ -z "$NEW_DEV" ] || [ ! -b "$NEW_DEV" ]; then
  echo "ERROR: could not locate block device for __VOL_ID__"; exit 1
fi
mount "$NEW_DEV" "$TMPMNT" && echo "Mounted $NEW_DEV at $TMPMNT"
nohup rsync -avz --progress --stats --exclude=lost+found __MNT__/ "$TMPMNT"/ > /tmp/rsync-__SERVER__.log 2>&1 &
echo $! > /tmp/rsync-__SERVER__.pid
echo "rsync started PID=$(cat /tmp/rsync-__SERVER__.pid)"
REMOTE_EOF
)
    run_ssm "$iid" "Start rsync on $server" "$rsync_script" 120
  done

  # Monitor all servers until all rsync complete
  log ""
  log "  Monitoring rsync progress (checking every ${RSYNC_CHECK_INTERVAL}s)..."

  local all_done=false
  local deadline=$((SECONDS + RSYNC_TIMEOUT))

  while [ $SECONDS -lt $deadline ] && [ "$all_done" = false ]; do
    sleep "$RSYNC_CHECK_INTERVAL"
    log "  --- Progress check $(date +%H:%M:%S) ---"
    all_done=true

    for server in "${servers[@]}"; do
      [ "$(is_lvm "$server")" = "1" ] && continue

      local iid
      iid=$(instance_id "$server")

      if [ "$DRY_RUN" = true ]; then
        log "  [DRY RUN] $server: would check rsync progress"
        continue
      fi

      local check_cmd
      check_cmd="if [ -f /tmp/rsync-${server}.pid ] && kill -0 \$(cat /tmp/rsync-${server}.pid) 2>/dev/null; then echo '${server}: RUNNING'; tail -3 /tmp/rsync-${server}.log; else echo '${server}: DONE'; tail -5 /tmp/rsync-${server}.log; fi"

      local tmp_json_chk cmd_id
      tmp_json_chk=$(mktemp /tmp/ssm_request.XXXXXX.json)
      ssm_build_request_json "$iid" "60" "$check_cmd" "$tmp_json_chk"
      cmd_id=$(aws ssm send-command \
        --region "$REGION" \
        --cli-input-json "file://$tmp_json_chk" \
        --query "Command.CommandId" \
        --output text 2>/dev/null || echo "")
      rm -f "$tmp_json_chk"

      sleep 15

      local output
      output=$(aws ssm get-command-invocation \
        --command-id "$cmd_id" \
        --instance-id "$iid" \
        --region "$REGION" \
        --query "StandardOutputContent" \
        --output text 2>/dev/null || echo "")

      log "  $output"

      if echo "$output" | grep -q "${server}: RUNNING"; then
        all_done=false
      fi
    done

    if [ "$all_done" = true ]; then
      log "   All rsync bulk copies complete!"
    else
      log "  Still copying — next check in ${RSYNC_CHECK_INTERVAL}s..."
    fi
  done

  if [ "$all_done" = false ] && [ "$DRY_RUN" = false ]; then
    log "ERROR: rsync timed out after $((RSYNC_TIMEOUT/3600)) hours"
    exit 1
  fi
}

# ------------------------------------------------------------------
# PHASE 5 — Delta sync and swap (brief downtime per server)
# ------------------------------------------------------------------
phase5_delta_and_swap() {
  local servers=("$@")
  log_section "PHASE 5 — Delta sync and volume swap (sequential, brief downtime each)"

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && {
      log ""
      log "   SKIP LVM: $server"
      log "  Manual steps needed for $(mount_point "$server") on $(instance_id "$server"):"
      log "    This volume uses LVM ($(device "$server")) which cannot be reduced"
      log "    with a simple volume swap. Options:"
      log "    1. pvmove + vgreduce to resize the LVM volume group"
      log "    2. Create new LVM on smaller volume and rsync data"
      log "    Contact your Linux admin for LVM resize procedure."
      log ""
      continue
    }

    local iid mnt dev old_vol new_vol svc
    iid=$(instance_id "$server")
    mnt=$(mount_point "$server")
    dev=$(device "$server")
    old_vol=$(old_vol_id "$server")
    new_vol="${NEW_VOLS[$server]:-}"
    svc=$(service "$server")

    [ -z "$new_vol" ] && { log "  ERROR: No new volume for $server — skipping"; continue; }

    log ""
    log "  --- $server ---"
    log "  ⚠️  DOWNTIME STARTS: stopping $svc"

    # Stop service
    run_ssm "$iid" "Stop $svc on $server" \
"systemctl stop ${svc} 2>/dev/null || service ${svc} stop 2>/dev/null || echo 'Service stopped'
echo \"Service ${svc} status: \$(systemctl is-active ${svc} 2>/dev/null || echo stopped)\"" 120

    # Delta rsync — only changed files
    log "  Running delta rsync (changed files only)..."
    run_ssm "$iid" "Delta rsync on $server" \
"rsync -avz --update --stats --exclude=lost+found ${mnt}/ /mnt/ebs_new_${server}/ >> /tmp/rsync-${server}.log 2>&1 || rsync_rc=\$?
[ \"\${rsync_rc:-0}\" = '23' ] && echo 'rsync warning: some special files skipped (code 23) — data files OK' || true
[ \"\${rsync_rc:-0}\" != '0' ] && [ \"\${rsync_rc:-0}\" != '23' ] && { echo \"ERROR: rsync failed (code \$rsync_rc)\"; exit 1; } || true
echo 'Delta rsync complete '
echo \"Source files: \$(find ${mnt} -type f | wc -l)\"
echo \"Target files: \$(find /mnt/ebs_new_${server} -type f | wc -l)\"" 1800

    # Unmount old volume
    log "  Unmounting old volume..."
    run_ssm "$iid" "Unmount old volume on $server" \
"umount ${mnt} 2>/dev/null || true
umount /mnt/ebs_new_${server} 2>/dev/null || true
echo 'Unmounted '" 60

    # Detach old volume from AWS
    detach_volume "$old_vol" "$iid"

    # Detach new volume and re-attach with a valid /dev/xvd* name.
    # NVMe paths (nvme1n1, etc.) are kernel-assigned and cannot be requested
    # from AWS — use next_free_device just like Phase 3 does.
    detach_volume "$new_vol" "$iid"
    local swap_dev
    swap_dev=$(next_free_device "$iid")
    log "  Re-attaching $new_vol at $swap_dev..."
    attach_volume "$new_vol" "$iid" "$swap_dev"

    # Mount new volume at correct mount point and update fstab.
    # Find the actual kernel device by volume serial (same as Phase 3/4)
    # so we are never dependent on a hardcoded /dev/nvme* path.
    local mount_script
    mount_script=$(sed \
      -e "s|__SWAP_DEV__|${swap_dev}|g" \
      -e "s|__VOL_ID__|${new_vol}|g" \
      -e "s|__MNT__|${mnt}|g" \
      -e "s|__SERVER__|${server}|g" <<'REMOTE_EOF'
sleep 3
NEW_DEV=$(readlink -f __SWAP_DEV__ 2>/dev/null || echo "")
if [ -z "$NEW_DEV" ] || [ ! -b "$NEW_DEV" ]; then
  VOL_SERIAL=$(echo __VOL_ID__ | tr -d '-' | cut -c1-20)
  NEW_DEV=$(lsblk -o NAME,SERIAL -p -d 2>/dev/null | awk -v s="$VOL_SERIAL" '$2 ~ s {print $1}' | head -1)
fi
echo "Device: $NEW_DEV"
if [ -z "$NEW_DEV" ] || [ ! -b "$NEW_DEV" ]; then
  echo "ERROR: could not locate device for __VOL_ID__"; exit 1
fi
mkdir -p __MNT__
mount "$NEW_DEV" __MNT__
echo "Mounted at __MNT__ "
df -h __MNT__
UUID=$(blkid -s UUID -o value "$NEW_DEV" 2>/dev/null || echo '')
if [ -n "$UUID" ]; then
  sed -i '\|__MNT__|d' /etc/fstab
  FSTYPE=$(blkid -s TYPE -o value "$NEW_DEV" 2>/dev/null || echo xfs)
  echo "UUID=$UUID  __MNT__  $FSTYPE  defaults  0  2" >> /etc/fstab
  echo "fstab updated: UUID=$UUID "
else
  echo 'WARNING: Could not determine UUID — update /etc/fstab manually'
fi
rm -f /tmp/rsync-__SERVER__.log /tmp/rsync-__SERVER__.pid 2>/dev/null || true
REMOTE_EOF
)
    run_ssm "$iid" "Mount new volume on $server" "$mount_script" 120

    # Start service
    log "  Starting $svc..."
    run_ssm "$iid" "Start $svc on $server" \
"systemctl start ${svc} 2>/dev/null || service ${svc} start 2>/dev/null || echo 'Service start attempted'
sleep 5
echo \"Service ${svc} status: \$(systemctl is-active ${svc} 2>/dev/null || echo 'check manually')\"" 120

    log "   DOWNTIME ENDS: $server complete"
    log "  Old volume $old_vol is detached — NOT deleted (keep for rollback)"
  done
}

# ------------------------------------------------------------------
# PROCESS A BATCH OF SERVERS
# ------------------------------------------------------------------
process_batch() {
  local batch_name=$1
  shift
  local servers=("$@")

  log_section "BATCH: $batch_name (${#servers[@]} servers)"
  for s in "${servers[@]}"; do
    log "  - $s ($(instance_id "$s")) mount=$(mount_point "$s") new=$(new_size_gb "$s")GB"
  done

  phase1_snapshots "${servers[@]}"
  phase2_create_volumes "${servers[@]}"
  phase3_attach_format "${servers[@]}"
  phase4_rsync_bulk "${servers[@]}"
  phase5_delta_and_swap "${servers[@]}"

  log_section "BATCH COMPLETE: $batch_name "

  # Push logs to S3
  aws s3 cp "$MAIN_LOG" \
    "s3://${S3_BUCKET}/${S3_PREFIX}$(basename "$MAIN_LOG")" \
    --region "$REGION" 2>/dev/null && \
    log "Log uploaded to S3 " || true
}

# ------------------------------------------------------------------
# FIX 3 — get_wave_servers: emit one server per line (no tr needed)
# ------------------------------------------------------------------
get_wave_servers() {
  local target_wave=$1
  for server in "${!SERVERS[@]}"; do
    [[ "$(wave "$server")" == "$target_wave" ]] && echo "$server"
  done
}

# =============================================================================
# MAIN
# =============================================================================

if [ "$DRY_RUN" = true ]; then
  log_section "DRY RUN MODE — no changes will be made"
else
  log_section "LINUX EBS VOLUME REDUCER — LIVE RUN"
  echo "" >&2
  echo "Waves available: 1 2 3 4 5 6" >&2
  echo "Batch size: $BATCH_SIZE servers at a time" >&2
  echo "" >&2
  echo "IMPORTANT:" >&2
  echo "  - Instances will NOT be stopped" >&2
  echo "  - Snapshots taken first (no downtime)" >&2
  echo "  - Service stopped briefly per server for delta sync only" >&2
  echo "  - LVM volumes will be SKIPPED with instructions" >&2
  echo "" >&2
  read -r -p "Type YES to continue: " confirm
  [ "$confirm" != "YES" ] && { echo "Aborted." >&2; exit 0; }
fi

if [ -n "$TARGET_SERVER" ]; then
  # Single server
  if [ -z "${SERVERS[$TARGET_SERVER]+x}" ]; then
    log "ERROR: Unknown server '$TARGET_SERVER'"
    log "Available: ${!SERVERS[*]}"
    exit 1
  fi
  process_batch "$TARGET_SERVER" "$TARGET_SERVER"

elif [ -n "$TARGET_WAVE" ]; then
  # Single wave — FIX: mapfile reads one line per server, no tr needed
  mapfile -t wave_servers < <(get_wave_servers "$TARGET_WAVE")
  if [ ${#wave_servers[@]} -eq 0 ]; then
    log "ERROR: No servers in wave $TARGET_WAVE"
    exit 1
  fi
  log "Wave $TARGET_WAVE has ${#wave_servers[@]} servers"

  # Process in batches of BATCH_SIZE
  batch_num=1
  i=0
  while [ $i -lt ${#wave_servers[@]} ]; do
    batch=("${wave_servers[@]:$i:$BATCH_SIZE}")
    process_batch "Wave${TARGET_WAVE}-Batch${batch_num}" "${batch[@]}"
    i=$((i + BATCH_SIZE))
    batch_num=$((batch_num + 1))
    [ $i -lt ${#wave_servers[@]} ] && { log "Waiting 60s before next batch..."; sleep 60; }
  done

else
  # All waves
  for w in "${WAVES[@]}"; do
    mapfile -t wave_servers < <(get_wave_servers "$w")
    [ ${#wave_servers[@]} -eq 0 ] && continue

    log_section "WAVE $w — ${#wave_servers[@]} servers"
    batch_num=1
    i=0
    while [ $i -lt ${#wave_servers[@]} ]; do
      batch=("${wave_servers[@]:$i:$BATCH_SIZE}")
      process_batch "Wave${w}-Batch${batch_num}" "${batch[@]}"
      i=$((i + BATCH_SIZE))
      batch_num=$((batch_num + 1))
      [ $i -lt ${#wave_servers[@]} ] && { log "Waiting 60s before next batch..."; sleep 60; }
    done

    log "Wave $w complete — verify servers before starting wave $((w+1))"
    [ "$w" != "${WAVES[-1]}" ] && read -r -p "Press ENTER to continue to wave $((w+1)) or Ctrl+C to stop: " _
  done
fi

log_section "ALL DONE "
log " Check all services are running before deleting old volumes!"
log "  LVM volumes were skipped — see log for manual instructions"
log "Log: $MAIN_LOG"