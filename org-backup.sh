#!/bin/bash
# org-backup.sh — Google Drive backup for one organization (rclone, read-only)
#
# An example script, generalized from a working setup used by several
# small nonprofits. It copies each of the organization's Shared Drives
# from Google Drive to a local backup folder on an external drive.
# Only new/changed files are transferred. Files that would be
# overwritten are preserved first in a dated versions folder
# (_versions/<Drive>/<date>/), so a bad run — including one that copies
# ransomware-encrypted files from Drive — does not destroy the previous
# good copies.
#
# This script NEVER deletes anything, on either side.
#
# Before using it, fill in the four things marked EDIT below:
#   1. CONFIG  — path to this organization's encrypted rclone config
#   2. BASE    — the backup folder on your external drive
#   3. REMOTE  — the name of the base remote inside that config
#   4. DRIVES  — the Shared Drives: "folder name|drive id", smallest
#                first, largest last. Get the IDs from:
#                rclone --config <config> backend drives <remote>:
#
# Usage:
#   ./org-backup.sh                back up all drives
#   ./org-backup.sh "Board"        back up one drive only
#   ./org-backup.sh --dry-run      report what WOULD change, copy nothing
#   ./org-backup.sh --dry-run "Board"
#   ./org-backup.sh --skip "Archive"   back up all drives except one
#
# Requirements (see the companion runbook):
#   - The external drive mounted (the backup folder must exist)
#   - rclone installed (on a Mac: brew install rclone)
#   - An encrypted rclone config for THIS organization, whose remote
#     signs in with read-only (drive.readonly) scope
#   - Its passphrase, kept in your password manager — the password
#     manager entry is the succession kit: passphrase, credentials,
#     and an attached copy of the config file itself.
#
# The passphrase is asked for once (typed invisibly) and held only in
# this Terminal window's memory. It is cleared when the script ends.
#
# Note for Mac users: copying this script onto a Mac drops its
# executable bit. Run `chmod +x org-backup.sh` once, or invoke it
# with `bash org-backup.sh`.

set -u

# EDIT 1: this organization's encrypted rclone config.
CONFIG="$HOME/.config/rclone/tenants/example-org.conf"
# EDIT 2: the backup folder on the external drive.
BASE="/Volumes/BackupDrive/ExampleOrg_Google_Drive_Backup"
# EDIT 3: the base remote's name inside that config. Name it after the
# organization — never "drive".
REMOTE="exampleorg"

RCLONE="$(command -v rclone || echo /opt/homebrew/bin/rclone)"
TODAY="$(date +%F)"
STAMP="$(date +%F-%H%M%S)"

# EDIT 4: the Shared Drives: "folder name|drive id", smallest first,
# largest last.
DRIVES=(
  "General|REPLACE_WITH_DRIVE_ID_1"
  "Board|REPLACE_WITH_DRIVE_ID_2"
  "Archive|REPLACE_WITH_DRIVE_ID_3"
)

# --- Parse arguments ---------------------------------------------------
DRY=""
ONLY=""
SKIP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY="--dry-run" ;;
    --skip) shift; SKIP="${1:-}" ;;
    *) ONLY="$1" ;;
  esac
  shift
done

# --- Pre-flight checks ---------------------------------------------------
if [ ! -d "$BASE" ]; then
  echo "STOP: Backup folder not found: $BASE"
  echo "Is the backup drive plugged in and mounted?"
  exit 1
fi
if [ ! -f "$CONFIG" ]; then
  echo "STOP: rclone config not found: $CONFIG"
  echo "See the runbook, 'If something breaks'."
  exit 1
fi
if [ ! -x "$RCLONE" ]; then
  echo "STOP: rclone not found. Reinstall with: brew install rclone"
  exit 1
fi

# --- Passphrase (once, invisible, memory only) ---------------------------
cleanup() { unset RCLONE_CONFIG_PASS; }
trap cleanup EXIT
if [ -z "${RCLONE_CONFIG_PASS:-}" ]; then
  printf "Config passphrase (from your password manager, typing is invisible): "
  read -s RCLONE_CONFIG_PASS
  echo
  export RCLONE_CONFIG_PASS
fi

# --- Logging --------------------------------------------------------------
mkdir -p "$BASE/_logs"
LOG="$BASE/_logs/backup-$STAMP.log"
echo "Backup — $STAMP ${DRY:+(DRY RUN — nothing will be copied)}" | tee "$LOG"

FAILED=""
DONE_LIST=""

run_drive() {
  name="$1"; id="$2"
  dest="$BASE/$name"
  versions="$BASE/_versions/$name/$TODAY"
  echo "" | tee -a "$LOG"
  echo "=== $name ===" | tee -a "$LOG"
  # Per-drive exclusions, if this organization has any, go on both
  # rclone commands below, e.g.  --exclude "/OldWebsiteBackup/**"
  if [ -n "$DRY" ]; then
    "$RCLONE" --config "$CONFIG" copy "$REMOTE:" "$dest" \
      --drive-team-drive "$id" -v --dry-run 2>&1 | tee -a "$LOG"
  else
    "$RCLONE" --config "$CONFIG" copy "$REMOTE:" "$dest" \
      --drive-team-drive "$id" -v --backup-dir "$versions" 2>&1 | tee -a "$LOG"
  fi
  rc=${PIPESTATUS[0]}
  if [ "$rc" -eq 0 ]; then
    DONE_LIST="$DONE_LIST $name;"
  else
    FAILED="$FAILED $name;"
    echo "!! $name FAILED (rclone exit $rc) — other drives continue." | tee -a "$LOG"
  fi
}

for entry in "${DRIVES[@]}"; do
  name="${entry%%|*}"; id="${entry##*|}"
  if [ -n "$ONLY" ] && [ "$ONLY" != "$name" ]; then
    continue
  fi
   if [ -n "$SKIP" ] && [ "$SKIP" = "$name" ]; then
    echo "Skipping $name (--skip)" | tee -a "$LOG"
    continue
  fi
  run_drive "$name" "$id"
done

if [ -n "$ONLY" ] && [ -z "$DONE_LIST" ] && [ -z "$FAILED" ]; then
  echo "No drive named \"$ONLY\". Check the spelling against the drive list."
  exit 1
fi

echo "" | tee -a "$LOG"
echo "================ SUMMARY ================" | tee -a "$LOG"
echo "Completed:$DONE_LIST" | tee -a "$LOG"
if [ -n "$FAILED" ]; then
  echo "FAILED:$FAILED" | tee -a "$LOG"
  echo "Re-run just the failed drive: ./org-backup.sh \"<drive name>\"" | tee -a "$LOG"
else
  echo "All drives completed." | tee -a "$LOG"
fi
echo "Log: $LOG" | tee -a "$LOG"

# --- Free-space report ---------------------------------------------------
# Appends this run's free space to a running history and reports the
# rate of use. Full real runs only: a dry run copies nothing (it would
# fake a zero-use sample) and a single-drive run is not comparable to
# a full run. The history file lives with the logs, so the trend is
# visible to whoever runs the backup next. When space eventually runs
# low, prune _versions by hand — whole date folders, oldest first,
# always sparing the newest few. The script itself never deletes.
if [ -z "$DRY" ] && [ -z "$ONLY" ] && [ -z "${SKIP:-}" ]; then
  HIST="$BASE/_logs/free-space-history.tsv"
  now_kb="$(df -k "$BASE" | tail -n 1 | awk '{print $4}')"
  if [ -n "$now_kb" ]; then
    printf '%s\t%s\n' "$(date '+%F %T')" "$now_kb" >> "$HIST"
    awk -F'\t' '
      { free[NR] = $2; when[NR] = $1; n = NR }
      END {
        gib = 1048576
        printf "Free space on the backup drive: %.1f GiB\n", free[n] / gib
        if (n >= 2) {
          d = (free[n-1] - free[n]) / gib
          if (d >= 0) printf "Used since the last run (%s): %.2f GiB\n", when[n-1], d
          else printf "Free space grew by %.2f GiB since the last run (%s) - pruning?\n", -d, when[n-1]
          k = (n - 1 < 5) ? n - 1 : 5
          avg = (free[n-k] - free[n]) / k / gib
          if (avg > 0) printf "Average over the last %d runs: %.2f GiB used per run\n", k, avg
        } else {
          print "First recorded run - no usage rate yet."
        }
      }' "$HIST" | tee -a "$LOG"
  fi
fi

# --- macOS sidecar check -------------------------------------------------
# Finder and other Mac apps scatter sidecar files through any folder
# they touch on a drive that is not Mac-formatted (exFAT, say):
# .DS_Store files, and a ._ twin for each file whose extended
# attributes have nowhere else to live. rclone never creates them and
# they are harmless, but they are not backup content, and they make
# verification comparisons noisy — when comparing the backup against
# Drive by hand, leave them out:
#   rclone check ... --exclude "._*" --exclude ".DS_Store"
# This check only counts and reports. Like everything else in this
# script, it never deletes; if the count bothers you, removing
# sidecars by hand is safe — macOS recreates the ones it still wants.
# To clear them yourself, run:
#   find /path/to/your/backup-folder \( -name '._*' -o -name '.DS_Store' \) -type f -delete
if [ -z "$DRY" ]; then
  CRUFT="$(find "$BASE" \( -name '._*' -o -name '.DS_Store' \) -type f 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${CRUFT:-0}" -gt 0 ]; then
    echo "macOS sidecar files (.DS_Store / ._) under the backup folder: $CRUFT — Finder artifacts, not backup content; harmless." | tee -a "$LOG"
  fi
fi

echo "You can now eject the backup drive."

[ -z "$FAILED" ]
