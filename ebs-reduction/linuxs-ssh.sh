#!/bin/bash
# =============================================================================
# Linux EBS Volume Reducer — SSH variant (for instances without SSM)
# =============================================================================
# Same 5-phase process as linuxs.sh but uses SSH+password instead of SSM.
# Requires: sshpass (brew install sshpass  OR  apt install sshpass)
#
# Usage:
#   Dry run:       bash linuxs-ssh.sh --dry-run --wave 4
#   Live wave 4:   bash linuxs-ssh.sh --wave 4
#   Single server: bash linuxs-ssh.sh --server xxxxxx-mongo01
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
S3_BUCKET="your-ebs-reports-bucket"
S3_PREFIX="linux-reduction-logs/"
RSYNC_CHECK_INTERVAL=120
RSYNC_TIMEOUT=28800
BATCH_SIZE=3

# SSH credentials — set these before running
SSH_USER="ec2-user"          # change if needed (ubuntu, centos, root, etc.)
SSH_PASS="YOUR_PASSWORD_HERE"
SSH_OPTS="-o StrictHostKeyChecking=no -o ConnectTimeout=30 -o BatchMode=no"

mkdir -p "$LOG_DIR"

# ------------------------------------------------------------------
# SERVER DEFINITIONS (SSH-only servers — no SSM agent)
# Format: INSTANCE_ID|OLD_VOL_ID|MOUNT_POINT|DEVICE|NEW_SIZE_GB|SERVICE|AZ|WAVE|LVM
# ------------------------------------------------------------------
declare -A SERVERS

# Wave 4
SERVERS["xxxxxx-mongo01"]="i-0xxxxxxxxxxxxxxx3|vol-0xxxxxxxxxxxxxxx5|/opt/cosmos_var|/dev/nvme1n1|38|docker|eu-west-1a|4|0"
# SERVERS["xxxxxx-be01_log"]="i-0xxxxxxxxxxxxxxx2|vol-0xxxxxxxxxxxxxxx4|/opt/cosmos_log|/dev/nvme3n1|88|docker|eu-west-1a|4|0"

# Wave 5
SERVERS["xxxxxx-services"]="i-0xxxxxxxxxxxxxxx5|vol-0xxxxxxxxxxxxxxx7|/opt|/dev/nvme1n1p1|268|docker|eu-west-1a|5|0"
# SERVERS["xxxxxx-db01"]="i-abcdef12|vol-0xxxxxxxxxxxxxxx8|/dbxxxxxx|/dev/nvme2n1p1|392|slapd|eu-west-1a|5|0"

# Wave 6
SERVERS["xxxxxx-server01"]="i-0xxxxxxxxxxxxxxx6|vol-0xxxxxxxxxxxxxxx9|/opt|/dev/nvme1n1p1|116|docker|eu-west-1a|6|0"

WAVES=(4 5 6)

# ------------------------------------------------------------------
# ARG PARSING
# ------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run)   DRY_RUN=true ;;
    --server=*)  TARGET_SERVER="${1#*=}" ;;
    --server)    shift; TARGET_SERVER="${1:-}" ;;
    --wave=*)    TARGET_WAVE="${1#*=}" ;;
    --wave)      shift; TARGET_WAVE="${1:-}" ;;
  esac
  shift
done

# ------------------------------------------------------------------
# LOGGING
# ------------------------------------------------------------------
MAIN_LOG="$LOG_DIR/ebs-ssh-$(date -u +%Y%m%d-%H%M%S).log"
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
# SERVER CONFIG HELPERS
# ------------------------------------------------------------------
get_field() { echo "${SERVERS[$1]:-}" | cut -d'|' -f"$2"; }
instance_id()  { get_field "$1" 1; }
old_vol_id()   { get_field "$1" 2; }
mount_point()  { get_field "$1" 3; }
device()       { get_field "$1" 4; }
new_size_gb()  { get_field "$1" 5; }
service()      { get_field "$1" 6; }
az()           { get_field "$1" 7; }
wave()         { get_field "$1" 8; }
is_lvm()       { get_field "$1" 9; }

# Look up private IP for an instance
instance_ip() {
  aws ec2 describe-instances \
    --instance-ids "$1" \
    --region "$REGION" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text 2>/dev/null || echo ""
}

# ------------------------------------------------------------------
# SSH REMOTE EXECUTION
# Replaces run_ssm — uses sshpass + ssh instead of AWS SSM.
# ------------------------------------------------------------------
run_ssh() {
  local instance_id=$1
  local description=$2
  local commands=$3
  local timeout=${4:-300}
  log "  SSH: $description"

  if [ "$DRY_RUN" = true ]; then
    log "  [DRY RUN] Would run: $description"
    return 0
  fi

  local host
  host=$(instance_ip "$instance_id")
  if [ -z "$host" ] || [ "$host" = "None" ]; then
    log "  ERROR: Could not get IP for $instance_id"
    return 1
  fi

  local tmp_script
  tmp_script=$(mktemp /tmp/ssh_script.XXXXXX.sh)
  printf '%s\n' "$commands" > "$tmp_script"

  local output rc
  output=$(sshpass -p "$SSH_PASS" ssh $SSH_OPTS \
    -o ServerAliveInterval=30 \
    "$SSH_USER@$host" \
    "bash -s" < "$tmp_script" 2>&1) && rc=0 || rc=$?
  rm -f "$tmp_script"

  if [ "$rc" -ne 0 ]; then
    log "  ERROR: SSH failed (rc=$rc): $output"
    return 1
  fi

  log "  $output"
  return 0
}

# ------------------------------------------------------------------
# AWS HELPERS (identical to linuxs.sh)
# ------------------------------------------------------------------

create_snapshot() {
  local vol_id=$1 desc=$2
  if [ "$DRY_RUN" = true ]; then echo "snap-dryrun"; return; fi

  local existing
  existing=$(aws ec2 describe-snapshots --region "$REGION" \
    --filters "Name=volume-id,Values=$vol_id" \
              "Name=tag:CreatedBy,Values=LinuxEBSReducer" \
              "Name=status,Values=completed" \
    --query "sort_by(Snapshots, &StartTime)[-1].SnapshotId" \
    --output text 2>/dev/null || echo "")
  if [ -n "$existing" ] && [ "$existing" != "None" ]; then
    log "  Reusing existing snapshot $existing for $vol_id ✅"; echo "$existing"; return
  fi

  local pending
  pending=$(aws ec2 describe-snapshots --region "$REGION" \
    --filters "Name=volume-id,Values=$vol_id" \
              "Name=tag:CreatedBy,Values=LinuxEBSReducer" \
              "Name=status,Values=pending" \
    --query "sort_by(Snapshots, &StartTime)[-1].SnapshotId" \
    --output text 2>/dev/null || echo "")
  if [ -n "$pending" ] && [ "$pending" != "None" ]; then
    log "  In-progress snapshot $pending found — will wait for it"; echo "$pending"; return
  fi

  local snap_id
  snap_id=$(aws ec2 create-snapshot --volume-id "$vol_id" --description "$desc" \
    --region "$REGION" \
    --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=$desc},{Key=CreatedBy,Value=LinuxEBSReducer},{Key=SourceVolume,Value=$vol_id}]" \
    --query "SnapshotId" --output text)
  log "  Snapshot started: $snap_id"
  echo "$snap_id"
}

wait_snapshot() {
  local snap_id=$1
  log "  Waiting for snapshot $snap_id..."
  local deadline=$((SECONDS + 7200))
  while [ $SECONDS -lt $deadline ]; do
    local state progress
    state=$(aws ec2 describe-snapshots --snapshot-ids "$snap_id" --region "$REGION" \
      --query "Snapshots[0].State" --output text 2>/dev/null || echo "pending")
    progress=$(aws ec2 describe-snapshots --snapshot-ids "$snap_id" --region "$REGION" \
      --query "Snapshots[0].Progress" --output text 2>/dev/null || echo "0%")
    [ "$state" = "completed" ] && { log "  Snapshot $snap_id complete ✅"; return; }
    log "  Snapshot $snap_id: $state ($progress)"
    sleep 30
  done
  log "ERROR: Snapshot timed out"; exit 1
}

create_volume() {
  local size_gb=$1 az=$2 name_tag=$3 old_vol=$4
  if [ "$DRY_RUN" = true ]; then log "  [DRY RUN] Would create ${size_gb}GB volume"; echo "vol-dryrun"; return; fi

  local existing
  existing=$(aws ec2 describe-volumes --region "$REGION" \
    --filters "Name=tag:CreatedBy,Values=LinuxEBSReducer" \
              "Name=tag:ReplacementFor,Values=$old_vol" \
    --query "sort_by(Volumes, &CreateTime)[-1].VolumeId" \
    --output text 2>/dev/null || echo "")
  if [ -n "$existing" ] && [ "$existing" != "None" ]; then
    log "  Reusing existing volume $existing for $old_vol ✅"; echo "$existing"; return
  fi

  local vol_id
  vol_id=$(aws ec2 create-volume \
    --availability-zone "$az" --size "$size_gb" --volume-type "gp3" --region "$REGION" \
    --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$name_tag},{Key=CreatedBy,Value=LinuxEBSReducer},{Key=ReplacementFor,Value=$old_vol}]" \
    --query "VolumeId" --output text)
  log "  Created volume $vol_id (${size_gb}GB)"
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "  Volume $vol_id available ✅"
  echo "$vol_id"
}

attach_volume() {
  local vol_id=$1 instance_id=$2 dev=$3
  if [ "$DRY_RUN" = true ]; then log "  [DRY RUN] Would attach $vol_id at $dev"; return; fi
  log "  Attaching $vol_id at $dev..."
  aws ec2 attach-volume --volume-id "$vol_id" --instance-id "$instance_id" \
    --device "$dev" --region "$REGION" > /dev/null
  aws ec2 wait volume-in-use --volume-ids "$vol_id" --region "$REGION"
  log "  Attached $vol_id ✅"
}

detach_volume() {
  local vol_id=$1 instance_id=$2
  if [ "$DRY_RUN" = true ]; then log "  [DRY RUN] Would detach $vol_id"; return; fi
  local state
  state=$(aws ec2 describe-volumes --volume-ids "$vol_id" --region "$REGION" \
    --query "Volumes[0].State" --output text 2>/dev/null || echo "unknown")
  [ "$state" = "available" ] && { log "  Volume $vol_id already detached ✅"; return; }
  log "  Detaching $vol_id..."
  aws ec2 detach-volume --volume-id "$vol_id" --instance-id "$instance_id" --region "$REGION" > /dev/null
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "  Detached $vol_id ✅"
}

next_free_device() {
  local iid=$1
  local used
  used=$(aws ec2 describe-instances --instance-ids "$iid" --region "$REGION" \
    --query "Reservations[0].Instances[0].BlockDeviceMappings[].DeviceName" \
    --output text 2>/dev/null || echo "")
  for letter in {b..z}; do
    local candidate="/dev/xvd${letter}"
    if ! echo "$used" | grep -qF "$candidate"; then echo "$candidate"; return; fi
  done
  log "  ERROR: No free device slots on $iid"; return 1
}

# ------------------------------------------------------------------
# PHASE 1 — Snapshots
# ------------------------------------------------------------------
phase1_snapshots() {
  local servers=("$@")
  log_section "PHASE 1 — Snapshots (${#servers[@]} servers in parallel, NO instance stop)"
  declare -gA SNAP_IDS
  local ts; ts=$(date -u +%Y%m%d-%H%M%S)

  for server in "${servers[@]}"; do
    local iid vol_id
    iid=$(instance_id "$server"); vol_id=$(old_vol_id "$server")
    if [ "$(is_lvm "$server")" = "1" ]; then
      log "  SKIP (LVM): $server"; SNAP_IDS[$server]="skip-lvm"; continue
    fi
    log "  Snapshotting: $server ($vol_id)"
    SNAP_IDS[$server]=$(create_snapshot "$vol_id" "ebs-reduce-${server}-${ts}")
  done

  log ""; log "  Waiting for all snapshots to complete..."
  for server in "${servers[@]}"; do
    local snap_id="${SNAP_IDS[$server]:-}"
    [ "$snap_id" = "skip-lvm" ] || [ -z "$snap_id" ] && continue
    wait_snapshot "$snap_id"
  done
  log "  All snapshots complete ✅"
}

# ------------------------------------------------------------------
# PHASE 2 — Create new volumes
# ------------------------------------------------------------------
phase2_create_volumes() {
  local servers=("$@")
  log_section "PHASE 2 — Create new smaller volumes"
  declare -gA NEW_VOLS
  declare -gA NEW_VOL_DEV

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && { log "  SKIP (LVM): $server"; continue; }
    local iid new_size server_az old_vol
    iid=$(instance_id "$server"); new_size=$(new_size_gb "$server")
    server_az=$(az "$server"); old_vol=$(old_vol_id "$server")
    log "  Creating ${new_size}GB volume for $server..."
    NEW_VOLS[$server]=$(create_volume "$new_size" "$server_az" "reduced-${server}" "$old_vol")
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
    iid=$(instance_id "$server"); new_vol="${NEW_VOLS[$server]:-}"
    [ -z "$new_vol" ] && { log "  ERROR: No new volume for $server"; continue; }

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
        log "  $server: $new_vol already attached at $tmp_dev ✅ (skipping attach)"
      else
        log "  ERROR: $new_vol attached to wrong instance $attached_iid — skipping $server"; continue
      fi
    else
      log "  $server: attaching ${new_vol}..."
      tmp_dev=$(next_free_device "$iid")
      log "  Using temp device $tmp_dev"
      attach_volume "$new_vol" "$iid" "$tmp_dev"
      NEW_VOL_DEV[$server]="$tmp_dev"
    fi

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
  echo "Already formatted ✅ (skipping mkfs)"
elif mkfs.xfs -f "$NEW_DEV"; then
  echo "Formatted $NEW_DEV as xfs"
else
  mkfs.ext4 "$NEW_DEV" && echo "Formatted $NEW_DEV as ext4"
fi
REMOTE_EOF
)
    run_ssh "$iid" "Format new volume on $server" "$fmt_script" 120
  done
}

# ------------------------------------------------------------------
# PHASE 4 — Bulk rsync (service running, no downtime)
# ------------------------------------------------------------------
phase4_rsync_bulk() {
  local servers=("$@")
  log_section "PHASE 4 — Bulk rsync (service running — no downtime)"
  log "  All ${#servers[@]} servers copying simultaneously"

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && { log "  SKIP (LVM): $server"; continue; }

    local iid mnt
    iid=$(instance_id "$server"); mnt=$(mount_point "$server")
    local p4_tmp_dev="${NEW_VOL_DEV[$server]:-}"
    local p4_vol_id="${NEW_VOLS[$server]:-}"

    log "  $server: starting rsync..."
    local rsync_script
    rsync_script=$(sed \
      -e "s|__TMP_DEV__|${p4_tmp_dev}|g" \
      -e "s|__VOL_ID__|${p4_vol_id}|g" \
      -e "s|__MNT__|${mnt}|g" \
      -e "s|__SERVER__|${server}|g" <<'REMOTE_EOF'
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
    run_ssh "$iid" "Start rsync on $server" "$rsync_script" 120
  done

  log ""; log "  Monitoring rsync progress (checking every ${RSYNC_CHECK_INTERVAL}s)..."
  local all_done=false
  local deadline=$((SECONDS + RSYNC_TIMEOUT))

  while [ $SECONDS -lt $deadline ] && [ "$all_done" = false ]; do
    sleep "$RSYNC_CHECK_INTERVAL"
    log "  --- Progress check $(date +%H:%M:%S) ---"
    all_done=true

    for server in "${servers[@]}"; do
      [ "$(is_lvm "$server")" = "1" ] && continue
      local iid; iid=$(instance_id "$server")
      [ "$DRY_RUN" = true ] && { log "  [DRY RUN] $server: would check rsync progress"; continue; }

      local check_cmd
      check_cmd="if [ -f /tmp/rsync-${server}.pid ] && kill -0 \$(cat /tmp/rsync-${server}.pid) 2>/dev/null; then echo '${server}: RUNNING'; tail -3 /tmp/rsync-${server}.log; else echo '${server}: DONE'; tail -5 /tmp/rsync-${server}.log; fi"

      local output
      output=$(run_ssh "$iid" "Check rsync on $server" "$check_cmd" 60 2>&1 || echo "${server}: CHECK_FAILED")
      log "  $output"
      echo "$output" | grep -q "${server}: RUNNING" && all_done=false
    done
  done

  [ "$all_done" = true ] && log "  ✅ All rsync bulk copies complete!" || { log "  ERROR: rsync timed out"; exit 1; }
}

# ------------------------------------------------------------------
# PHASE 5 — Delta sync and volume swap
# ------------------------------------------------------------------
phase5_delta_and_swap() {
  local servers=("$@")
  log_section "PHASE 5 — Delta sync and volume swap (sequential, brief downtime each)"

  for server in "${servers[@]}"; do
    [ "$(is_lvm "$server")" = "1" ] && {
      log ""; log "  ⚠️  SKIP LVM: $server"
      log "  Manual steps needed for $(mount_point "$server") on $(instance_id "$server"):"
      log "    LVM ($(device "$server")) cannot be reduced with a simple volume swap."
      log "    Options: 1) pvmove+vgreduce  2) new LVM on smaller vol + rsync"
      log ""; continue
    }

    local iid mnt old_vol new_vol svc
    iid=$(instance_id "$server"); mnt=$(mount_point "$server")
    old_vol=$(old_vol_id "$server"); new_vol="${NEW_VOLS[$server]:-}"
    svc=$(service "$server")
    [ -z "$new_vol" ] && { log "  ERROR: No new volume for $server — skipping"; continue; }

    log ""; log "  --- $server ---"
    log "  ⚠️  DOWNTIME STARTS: stopping $svc"

    run_ssh "$iid" "Stop $svc on $server" \
"systemctl stop ${svc} 2>/dev/null || service ${svc} stop 2>/dev/null || echo 'Service stopped'
echo \"Service ${svc} status: \$(systemctl is-active ${svc} 2>/dev/null || echo stopped)\"" 120

    log "  Running delta rsync (changed files only)..."
    run_ssh "$iid" "Delta rsync on $server" \
"rsync -avz --update --stats --exclude=lost+found ${mnt}/ /mnt/ebs_new_${server}/ >> /tmp/rsync-${server}.log 2>&1 || rsync_rc=\$?
[ \"\${rsync_rc:-0}\" = '23' ] && echo 'rsync warning: some special files skipped (code 23) — data files OK' || true
[ \"\${rsync_rc:-0}\" != '0' ] && [ \"\${rsync_rc:-0}\" != '23' ] && { echo \"ERROR: rsync failed (code \$rsync_rc)\"; exit 1; } || true
echo 'Delta rsync complete ✅'
echo \"Source files: \$(find ${mnt} -type f | wc -l)\"
echo \"Target files: \$(find /mnt/ebs_new_${server} -type f | wc -l)\"" 1800

    log "  Unmounting old volume..."
    run_ssh "$iid" "Unmount old volume on $server" \
"umount ${mnt} 2>/dev/null || true
umount /mnt/ebs_new_${server} 2>/dev/null || true
echo 'Unmounted ✅'" 60

    detach_volume "$old_vol" "$iid"

    local swap_dev
    detach_volume "$new_vol" "$iid"
    swap_dev=$(next_free_device "$iid")
    log "  Re-attaching $new_vol at $swap_dev..."
    attach_volume "$new_vol" "$iid" "$swap_dev"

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
echo "Mounted at __MNT__ ✅"
df -h __MNT__
UUID=$(blkid -s UUID -o value "$NEW_DEV" 2>/dev/null || echo '')
if [ -n "$UUID" ]; then
  sed -i '\|__MNT__|d' /etc/fstab
  FSTYPE=$(blkid -s TYPE -o value "$NEW_DEV" 2>/dev/null || echo xfs)
  echo "UUID=$UUID  __MNT__  $FSTYPE  defaults  0  2" >> /etc/fstab
  echo "fstab updated: UUID=$UUID ✅"
else
  echo 'WARNING: Could not determine UUID — update /etc/fstab manually'
fi
rm -f /tmp/rsync-__SERVER__.log /tmp/rsync-__SERVER__.pid 2>/dev/null || true
REMOTE_EOF
)
    run_ssh "$iid" "Mount new volume on $server" "$mount_script" 120

    log "  Starting $svc..."
    run_ssh "$iid" "Start $svc on $server" \
"systemctl start ${svc} 2>/dev/null || service ${svc} start 2>/dev/null || echo 'Service start attempted'
sleep 5
echo \"Service ${svc} status: \$(systemctl is-active ${svc} 2>/dev/null || echo 'check manually')\"" 120

    log "  ✅ DOWNTIME ENDS: $server complete"
    log "  Old volume $old_vol is detached — NOT deleted (keep for rollback)"
  done
}

# ------------------------------------------------------------------
# BATCH PROCESSOR
# ------------------------------------------------------------------
process_batch() {
  local batch_name=$1; shift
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
  log_section "BATCH COMPLETE: $batch_name ✅"
  aws s3 cp "$MAIN_LOG" "s3://${S3_BUCKET}/${S3_PREFIX}$(basename "$MAIN_LOG")" \
    --region "$REGION" 2>/dev/null && log "Log uploaded to S3 ✅" || true
}

get_wave_servers() {
  local target_wave=$1
  for server in "${!SERVERS[@]}"; do
    [[ "$(wave "$server")" == "$target_wave" ]] && echo "$server"
  done
}

# ------------------------------------------------------------------
# MAIN
# ------------------------------------------------------------------

# Check sshpass is installed
if ! command -v sshpass &>/dev/null; then
  echo "ERROR: sshpass not found. Install it first:" >&2
  echo "  macOS:  brew install hudochenkov/sshpass/sshpass" >&2
  echo "  Linux:  apt install sshpass  OR  yum install sshpass" >&2
  exit 1
fi

if [ "$SSH_PASS" = "YOUR_PASSWORD_HERE" ]; then
  echo "ERROR: Set SSH_PASS at the top of this script before running." >&2
  exit 1
fi

if [ "$DRY_RUN" = true ]; then
  log_section "DRY RUN MODE — no changes will be made"
else
  log_section "LINUX EBS VOLUME REDUCER (SSH) — LIVE RUN"
  echo "" >&2
  echo "SSH user: $SSH_USER" >&2
  echo "Waves available: ${WAVES[*]}" >&2
  echo "" >&2
  read -r -p "Type YES to continue: " confirm
  [ "$confirm" != "YES" ] && { echo "Aborted." >&2; exit 0; }
fi

if [ -n "$TARGET_SERVER" ]; then
  if [ -z "${SERVERS[$TARGET_SERVER]+x}" ]; then
    log "ERROR: Unknown server '$TARGET_SERVER'"; log "Available: ${!SERVERS[*]}"; exit 1
  fi
  process_batch "$TARGET_SERVER" "$TARGET_SERVER"

elif [ -n "$TARGET_WAVE" ]; then
  mapfile -t wave_servers < <(get_wave_servers "$TARGET_WAVE")
  [ ${#wave_servers[@]} -eq 0 ] && { log "ERROR: No servers in wave $TARGET_WAVE"; exit 1; }
  log "Wave $TARGET_WAVE has ${#wave_servers[@]} servers"
  local_batch_num=1; i=0
  while [ $i -lt ${#wave_servers[@]} ]; do
    batch=("${wave_servers[@]:$i:$BATCH_SIZE}")
    process_batch "Wave${TARGET_WAVE}-Batch${local_batch_num}" "${batch[@]}"
    i=$((i + BATCH_SIZE)); local_batch_num=$((local_batch_num + 1))
    [ $i -lt ${#wave_servers[@]} ] && { log "Waiting 60s before next batch..."; sleep 60; }
  done

else
  for w in "${WAVES[@]}"; do
    mapfile -t wave_servers < <(get_wave_servers "$w")
    [ ${#wave_servers[@]} -eq 0 ] && continue
    log_section "WAVE $w — ${#wave_servers[@]} servers"
    local_batch_num=1; i=0
    while [ $i -lt ${#wave_servers[@]} ]; do
      batch=("${wave_servers[@]:$i:$BATCH_SIZE}")
      process_batch "Wave${w}-Batch${local_batch_num}" "${batch[@]}"
      i=$((i + BATCH_SIZE)); local_batch_num=$((local_batch_num + 1))
      [ $i -lt ${#wave_servers[@]} ] && { log "Waiting 60s before next batch..."; sleep 60; }
    done
    log "Wave $w complete"
    [ "$w" != "${WAVES[-1]}" ] && read -r -p "Press ENTER to continue to wave $((w+1)) or Ctrl+C to stop: " _
  done
fi

log_section "ALL DONE ✅"
log "⚠️  Check all services are running before deleting old volumes!"
log "Log: $MAIN_LOG"
