#!/bin/bash
# =============================================================================
# EBS Volume Reducer — Phase 2 (Partitions already shrunk)
# =============================================================================
# Partitions have already been shrunk via SSM PowerShell.
# This script now:
#   1. Stops each instance
#   2. Snapshots all volumes
#   3. Creates new smaller EBS volumes from snapshots
#   4. Detaches old volumes
#   5. Attaches new volumes
#   6. Starts instance back up
#   7. Brings disks online via SSM
#
# Usage:
#   Dry run:  bash ebs_reducer_phase2.sh --dry-run
#   Live run: bash ebs_reducer_phase2.sh
# =============================================================================

set -euo pipefail


REGION="eu-west-1"
DRY_RUN=false
REATTACH_OLD=false
LOG_FILE="ebs-reduction-phase2-$(date -u +%Y%m%d-%H%M%S).log"
JSON_LOG_FILE="ebs-reduction-phase2-$(date -u +%Y%m%d-%H%M%S).jsonl"
S3_BUCKET="ebs-reports-013680824902-eu-west-1" 
S3_PREFIX="ebs-reduction-logs/"
SNAPSHOT_TIMEOUT_MINUTES=240

# Parse args
for arg in "$@"; do
  case $arg in
    --dry-run) DRY_RUN=true ;;
    --reattach-old) REATTACH_OLD=true ;;
  esac
done

# ------------------------------------------------------------------
log() { echo "$(date +%H:%M:%S)  $*" | tee -a "$LOG_FILE" >&2; }
json_escape() {
  local value=${1:-}
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=${value//$'\n'/\\n}
  value=${value//$'\r'/\\r}
  value=${value//$'\t'/\\t}
  printf '%s' "$value"
}
json_log() {
  local event=$1
  local instance_id=${2:-}
  local server_name=${3:-}
  local drive=${4:-}
  local old_vol_id=${5:-}
  local old_size_gb=${6:-}
  local new_size_gb=${7:-}
  local snapshot_id=${8:-}
  local new_vol_id=${9:-}
  local action=${10:-}
  local status=${11:-}
  local details=${12:-}
  printf '{"timestamp":"%s","event":"%s","region":"%s","instance_id":"%s","server_name":"%s","drive":"%s","old_volume_id":"%s","old_size_gb":"%s","new_size_gb":"%s","snapshot_id":"%s","new_volume_id":"%s","action":"%s","status":"%s","details":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$(json_escape "$event")" \
    "$(json_escape "$REGION")" \
    "$(json_escape "$instance_id")" \
    "$(json_escape "$server_name")" \
    "$(json_escape "$drive")" \
    "$(json_escape "$old_vol_id")" \
    "$(json_escape "$old_size_gb")" \
    "$(json_escape "$new_size_gb")" \
    "$(json_escape "$snapshot_id")" \
    "$(json_escape "$new_vol_id")" \
    "$(json_escape "$action")" \
    "$(json_escape "$status")" \
    "$(json_escape "$details")" >> "$JSON_LOG_FILE"
}
log_section() {
  log ""
  log "========================================"
  log "$*"
  log "========================================"
}

# ------------------------------------------------------------------
# TARGET SERVERS
# Format: "INSTANCE_ID|SERVER_NAME|DRIVE|NEW_SIZE_GB|DEVICE|OLD_VOLUME_ID"
# New sizes based on partitions already shrunk
# ------------------------------------------------------------------
VOLUMES=(
  # DB-1
  "i-xxxxxxxxxxxxxxxxx|xxxxxxxxxxxxxxxxx|C:|165|/dev/sda1|vol-xxxxxxxxxxxxxxxxx"
  "i-xxxxxxxxxxxxxxxxx|xxxxxxxxxxxxxxxxx|D:|1828|/dev/xvdf|vol-xxxxxxxxxxxxxxxxx"
  "i-xxxxxxxxxxxxxxxxx|xxxxxxxxxxxxxxxxx|E:|1000|/dev/xvdg|vol-xxxxxxxxxxxxxxxxx"
  # DB-2
  "i-xxxxxxxxxxxxxxxxx|xxxxxxxxxxxxxxxxx|C:|60|/dev/sda1|vol-xxxxxxxxxxxxxxxxx"
  "i-xxxxxxxxxxxxxxxxx|xxxxxxxxxxxxxxxxx|D:|1827|/dev/xvdf|vol-xxxxxxxxxxxxxxxxx"
  "i-xxxxxxxxxxxxxxxxx|xxxxxxxxxxxxxxxxx|E:|10|/dev/xvdg|vol-xxxxxxxxxxxxxxxxx"
)

declare -A INSTANCE_NAMES
INSTANCE_NAMES["i-xxxxxxxxxxxxxxxxx"]="xxxxxxxxxxxxxxxxx"
INSTANCE_NAMES["i-xxxxxxxxxxxxxxxxx"]="xxxxxxxxxxxxxxxxx"

# ------------------------------------------------------------------
stop_instance() {
  local instance_id=$1
  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would stop $instance_id"
    return
  fi
  log "Stopping instance $instance_id..."
  aws ec2 stop-instances --instance-ids "$instance_id" --region "$REGION" > /dev/null
  log "Waiting for instance to stop..."
  aws ec2 wait instance-stopped --instance-ids "$instance_id" --region "$REGION"
  log "Instance $instance_id stopped ✅"
}

# ------------------------------------------------------------------
start_instance() {
  local instance_id=$1
  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would start $instance_id"
    return
  fi
  log "Starting instance $instance_id..."
  aws ec2 start-instances --instance-ids "$instance_id" --region "$REGION" > /dev/null
  aws ec2 wait instance-running --instance-ids "$instance_id" --region "$REGION"
  log "Instance $instance_id running ✅"
}

# ------------------------------------------------------------------
snapshot_volume() {
  local vol_id=$1
  local description=$2
  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would snapshot $vol_id"
    echo "snap-dryrun"
    return
  fi

  # Smart rerun behavior:
  # 1) Reuse an existing pending snapshot for this source volume.
  # 2) Otherwise reuse the latest completed snapshot for this source volume.
  # 3) Only create a new snapshot if none exists.
  local existing_pending_snapshot existing_completed_snapshot
  existing_pending_snapshot=$(aws ec2 describe-snapshots \
    --owner-ids self \
    --region "$REGION" \
    --filters "Name=tag:SourceVolume,Values=$vol_id" "Name=status,Values=pending" \
    --query "reverse(sort_by(Snapshots,&StartTime))[0].SnapshotId" \
    --output text 2>/dev/null || echo "None")
  if [ -n "$existing_pending_snapshot" ] && [ "$existing_pending_snapshot" != "None" ]; then
    log "Reusing in-progress snapshot $existing_pending_snapshot for $vol_id"
    echo "$existing_pending_snapshot"
    return
  fi

  existing_completed_snapshot=$(aws ec2 describe-snapshots \
    --owner-ids self \
    --region "$REGION" \
    --filters "Name=tag:SourceVolume,Values=$vol_id" "Name=status,Values=completed" \
    --query "reverse(sort_by(Snapshots,&StartTime))[0].SnapshotId" \
    --output text 2>/dev/null || echo "None")
  if [ -n "$existing_completed_snapshot" ] && [ "$existing_completed_snapshot" != "None" ]; then
    log "Reusing latest completed snapshot $existing_completed_snapshot for $vol_id"
    echo "$existing_completed_snapshot"
    return
  fi

  local snap_id
  snap_id=$(aws ec2 create-snapshot \
    --volume-id "$vol_id" \
    --description "$description" \
    --region "$REGION" \
    --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=$description},{Key=CreatedBy,Value=EBSReducerScript},{Key=SourceVolume,Value=$vol_id}]" \
    --query "SnapshotId" \
    --output text)
  log "Snapshot started: $snap_id for $vol_id"
  echo "$snap_id"
}

# ------------------------------------------------------------------
wait_for_snapshot() {
  local snap_id=$1
  if [ "$DRY_RUN" = true ] || [ "$snap_id" = "snap-dryrun" ]; then
    return
  fi
  log "Waiting for snapshot $snap_id to complete (can take 30-60+ mins for large volumes)..."

  local deadline=$((SECONDS + SNAPSHOT_TIMEOUT_MINUTES * 60))
  while [ $SECONDS -lt $deadline ]; do
    local state progress
    state=$(aws ec2 describe-snapshots \
      --snapshot-ids "$snap_id" \
      --region "$REGION" \
      --query "Snapshots[0].State" \
      --output text 2>/dev/null || echo "unknown")
    progress=$(aws ec2 describe-snapshots \
      --snapshot-ids "$snap_id" \
      --region "$REGION" \
      --query "Snapshots[0].Progress" \
      --output text 2>/dev/null || echo "unknown")

    case "$state" in
      completed)
        log "Snapshot $snap_id completed ✅"
        return
        ;;
      error)
        log "ERROR: Snapshot $snap_id entered error state"
        exit 1
        ;;
      pending)
        log "Snapshot $snap_id still pending ($progress), retrying in 30s..."
        ;;
      *)
        log "Snapshot $snap_id state=$state progress=$progress, retrying in 30s..."
        ;;
    esac
    sleep 30
  done

  log "ERROR: Snapshot $snap_id did not complete within ${SNAPSHOT_TIMEOUT_MINUTES} minutes"
  exit 1
}

# ------------------------------------------------------------------
get_volume_az() {
  local vol_id=$1
  aws ec2 describe-volumes \
    --volume-ids "$vol_id" \
    --region "$REGION" \
    --query "Volumes[0].AvailabilityZone" \
    --output text
}

get_volume_type() {
  local vol_id=$1
  aws ec2 describe-volumes \
    --volume-ids "$vol_id" \
    --region "$REGION" \
    --query "Volumes[0].VolumeType" \
    --output text
}

get_volume_size() {
  local vol_id=$1
  aws ec2 describe-volumes \
    --volume-ids "$vol_id" \
    --region "$REGION" \
    --query "Volumes[0].Size" \
    --output text
}

get_snapshot_volume_size() {
  local snap_id=$1
  aws ec2 describe-snapshots \
    --snapshot-ids "$snap_id" \
    --region "$REGION" \
    --query "Snapshots[0].VolumeSize" \
    --output text
}

# ------------------------------------------------------------------
create_volume_from_snapshot() {
  local snap_id=$1
  local size_gb=$2
  local az=$3
  local vol_type=$4
  local name_tag=$5
  local old_vol_id=$6

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would create ${size_gb}GB $vol_type from $snap_id in $az"
    echo "vol-dryrun"
    return
  fi

  local new_vol_id
  new_vol_id=$(aws ec2 create-volume \
    --snapshot-id "$snap_id" \
    --availability-zone "$az" \
    --size "$size_gb" \
    --volume-type "gp3" \
    --region "$REGION" \
    --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$name_tag},{Key=CreatedBy,Value=EBSReducerScript},{Key=ReducedFrom,Value=$old_vol_id},{Key=SnapshotUsed,Value=$snap_id}]" \
    --query "VolumeId" \
    --output text)

  log "Creating volume $new_vol_id (${size_gb}GB) from $snap_id..."
  aws ec2 wait volume-available --volume-ids "$new_vol_id" --region "$REGION"
  log "Volume $new_vol_id available ✅"
  echo "$new_vol_id"
}

# ------------------------------------------------------------------
detach_volume() {
  local vol_id=$1
  local instance_id=$2
  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would detach $vol_id"
    return
  fi
  log "Detaching $vol_id..."
  aws ec2 detach-volume --volume-id "$vol_id" --instance-id "$instance_id" --region "$REGION" > /dev/null
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "Detached $vol_id ✅"
}

# ------------------------------------------------------------------
attach_volume() {
  local vol_id=$1
  local instance_id=$2
  local device=$3
  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would attach $vol_id at $device"
    return
  fi
  log "Attaching $vol_id at $device..."
  aws ec2 attach-volume \
    --volume-id "$vol_id" \
    --instance-id "$instance_id" \
    --device "$device" \
    --region "$REGION" > /dev/null
  aws ec2 wait volume-in-use --volume-ids "$vol_id" --region "$REGION"
  log "Attached $vol_id at $device ✅"
}

# ------------------------------------------------------------------
get_attached_volume_for_device() {
  local instance_id=$1
  local device=$2
  aws ec2 describe-volumes \
    --region "$REGION" \
    --filters "Name=attachment.instance-id,Values=$instance_id" "Name=attachment.device,Values=$device" \
    --query "Volumes[0].VolumeId" \
    --output text 2>/dev/null || echo "None"
}

# ------------------------------------------------------------------
wait_ssm_online() {
  local instance_id=$1
  if [ "$DRY_RUN" = true ]; then
    return
  fi
  log "Waiting for SSM to come online on $instance_id..."
  local deadline=$((SECONDS + 600))
  while [ $SECONDS -lt $deadline ]; do
    local status
    status=$(aws ssm describe-instance-information \
      --filters "Key=InstanceIds,Values=$instance_id" \
      --region "$REGION" \
      --query "InstanceInformationList[0].PingStatus" \
      --output text 2>/dev/null || echo "None")
    if [ "$status" = "Online" ]; then
      log "SSM online ✅"
      return
    fi
    log "SSM not ready yet, retrying in 20s..."
    sleep 20
  done
  log "WARNING: SSM did not come online within 10 mins"
}

# ------------------------------------------------------------------
bring_disks_online() {
  local instance_id=$1
  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would bring disks online on $instance_id"
    return
  fi
  log "Bringing disks online via SSM..."
  local cmd_id
  cmd_id=$(aws ssm send-command \
    --instance-ids "$instance_id" \
    --document-name "AWS-RunPowerShellScript" \
    --region "$REGION" \
    --parameters 'commands=["Get-Disk | Where-Object { $_.OperationalStatus -eq '\''Offline'\'' } | ForEach-Object { Set-Disk -Number $_.Number -IsOffline $false; Set-Disk -Number $_.Number -IsReadOnly $false }; Get-Volume | Where-Object { $_.DriveLetter } | ForEach-Object { Write-Output \"Drive $($_.DriveLetter): $([math]::Round($_.Size/1GB,1))GB\" }"]' \
    --query "Command.CommandId" \
    --output text)

  sleep 30
  local output
  output=$(aws ssm get-command-invocation \
    --command-id "$cmd_id" \
    --instance-id "$instance_id" \
    --region "$REGION" \
    --query "StandardOutputContent" \
    --output text 2>/dev/null || echo "Could not retrieve output")
  log "Disk output: $output"
}

# ------------------------------------------------------------------
push_log_to_s3() {
  log "Pushing log to S3..."
  aws s3 cp "$LOG_FILE" "s3://${S3_BUCKET}/${S3_PREFIX}${LOG_FILE}" --region "$REGION" && \
    log "Log uploaded to s3://${S3_BUCKET}/${S3_PREFIX}${LOG_FILE} ✅" || \
    log "WARNING: Could not push to S3 — log saved locally: $LOG_FILE"
  aws s3 cp "$JSON_LOG_FILE" "s3://${S3_BUCKET}/${S3_PREFIX}${JSON_LOG_FILE}" --region "$REGION" && \
    log "JSON log uploaded to s3://${S3_BUCKET}/${S3_PREFIX}${JSON_LOG_FILE} ✅" || \
    log "WARNING: Could not push JSON log to S3 — log saved locally: $JSON_LOG_FILE"
}

# =============================================================================
# MAIN
# =============================================================================

INSTANCES=("i-008843ef35a43c644" "i-09bd668c255cb75ad")

if [ "$DRY_RUN" = true ]; then
  log_section "DRY RUN MODE — no changes will be made"
elif [ "$REATTACH_OLD" = true ]; then
  log_section "ROLLBACK MODE — will reattach previous old volumes"
else
  log_section "LIVE RUN — will stop instances and swap volumes"
  echo ""
  echo "Old volumes will be DETACHED but NOT deleted."
  echo ""
  read -r -p "Type YES to continue: " confirm
  if [ "$confirm" != "YES" ]; then
    log "Aborted."
    exit 0
  fi
fi

# Rollback path: reattach old volumes listed in VOLUMES
if [ "$REATTACH_OLD" = true ]; then
  for INSTANCE_ID in "${INSTANCES[@]}"; do
    SERVER_NAME=${INSTANCE_NAMES[$INSTANCE_ID]-$INSTANCE_ID}
    log_section "Rollback: $SERVER_NAME ($INSTANCE_ID)"

    declare -A RB_OLD_VOLS RB_DEVICES
    for entry in "${VOLUMES[@]}"; do
      IFS='|' read -r iid _name drive _new_size device old_vol <<< "$entry"
      [ "$iid" != "$INSTANCE_ID" ] && continue
      RB_OLD_VOLS[$drive]=$old_vol
      RB_DEVICES[$drive]=$device
      log "  $drive -> old volume ${old_vol} on ${device}"
    done

    stop_instance "$INSTANCE_ID"
    log_section "Detaching current volumes before rollback attach"
    for drive in "${!RB_OLD_VOLS[@]}"; do
      current_vol=$(get_attached_volume_for_device "$INSTANCE_ID" "${RB_DEVICES[$drive]}")
      if [ -n "$current_vol" ] && [ "$current_vol" != "None" ] && [ "$current_vol" != "${RB_OLD_VOLS[$drive]}" ]; then
        detach_volume "$current_vol" "$INSTANCE_ID"
        json_log "rollback_detached_current" "$INSTANCE_ID" "$SERVER_NAME" "$drive" "${RB_OLD_VOLS[$drive]}" "" "" "" "$current_vol" "detach_current_for_rollback" "completed" "Detached currently attached volume from device before old volume reattach"
      else
        log "  $drive -> no different current volume to detach on ${RB_DEVICES[$drive]}"
      fi
    done

    log_section "Reattaching old volumes"
    for drive in "${!RB_OLD_VOLS[@]}"; do
      attach_volume "${RB_OLD_VOLS[$drive]}" "$INSTANCE_ID" "${RB_DEVICES[$drive]}"
      json_log "rollback_attached_old" "$INSTANCE_ID" "$SERVER_NAME" "$drive" "${RB_OLD_VOLS[$drive]}" "" "" "" "" "reattach_old_volume" "completed" "Reattached old volume to original device"
    done

    start_instance "$INSTANCE_ID"
    wait_ssm_online "$INSTANCE_ID"
    bring_disks_online "$INSTANCE_ID"

    unset RB_OLD_VOLS RB_DEVICES
    declare -A RB_OLD_VOLS RB_DEVICES
  done

  push_log_to_s3
  log_section "ROLLBACK DONE — old volumes reattached"
  exit 0
fi

# Process each instance
for INSTANCE_ID in "${INSTANCES[@]}"; do

  SERVER_NAME=${INSTANCE_NAMES[$INSTANCE_ID]-$INSTANCE_ID}
  if [ "$SERVER_NAME" = "$INSTANCE_ID" ]; then
    log "WARNING: No INSTANCE_NAMES entry found for $INSTANCE_ID, using instance ID as name"
  fi
  log_section "Processing: $SERVER_NAME ($INSTANCE_ID)"

  # Collect volumes for this instance
  declare -A OLD_VOLS NEW_VOLS SNAP_IDS DEVICES NEW_SIZES OLD_SIZES

  for entry in "${VOLUMES[@]}"; do
    IFS='|' read -r iid name drive new_size device old_vol <<< "$entry"
    [ "$iid" != "$INSTANCE_ID" ] && continue
    OLD_VOLS[$drive]=$old_vol
    NEW_SIZES[$drive]=$new_size
    DEVICES[$drive]=$device
    log "  $drive → $old_vol  new size=${new_size}GB  device=$device"
    if [ "$DRY_RUN" = true ]; then
      OLD_SIZE="unknown"
    else
      OLD_SIZE=$(get_volume_size "$old_vol")
    fi
    OLD_SIZES[$drive]=$OLD_SIZE
    json_log \
      "volume_plan" \
      "$INSTANCE_ID" \
      "$SERVER_NAME" \
      "$drive" \
      "$old_vol" \
      "$OLD_SIZE" \
      "$new_size" \
      "" \
      "" \
      "plan_resize" \
      "planned" \
      "Will create smaller replacement volume from snapshot"
  done

  # 1. Stop instance
  stop_instance "$INSTANCE_ID"

  # 2. Snapshot all volumes
  log_section "Snapshotting volumes for $SERVER_NAME"
  for drive in "${!OLD_VOLS[@]}"; do
    VOL_ID=${OLD_VOLS[$drive]}
    SAFE_NAME=$(echo "$SERVER_NAME" | tr ' []' '_' | tr -s '_')
    SAFE_DRIVE=$(echo "$drive" | tr -d ':')
    DESC="EBSReducer-${SAFE_NAME}-${SAFE_DRIVE}-$(date -u +%Y%m%d-%H%M%S)"
    SNAP_ID=$(snapshot_volume "$VOL_ID" "$DESC")
    SNAP_IDS[$drive]=$SNAP_ID
    log "  $drive → snapshot ${SNAP_ID}"
    json_log \
      "snapshot_created" \
      "$INSTANCE_ID" \
      "$SERVER_NAME" \
      "$drive" \
      "$VOL_ID" \
      "${OLD_SIZES[$drive]}" \
      "${NEW_SIZES[$drive]}" \
      "$SNAP_ID" \
      "" \
      "snapshot_old_volume" \
      "completed" \
      "Snapshot created before detach"
  done

  # 3. Wait for all snapshots
  log_section "Waiting for snapshots to complete"
  for drive in "${!SNAP_IDS[@]}"; do
    wait_for_snapshot "${SNAP_IDS[$drive]}"
  done

  # 4. Create new smaller volumes
  log_section "Creating new smaller volumes"
  for drive in "${!OLD_VOLS[@]}"; do
    VOL_ID=${OLD_VOLS[$drive]}
    SNAP_ID=${SNAP_IDS[$drive]}
    NEW_SIZE=${NEW_SIZES[$drive]}
    SNAPSHOT_MIN_SIZE=$(get_snapshot_volume_size "$SNAP_ID")
    if [ "$SNAPSHOT_MIN_SIZE" = "None" ] || [ "$SNAPSHOT_MIN_SIZE" = "null" ]; then
      log "ERROR: Could not read snapshot minimum size for $SNAP_ID"
      exit 1
    fi
    if [ "$NEW_SIZE" -lt "$SNAPSHOT_MIN_SIZE" ]; then
      log "ERROR: Requested ${NEW_SIZE}GB for $drive is below snapshot minimum ${SNAPSHOT_MIN_SIZE}GB (snapshot $SNAP_ID)."
      log "ERROR: Update NEW_SIZE_GB in VOLUMES to >= ${SNAPSHOT_MIN_SIZE}GB, then rerun."
      json_log \
        "volume_size_validation_failed" \
        "$INSTANCE_ID" \
        "$SERVER_NAME" \
        "$drive" \
        "$VOL_ID" \
        "${OLD_SIZES[$drive]}" \
        "$NEW_SIZE" \
        "$SNAP_ID" \
        "" \
        "validate_new_size" \
        "failed" \
        "Requested size below snapshot minimum size"
      exit 1
    fi
    AZ=$(get_volume_az "$VOL_ID")
    VOL_TYPE=$(get_volume_type "$VOL_ID")
    SAFE_NAME=$(echo "$SERVER_NAME" | tr ' []' '_' | tr -s '_')
    SAFE_DRIVE=$(echo "$drive" | tr -d ':')
    NAME_TAG="reduced-${SAFE_NAME}-${SAFE_DRIVE}"
    NEW_VOL=$(create_volume_from_snapshot "$SNAP_ID" "$NEW_SIZE" "$AZ" "$VOL_TYPE" "$NAME_TAG" "$VOL_ID")
    NEW_VOLS[$drive]=$NEW_VOL
    ACTUAL_NEW_SIZE=$(get_volume_size "$NEW_VOL")
    if [ "$ACTUAL_NEW_SIZE" != "$NEW_SIZE" ]; then
      log "ERROR: New volume $NEW_VOL for $drive is ${ACTUAL_NEW_SIZE}GB, expected ${NEW_SIZE}GB. Aborting before detach."
      json_log \
        "volume_size_mismatch" \
        "$INSTANCE_ID" \
        "$SERVER_NAME" \
        "$drive" \
        "$VOL_ID" \
        "${OLD_SIZES[$drive]}" \
        "$NEW_SIZE" \
        "$SNAP_ID" \
        "$NEW_VOL" \
        "verify_created_volume_size" \
        "failed" \
        "Created volume size does not match requested size"
      exit 1
    fi
    log "  $drive → new volume $NEW_VOL (${NEW_SIZE}GB)"
    json_log \
      "new_volume_created" \
      "$INSTANCE_ID" \
      "$SERVER_NAME" \
      "$drive" \
      "$VOL_ID" \
      "${OLD_SIZES[$drive]}" \
      "$NEW_SIZE" \
      "$SNAP_ID" \
      "$NEW_VOL" \
      "create_replacement_volume" \
      "completed" \
      "Created replacement volume from snapshot"
  done

  # 5. Detach old volumes
  log_section "Detaching old volumes"
  for drive in "${!OLD_VOLS[@]}"; do
    detach_volume "${OLD_VOLS[$drive]}" "$INSTANCE_ID"
    json_log \
      "old_volume_detached" \
      "$INSTANCE_ID" \
      "$SERVER_NAME" \
      "$drive" \
      "${OLD_VOLS[$drive]}" \
      "${OLD_SIZES[$drive]}" \
      "${NEW_SIZES[$drive]}" \
      "${SNAP_IDS[$drive]}" \
      "${NEW_VOLS[$drive]}" \
      "detach_only" \
      "completed" \
      "Old volume detached and kept for rollback (not deleted)"
  done

  # 6. Attach new volumes
  log_section "Attaching new volumes"
  for drive in "${!NEW_VOLS[@]}"; do
    attach_volume "${NEW_VOLS[$drive]}" "$INSTANCE_ID" "${DEVICES[$drive]}"
    json_log \
      "new_volume_attached" \
      "$INSTANCE_ID" \
      "$SERVER_NAME" \
      "$drive" \
      "${OLD_VOLS[$drive]}" \
      "${OLD_SIZES[$drive]}" \
      "${NEW_SIZES[$drive]}" \
      "${SNAP_IDS[$drive]}" \
      "${NEW_VOLS[$drive]}" \
      "attach_replacement" \
      "completed" \
      "Replacement volume attached to instance"
  done

  # 7. Start instance
  start_instance "$INSTANCE_ID"

  # 8. Bring disks online
  wait_ssm_online "$INSTANCE_ID"
  bring_disks_online "$INSTANCE_ID"

  # Summary
  log_section "Summary: $SERVER_NAME"
  for drive in "${!OLD_VOLS[@]}"; do
    log "  $drive"
    log "       old vol : ${OLD_VOLS[$drive]} (detached, NOT deleted — keep for rollback)"
    log "       old size: ${OLD_SIZES[$drive]}GB"
    log "       new vol : ${NEW_VOLS[$drive]:-vol-dryrun}"
    log "       snapshot: ${SNAP_IDS[$drive]}"
    log "       new size: ${NEW_SIZES[$drive]}GB"
  done

  # Clear arrays for next server
  unset OLD_VOLS NEW_VOLS SNAP_IDS DEVICES NEW_SIZES OLD_SIZES
  declare -A OLD_VOLS NEW_VOLS SNAP_IDS DEVICES NEW_SIZES OLD_SIZES

done

# Push log to S3
push_log_to_s3

log_section "ALL DONE — verify servers are working before deleting old volumes!"
