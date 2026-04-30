!/bin/bash
# =============================================================================
# EBS Volume Reducer — Robocopy Method (DB-1 only)
# =============================================================================
# Usage:
#   Dry run:  bash ebs_robocopy_db1.sh --dry-run
#   Live run: bash ebs_robocopy_db1.sh
#
# Requires: aws-cli, jq
#
# Idempotent: existing volumes/attachments from a prior partial run are reused.
# Quoting: all PowerShell is passed via jq --rawfile so double-quotes inside
#           PowerShell never interact with bash string expansion.
# =============================================================================

set -euo pipefail

# ------------------------------------------------------------------
# PREREQ CHECK
# ------------------------------------------------------------------
for bin in aws jq; do
  command -v "$bin" >/dev/null 2>&1 || { echo "ERROR: $bin not found in PATH"; exit 1; }
done

# ------------------------------------------------------------------
# CONFIG
# ------------------------------------------------------------------
REGION="eu-west-1"
INSTANCE_ID="i-xxxxxxxxxxxxxxxxx"
SERVER_NAME="xxxxxxxxxxxxxxxxx"
DRY_RUN=false
LOG_FILE="xxxxxxxxxxxxxxxxx-$(date -u +%Y%m%d-%H%M%S).log"
S3_BUCKET="xxxxxxxxxxxxxxxxx"   # <-- update this
S3_PREFIX="ebs-reduction-logs/"
JSON_LOG_FILE="xxxxxxxxxxxxxxxxx-$(date -u +%Y%m%d-%H%M%S).jsonl"

# Old volume IDs (for rollback)
OLD_VOL_C="vol-xxxxxxxxxxxxxxxxx"   # 500GB  C: /dev/sda1
OLD_VOL_D="vol-xxxxxxxxxxxxxxxxx"   # 2000GB D: /dev/xvdf
OLD_VOL_E="vol-xxxxxxxxxxxxxxxxx"   # 2000GB E: /dev/xvdg

# New volume sizes
NEW_SIZE_C=165
NEW_SIZE_D=1828
NEW_SIZE_E=1000

# Name tags — used to find existing volumes on resume
NEW_TAG_C="reduced-xxxxxxxxxxxxxxxxx-C"
NEW_TAG_D="reduced-xxxxxxxxxxxxxxxxx-D"
NEW_TAG_E="reduced-xxxxxxxxxxxxxxxxx-E"

# Devices for new volumes
DEVICE_C="/dev/xvdp"
DEVICE_D="/dev/xvdq"
DEVICE_E="/dev/xvdr"

# Availability zone
AZ="eu-west-1a"

# Robocopy monitoring
ROBOCOPY_CHECK_INTERVAL=120   # check every 2 mins
ROBOCOPY_TIMEOUT=28800        # 8 hour max wait

# Temp dir for PowerShell script files
TMPDIR_PS=$(mktemp -d)
trap 'rm -rf "$TMPDIR_PS"' EXIT

# Parse args
for arg in "$@"; do
  case $arg in
    --dry-run) DRY_RUN=true ;;
  esac
done

# ------------------------------------------------------------------
# LOGGING
# ------------------------------------------------------------------
log() { echo "$(date +%H:%M:%S)  $*" | tee -a "$LOG_FILE" >&2; }
log_section() {
  log ""
  log "========================================"
  log "$*"
  log "========================================"
}

# ------------------------------------------------------------------
# ps_file VARNAME — write stdin to a temp .ps1 file, store path in VARNAME
# Usage:
#   ps_file MY_VAR <<'EOF'
#   Write-Output "anything here, no escaping needed"
#   EOF
# ------------------------------------------------------------------
ps_file() {
  local varname=$1
  local f
  f=$(mktemp "$TMPDIR_PS/ps_XXXXXX.ps1")
  cat > "$f"
  printf -v "$varname" '%s' "$f"
}

# ------------------------------------------------------------------
# ssm_params PS_FILE — build {"commands":["<ps content>"]} via jq
# jq handles all escaping; bash never sees the PowerShell content as a string
# ------------------------------------------------------------------
ssm_params() {
  local ps_file=$1
  # Read file, collapse newlines to spaces (SSM single-command mode), let jq escape
  jq -n --rawfile ps "$ps_file" '{"commands": [$ps | gsub("\n"; " ")]}'
}

# ------------------------------------------------------------------
# send_ssm PS_FILE TIMEOUT — returns command ID on stdout
# ------------------------------------------------------------------
send_ssm() {
  local ps_file=$1
  local timeout=$2
  local params
  params=$(ssm_params "$ps_file")

  aws ssm send-command \
    --region "$REGION" \
    --cli-input-json "$(jq -n \
        --arg iid   "$INSTANCE_ID" \
        --argjson p "$params" \
        --argjson t "$timeout" \
        '{InstanceIds:[$iid],DocumentName:"AWS-RunPowerShellScript",TimeoutSeconds:$t,Parameters:$p}')" \
    --query "Command.CommandId" \
    --output text
}

# ------------------------------------------------------------------
# run_ssm DESCRIPTION PS_FILE [TIMEOUT]
# ------------------------------------------------------------------
run_ssm() {
  local description=$1
  local ps_file=$2
  local timeout=${3:-300}
  log "SSM: $description"

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would run: $description"
    return
  fi

  local cmd_id
  cmd_id=$(send_ssm "$ps_file" "$timeout")
  log "Command ID: $cmd_id"

  local deadline=$((SECONDS + timeout))
  while [ $SECONDS -lt $deadline ]; do
    local status
    status=$(aws ssm get-command-invocation \
      --command-id "$cmd_id" \
      --instance-id "$INSTANCE_ID" \
      --region "$REGION" \
      --query "Status" \
      --output text 2>/dev/null || echo "Pending")

    case "$status" in
      Success)
        local output
        output=$(aws ssm get-command-invocation \
          --command-id "$cmd_id" \
          --instance-id "$INSTANCE_ID" \
          --region "$REGION" \
          --query "StandardOutputContent" \
          --output text)
        log "$output"
        return 0
        ;;
      Failed|Cancelled|TimedOut)
        local error
        error=$(aws ssm get-command-invocation \
          --command-id "$cmd_id" \
          --instance-id "$INSTANCE_ID" \
          --region "$REGION" \
          --query "StandardErrorContent" \
          --output text)
        log "ERROR: $error"
        exit 1
        ;;
      *)
        sleep 15
        ;;
    esac
  done

  log "ERROR: SSM timed out after ${timeout}s"
  exit 1
}

# ------------------------------------------------------------------
# run_ssm_fire_and_forget DESCRIPTION PS_FILE
# ------------------------------------------------------------------
run_ssm_fire_and_forget() {
  local description=$1
  local ps_file=$2
  log "SSM background: $description"

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would run background: $description"
    return
  fi

  send_ssm "$ps_file" 60 > /dev/null
  log "Background command sent ✅"
}

# ------------------------------------------------------------------
# IDEMPOTENT volume helpers
# ------------------------------------------------------------------
get_or_create_volume() {
  local size_gb=$1
  local name_tag=$2
  local old_vol=$3

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would get-or-create ${size_gb}GB volume tagged Name=$name_tag"
    echo "vol-dryrun"
    return
  fi

  local existing_vol
  existing_vol=$(aws ec2 describe-volumes \
    --filters \
      "Name=tag:Name,Values=$name_tag" \
      "Name=tag:CreatedBy,Values=EBSRobocopyScript" \
    --region "$REGION" \
    --query "Volumes[?State!='deleting' && State!='deleted'].VolumeId | [0]" \
    --output text 2>/dev/null || echo "None")

  if [ "$existing_vol" != "None" ] && [ -n "$existing_vol" ]; then
    local existing_state
    existing_state=$(aws ec2 describe-volumes \
      --volume-ids "$existing_vol" \
      --region "$REGION" \
      --query "Volumes[0].State" \
      --output text)
    log "Reusing existing volume $existing_vol (state: $existing_state) for $name_tag ✅"
    if [ "$existing_state" = "creating" ]; then
      log "Waiting for $existing_vol to become available..."
      aws ec2 wait volume-available --volume-ids "$existing_vol" --region "$REGION"
      log "Volume $existing_vol available ✅"
    fi
    echo "$existing_vol"
    return
  fi

  log "No existing volume for $name_tag — creating new ${size_gb}GB gp3..."
  local vol_id
  vol_id=$(aws ec2 create-volume \
    --availability-zone "$AZ" \
    --size "$size_gb" \
    --volume-type "gp3" \
    --region "$REGION" \
    --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$name_tag},{Key=CreatedBy,Value=EBSRobocopyScript},{Key=ReplacementFor,Value=$old_vol}]" \
    --query "VolumeId" \
    --output text)

  log "Created $vol_id (${size_gb}GB) — waiting for available..."
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "Volume $vol_id available ✅"
  echo "$vol_id"
}

attach_volume_idempotent() {
  local vol_id=$1
  local device=$2

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would attach $vol_id at $device"
    return
  fi

  local attach_state
  attach_state=$(aws ec2 describe-volumes \
    --volume-ids "$vol_id" \
    --region "$REGION" \
    --query "Volumes[0].Attachments[?InstanceId=='$INSTANCE_ID'].State | [0]" \
    --output text 2>/dev/null || echo "None")

  case "$attach_state" in
    attached)
      local attached_device
      attached_device=$(aws ec2 describe-volumes \
        --volume-ids "$vol_id" \
        --region "$REGION" \
        --query "Volumes[0].Attachments[?InstanceId=='$INSTANCE_ID'].Device | [0]" \
        --output text)
      log "Volume $vol_id already attached at $attached_device — skipping ✅"
      return
      ;;
    attaching)
      log "Volume $vol_id is attaching — waiting..."
      aws ec2 wait volume-in-use --volume-ids "$vol_id" --region "$REGION"
      log "Volume $vol_id now in-use ✅"
      return
      ;;
    *)
      log "Attaching $vol_id at $device..."
      aws ec2 attach-volume \
        --volume-id "$vol_id" \
        --instance-id "$INSTANCE_ID" \
        --device "$device" \
        --region "$REGION" > /dev/null
      aws ec2 wait volume-in-use --volume-ids "$vol_id" --region "$REGION"
      log "Attached $vol_id ✅"
      ;;
  esac
}

detach_volume() {
  local vol_id=$1

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would detach $vol_id"
    return
  fi

  local state
  state=$(aws ec2 describe-volumes \
    --volume-ids "$vol_id" \
    --region "$REGION" \
    --query "Volumes[0].State" \
    --output text 2>/dev/null || echo "unknown")

  if [ "$state" = "available" ]; then
    log "Volume $vol_id already detached — skipping ✅"
    return
  fi

  log "Detaching $vol_id (NOT deleting — kept for rollback)..."
  aws ec2 detach-volume \
    --volume-id "$vol_id" \
    --instance-id "$INSTANCE_ID" \
    --region "$REGION" > /dev/null
  aws ec2 wait volume-available --volume-ids "$vol_id" --region "$REGION"
  log "Detached $vol_id ✅"
}

wait_ssm_online() {
  if [ "$DRY_RUN" = true ]; then return; fi
  log "Waiting for SSM online..."
  local deadline=$((SECONDS + 600))
  while [ $SECONDS -lt $deadline ]; do
    local status
    status=$(aws ssm describe-instance-information \
      --filters "Key=InstanceIds,Values=$INSTANCE_ID" \
      --region "$REGION" \
      --query "InstanceInformationList[0].PingStatus" \
      --output text 2>/dev/null || echo "None")
    if [ "$status" = "Online" ]; then
      log "SSM online ✅"
      return
    fi
    log "SSM not ready ($status) — retrying in 20s..."
    sleep 20
  done
  log "WARNING: SSM did not come online within 10 mins"
}

push_log_to_s3() {
  local log_files=("$LOG_FILE" "$JSON_LOG_FILE")

  for file in "${log_files[@]}"; do
    log "Pushing $file to S3..."
    if aws s3 cp "$file" "s3://${S3_BUCKET}/${S3_PREFIX}${file}" --region "$REGION"; then
      log "$file uploaded successfully ✅"
    else
      log "WARNING: Could not push $file to S3"
    fi
  done
}


# =============================================================================
# MAIN
# =============================================================================

if [ "$DRY_RUN" = true ]; then
  log_section "DRY RUN MODE — no changes will be made"
else
  log_section "LIVE RUN — $SERVER_NAME"
  echo ""
  echo "This will:"
  echo "  - Get or create 3 new EBS volumes (${NEW_SIZE_C}GB, ${NEW_SIZE_D}GB, ${NEW_SIZE_E}GB)"
  echo "    (existing volumes from a previous run are reused automatically)"
  echo "  - Stop SQL Server (MSSQL\$CRMBOTESTDB1) temporarily"
  echo "  - Robocopy all data to new volumes (background jobs, /XO resume-safe)"
  echo "  - Swap drive letters C: D: E:"
  echo "  - Start SQL Server"
  echo "  - Reboot and verify"
  echo "  - Detach old volumes (NOT deleted — kept for rollback)"
  echo ""
  echo "SQL Server downtime: ~3-5 hours (during copy)"
  echo "Instance stays running throughout."
  echo ""
  read -r -p "Type YES to continue: " confirm
  if [ "$confirm" != "YES" ]; then
    log "Aborted."
    exit 0
  fi
fi

# ------------------------------------------------------------------
log_section "STEP 1 — Snapshots already taken — skipping"
log "Using existing snapshots as safety net"

# ------------------------------------------------------------------
log_section "STEP 2 — Get or create new EBS volumes (idempotent)"
NEW_VOL_C=$(get_or_create_volume "$NEW_SIZE_C" "$NEW_TAG_C" "$OLD_VOL_C")
NEW_VOL_D=$(get_or_create_volume "$NEW_SIZE_D" "$NEW_TAG_D" "$OLD_VOL_D")
NEW_VOL_E=$(get_or_create_volume "$NEW_SIZE_E" "$NEW_TAG_E" "$OLD_VOL_E")
log "Volumes:"
log "  C: $NEW_VOL_C (${NEW_SIZE_C}GB)"
log "  D: $NEW_VOL_D (${NEW_SIZE_D}GB)"
log "  E: $NEW_VOL_E (${NEW_SIZE_E}GB)"

# ------------------------------------------------------------------
log_section "STEP 3 — Attach new volumes (idempotent)"
attach_volume_idempotent "$NEW_VOL_C" "$DEVICE_C"
attach_volume_idempotent "$NEW_VOL_D" "$DEVICE_D"
attach_volume_idempotent "$NEW_VOL_E" "$DEVICE_E"
log "Waiting 30s for Windows to detect new disks..."
sleep 30

# ------------------------------------------------------------------
log_section "STEP 4 — Initialise and format new volumes"
ps_file PS4 <<'PSEOF'
$newDisks = Get-Disk | Where-Object { $_.PartitionStyle -eq 'RAW' }
if ($newDisks) {
  foreach ($disk in $newDisks) {
    Write-Output "Formatting disk $($disk.Number) $([math]::Round($disk.Size/1GB,1))GB"
    Initialize-Disk -Number $disk.Number -PartitionStyle MBR -PassThru |
      New-Partition -AssignDriveLetter -UseMaximumSize |
      Format-Volume -FileSystem NTFS -NewFileSystemLabel 'NewVol' -Confirm:$false | Out-Null
    Write-Output "Disk $($disk.Number) ready"
  }
} else {
  Write-Output "No RAW disks found — already formatted, skipping"
}
Get-PSDrive -PSProvider FileSystem | Select-Object Name, @{N='GB';E={$([math]::Round(($_.Used+$_.Free)/1GB,1))}}
PSEOF
run_ssm "Format new disks" "$PS4" 300

# ------------------------------------------------------------------
log_section "STEP 5 — Stop SQL Server"
ps_file PS5 <<'PSEOF'
$svc = Get-Service 'MSSQL$CRMBOTESTDB1' -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq 'Running') {
  Stop-Service -Name 'MSSQL$CRMBOTESTDB1' -Force
  Start-Sleep -Seconds 10
} else {
  Write-Output "SQL Server already stopped — skipping"
}
$s = (Get-Service 'MSSQL$CRMBOTESTDB1').Status
Write-Output "SQL Server: $s"
if ($s -ne 'Stopped') { throw 'SQL Server did not stop!' }
PSEOF
run_ssm "Stop SQL Server" "$PS5" 120

# ------------------------------------------------------------------
log_section "STEP 6 — Start Robocopy jobs in background"
log "All 3 drives copying simultaneously"
log "Logs: C:\robocopy-c.log  D:\robocopy-d.log  E:\robocopy-e.log"

ps_file PS6_CHECK <<'PSEOF'
$existing = Get-Job -Name Robocopy* -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Running' }
if ($existing) {
  Write-Output "ALREADY_RUNNING: $($existing.Count) jobs active"
  $existing | Select-Object Name, State
} else {
  Write-Output "NO_RUNNING_JOBS"
}
PSEOF
run_ssm "Check if Robocopy jobs already running" "$PS6_CHECK" 60

ps_file PS6_START <<'PSEOF'
$jobs = Get-Job -Name Robocopy* -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Running' }
if ($jobs.Count -gt 0) {
  Write-Output "Robocopy already running ($($jobs.Count) jobs) — not restarting"
  exit 0
}
$disks = Get-Disk | Where-Object { $_.Number -ge 3 }
$dC = ($disks | Where-Object { $_.Size -lt 200GB }                          | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
$dD = ($disks | Where-Object { $_.Size -gt 1800GB -and $_.Size -lt 1900GB } | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
$dE = ($disks | Where-Object { $_.Size -gt 900GB  -and $_.Size -lt 1100GB } | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
Write-Output "Copying C->$dC  D->$dD  E->$dE"
Start-Job -Name RobocopyC -ScriptBlock {
  param($s,$d)
  robocopy $s $d /E /COPYALL /DCOPY:ALL /XO /XD 'System Volume Information' '$RECYCLE.BIN' /XF pagefile.sys hiberfil.sys swapfile.sys /R:3 /W:5 /LOG:C:\robocopy-c.log
} -ArgumentList 'C:\', "${dC}:\"
Start-Job -Name RobocopyD -ScriptBlock {
  param($s,$d)
  robocopy $s $d /E /COPYALL /DCOPY:ALL /XO /XD 'System Volume Information' '$RECYCLE.BIN' /R:3 /W:5 /LOG:D:\robocopy-d.log
} -ArgumentList 'D:\', "${dD}:\"
Start-Job -Name RobocopyE -ScriptBlock {
  param($s,$d)
  robocopy $s $d /E /COPYALL /DCOPY:ALL /XO /XD 'System Volume Information' '$RECYCLE.BIN' /R:3 /W:5 /LOG:E:\robocopy-e.log
} -ArgumentList 'E:\', "${dE}:\"
Write-Output 'Jobs started'
Get-Job | Select-Object Name, State
PSEOF
run_ssm_fire_and_forget "Start background Robocopy jobs" "$PS6_START"

# ------------------------------------------------------------------
log_section "STEP 7 — Monitor Robocopy progress"
log "Checking every 2 minutes — expected 3-5 hours for ~2.3TB"

if [ "$DRY_RUN" = false ]; then
  DONE=false
  DEADLINE=$((SECONDS + ROBOCOPY_TIMEOUT))

  while [ $SECONDS -lt $DEADLINE ]; do
    sleep "$ROBOCOPY_CHECK_INTERVAL"
    log "--- Check $(date +%H:%M:%S) ---"

    ps_file PS7_MON <<'PSEOF'
$jobs = Get-Job -Name Robocopy* -ErrorAction SilentlyContinue
$jobs | ForEach-Object { Write-Output "Job $($_.Name): $($_.State)" }
foreach ($log in @('C:\robocopy-c.log','D:\robocopy-d.log','E:\robocopy-e.log')) {
  if (Test-Path $log) {
    Write-Output "--- $log ---"
    Get-Content $log | Select-Object -Last 3
  }
}
$running = ($jobs | Where-Object { $_.State -eq 'Running' } | Measure-Object).Count
if ($running -eq 0) { Write-Output 'ALL_DONE' } else { Write-Output "RUNNING: $running jobs active" }
PSEOF

    CMD_ID=$(send_ssm "$PS7_MON" 60 2>/dev/null || echo "")
    sleep 20

    OUTPUT=$(aws ssm get-command-invocation \
      --command-id "$CMD_ID" \
      --instance-id "$INSTANCE_ID" \
      --region "$REGION" \
      --query "StandardOutputContent" \
      --output text 2>/dev/null || echo "")

    log "$OUTPUT"

    if echo "$OUTPUT" | grep -q "ALL_DONE"; then
      log "All Robocopy jobs complete!"
      DONE=true
      break
    fi

    log "Still copying — next check in ${ROBOCOPY_CHECK_INTERVAL}s..."
  done

  if [ "$DONE" = false ]; then
    log "ERROR: Robocopy did not finish within $((ROBOCOPY_TIMEOUT/3600)) hours"
    exit 1
  fi
else
  log "[DRY RUN] Would monitor Robocopy jobs"
fi

# ------------------------------------------------------------------
log_section "STEP 8 — Verify Robocopy logs"
ps_file PS8 <<'PSEOF'
foreach ($log in @('C:\robocopy-c.log','D:\robocopy-d.log','E:\robocopy-e.log')) {
  if (Test-Path $log) {
    Write-Output "=== $log ==="
    Get-Content $log | Select-Object -Last 15
  } else {
    Write-Output "WARNING: $log missing!"
  }
}
PSEOF
run_ssm "Check robocopy logs" "$PS8" 120

# ------------------------------------------------------------------
log_section "STEP 9 — Swap drive letters"
ps_file PS9 <<'PSEOF'
$disks = Get-Disk | Where-Object { $_.Number -ge 3 }
$pC = $disks | Where-Object { $_.Size -lt 200GB }                          | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1
$pD = $disks | Where-Object { $_.Size -gt 1800GB -and $_.Size -lt 1900GB } | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1
$pE = $disks | Where-Object { $_.Size -gt 900GB  -and $_.Size -lt 1100GB } | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1
Write-Output "New drive letters before swap: C-new=$($pC.DriveLetter) D-new=$($pD.DriveLetter) E-new=$($pE.DriveLetter)"
Write-Output 'Removing old C: D: E: drive letters...'
Get-Partition -DriveLetter C -ErrorAction SilentlyContinue | Remove-PartitionAccessPath -AccessPath 'C:\' -ErrorAction SilentlyContinue
Get-Partition -DriveLetter D -ErrorAction SilentlyContinue | Remove-PartitionAccessPath -AccessPath 'D:\' -ErrorAction SilentlyContinue
Get-Partition -DriveLetter E -ErrorAction SilentlyContinue | Remove-PartitionAccessPath -AccessPath 'E:\' -ErrorAction SilentlyContinue
Write-Output 'Assigning C: D: E: to new volumes...'
$pC | Set-Partition -NewDriveLetter C
$pD | Set-Partition -NewDriveLetter D
$pE | Set-Partition -NewDriveLetter E
Write-Output 'Drive letters swapped'
Get-PSDrive -PSProvider FileSystem | Select-Object Name, @{N='SizeGB';E={$([math]::Round(($_.Used+$_.Free)/1GB,1))}}
PSEOF
run_ssm "Swap drive letters" "$PS9" 120

# ------------------------------------------------------------------
log_section "STEP 10 — Start SQL Server"
ps_file PS10 <<'PSEOF'
$svc = Get-Service 'MSSQL$CRMBOTESTDB1' -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -ne 'Running') {
  Start-Service 'MSSQL$CRMBOTESTDB1'
  Start-Sleep -Seconds 15
} else {
  Write-Output "SQL Server already running — skipping start"
}
$s = (Get-Service 'MSSQL$CRMBOTESTDB1').Status
Write-Output "SQL Server: $s"
PSEOF
run_ssm "Start SQL Server" "$PS10" 120

# ------------------------------------------------------------------
log_section "STEP 11 — Detach old volumes (idempotent)"
log "Rollback volume IDs — save these!"
log "  C: $OLD_VOL_C"
log "  D: $OLD_VOL_D"
log "  E: $OLD_VOL_E"
detach_volume "$OLD_VOL_C"
detach_volume "$OLD_VOL_D"
detach_volume "$OLD_VOL_E"

# ------------------------------------------------------------------
log_section "STEP 12 — Reboot instance"
if [ "$DRY_RUN" = false ]; then
  log "Rebooting to finalise drive letter changes..."
  aws ec2 reboot-instances --instance-ids "$INSTANCE_ID" --region "$REGION"
  sleep 60
  aws ec2 wait instance-running --instance-ids "$INSTANCE_ID" --region "$REGION"
  wait_ssm_online
  log "Instance back online ✅"
else
  log "[DRY RUN] Would reboot"
fi

# ------------------------------------------------------------------
log_section "STEP 13 — Final verification"
ps_file PS13 <<'PSEOF'
Write-Output '=== Drives ==='
Get-PSDrive -PSProvider FileSystem | Select-Object Name,
  @{N='SizeGB';E={$([math]::Round(($_.Used+$_.Free)/1GB,1))}},
  @{N='UsedGB';E={$([math]::Round($_.Used/1GB,1))}}
Write-Output '=== SQL Server ==='
Get-Service 'MSSQL$CRMBOTESTDB1' | Select-Object Name, Status
Write-Output '=== Disks ==='
Get-Disk | Select-Object Number, @{N='SizeGB';E={$([math]::Round($_.Size/1GB,1))}}, OperationalStatus
PSEOF
run_ssm "Final check" "$PS13" 120

# ------------------------------------------------------------------
push_log_to_s3

log_section "ALL DONE"
log ""
log "New volumes:"
log "  C: $NEW_VOL_C (${NEW_SIZE_C}GB)"
log "  D: $NEW_VOL_D (${NEW_SIZE_D}GB)"
log "  E: $NEW_VOL_E (${NEW_SIZE_E}GB)"
log ""
log "Old volumes (detached, NOT deleted — rollback available):"
log "  C: $OLD_VOL_C"
log "  D: $OLD_VOL_D"
log "  E: $OLD_VOL_E"
log ""
log "  Verify SQL Server and apps are working before deleting old volumes!"