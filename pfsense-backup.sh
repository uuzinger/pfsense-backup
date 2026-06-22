#!/usr/bin/env bash
#
# pfsense-backup.sh
#
# Pulls /cf/conf/config.xml from a pfSense firewall over SCP and keeps a
# Grandfather-Father-Son (GFS) rotation of backups:
#   - 7  daily
#   - 4  weekly
#   - 12 monthly
#
# Run this FROM a separate Linux/NAS backup server (not from pfSense itself),
# once per day, from cron. The script decides on its own each run whether
# today's pull should also be promoted to the weekly/monthly set.
#
# Requires: bash, ssh, scp, flock (most Linux distros have all of these
# already; on BSD-based systems install util-linux or drop the flock block).
#
# See the setup notes at the bottom of this file before first use.

set -euo pipefail

############################
# ---- CONFIGURATION ----- #
############################

# pfSense connection details
PFSENSE_HOST="pfsense.example.lan"      # hostname or IP of the firewall
PFSENSE_USER="backup"                   # dedicated limited user (see notes below)
SSH_KEY="$HOME/.ssh/pfsense_backup"     # private key, no passphrase (needed for unattended cron)
SSH_PORT=22

# Where backups are stored on THIS (backup) server
BACKUP_ROOT="/srv/backups/pfsense"

# Retention counts
DAILY_KEEP=7
WEEKLY_KEEP=4
MONTHLY_KEEP=12

# Which day promotes a backup to "weekly" (1=Mon .. 7=Sun, per `date +%u`)
WEEKLY_DAY=7

# Which day-of-month promotes a backup to "monthly"
MONTHLY_DAY=1

# Log file
LOG_FILE="/var/log/pfsense-backup.log"

############################
# ---- END CONFIG -------- #
############################

DAILY_DIR="${BACKUP_ROOT}/daily"
WEEKLY_DIR="${BACKUP_ROOT}/weekly"
MONTHLY_DIR="${BACKUP_ROOT}/monthly"
LOCK_FILE="${BACKUP_ROOT}/.backup.lock"

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $*"
    exit 1
}

# Keep only the N newest config-*.xml files in a directory, oldest deleted first.
prune_dir() {
    local dir="$1"
    local keep="$2"
    local files=()

    while IFS= read -r f; do
        files+=("$f")
    done < <(ls -1t "${dir}"/config-*.xml 2>/dev/null || true)

    local count=${#files[@]}
    if (( count > keep )); then
        local i
        for (( i=keep; i<count; i++ )); do
            log "Pruning old backup: ${files[$i]}"
            rm -f -- "${files[$i]}"
        done
    fi
}

main() {
    mkdir -p "$DAILY_DIR" "$WEEKLY_DIR" "$MONTHLY_DIR"
    touch "$LOG_FILE"

    local timestamp day_of_week day_of_month tmpfile filename

    timestamp=$(date +%Y%m%d-%H%M%S)
    day_of_week=$(date +%u)    # 1=Mon ... 7=Sun
    day_of_month=$(date +%d)   # 01..31

    tmpfile=$(mktemp "${BACKUP_ROOT}/.config.XXXXXX.xml")
    trap '[[ -n "${tmpfile:-}" ]] && rm -f "$tmpfile"' EXIT

    log "Starting backup pull from ${PFSENSE_USER}@${PFSENSE_HOST}"

    if ! scp -P "$SSH_PORT" -i "$SSH_KEY" \
            -o BatchMode=yes \
            -o ConnectTimeout=10 \
            -o StrictHostKeyChecking=accept-new \
            "${PFSENSE_USER}@${PFSENSE_HOST}:/cf/conf/config.xml" \
            "$tmpfile" 2>>"$LOG_FILE"; then
        fail "scp failed - check connectivity, the SSH key, and that SSH is enabled on pfSense"
    fi

    # Sanity-check before trusting the download
    if [[ ! -s "$tmpfile" ]]; then
        fail "Downloaded config file is empty"
    fi
    if ! grep -q "<pfsense" "$tmpfile"; then
        fail "Downloaded file doesn't look like a pfSense config (missing <pfsense> tag)"
    fi

    filename="config-${PFSENSE_HOST}-${timestamp}.xml"

    cp "$tmpfile" "${DAILY_DIR}/${filename}"
    log "Saved daily backup: ${DAILY_DIR}/${filename}"

    if (( 10#$day_of_week == WEEKLY_DAY )); then
        cp "$tmpfile" "${WEEKLY_DIR}/${filename}"
        log "Saved weekly backup: ${WEEKLY_DIR}/${filename}"
    fi

    if (( 10#$day_of_month == MONTHLY_DAY )); then
        cp "$tmpfile" "${MONTHLY_DIR}/${filename}"
        log "Saved monthly backup: ${MONTHLY_DIR}/${filename}"
    fi

    prune_dir "$DAILY_DIR" "$DAILY_KEEP"
    prune_dir "$WEEKLY_DIR" "$WEEKLY_KEEP"
    prune_dir "$MONTHLY_DIR" "$MONTHLY_KEEP"

    log "Backup complete."
}

mkdir -p "$BACKUP_ROOT"

# Prevent overlapping runs if a previous one is still going
exec 9>"$LOCK_FILE"
if command -v flock >/dev/null 2>&1; then
    flock -n 9 || { echo "Another backup run is already in progress, exiting." >&2; exit 1; }
fi

main

############################
# ---- SETUP NOTES ------- #
############################
#
# 1) On THIS backup server, generate a dedicated, passphrase-less SSH key
#    (needed so cron can use it unattended; restrict it to this one purpose):
#
#       ssh-keygen -t ed25519 -f ~/.ssh/pfsense_backup -N ""
#
# 2) On pfSense:
#    a. System > Advanced > Admin Access > Secure Shell: enable Secure Shell.
#    b. System > User Manager > Add user. Create a DEDICATED limited account
#       (e.g. "backup") rather than reusing the admin account, and assign it
#       only the "User - System: Copy files (scp)" privilege. Paste the
#       contents of ~/.ssh/pfsense_backup.pub into that user's
#       "Authorized keys" field.
#    c. Save.
#
# 3) Test manually from the backup server before relying on cron:
#
#       scp -i ~/.ssh/pfsense_backup backup@pfsense.example.lan:/cf/conf/config.xml /tmp/test.xml
#
#    It should download with no password prompt. If it hangs or fails,
#    double check SSH is enabled and the firewall allows the connection.
#
# 4) Edit the CONFIGURATION block above (host, user, key path, backup root).
#
# 5) chmod +x pfsense-backup.sh, and lock down the backup directory since
#    config.xml contains sensitive data (password hashes, PSKs, RADIUS
#    secrets, etc.):
#
#       mkdir -p /srv/backups/pfsense && chmod 700 /srv/backups/pfsense
#
# 6) Add ONE daily cron entry (the script handles weekly/monthly internally):
#
#       crontab -e
#       0 1 * * * /path/to/pfsense-backup.sh
#
#    Optionally set MAILTO=you@example.com at the top of your crontab so cron
#    emails you automatically if the script exits non-zero.
