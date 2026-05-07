#!/usr/bin/env bash
# =============================================================================
# ops-toolkit.sh — Linux Server + GitHub + Nginx + MkDocs Operations Toolkit
# =============================================================================
# Systems included:
#   - Audit    : system info, security checks, package audits
#   - Deploy   : git pull, MkDocs build, Nginx reload
#   - Backup   : files, configs, optional database dumps
#   - Monitor  : CPU, memory, disk, Nginx, key processes
#   - Logs     : Nginx access/error, system journal, MkDocs build log
#   - Menu     : interactive TUI that ties all systems together
#
# Usage:
#   chmod +x ops-toolkit.sh
#   ./ops-toolkit.sh [--audit|--deploy|--backup|--monitor|--logs|--menu]
#
# Running without arguments opens the interactive menu.
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# ──────────────────────────────  CONFIGURATION  ────────────────────────────
# ---------------------------------------------------------------------------

# ── Paths ───────────────────────────────────────────────────────────────────
SITE_ROOT="${SITE_ROOT:-/var/www/mkdocs}"          # Nginx document root
MKDOCS_PROJECT="${MKDOCS_PROJECT:-/opt/docs}"      # MkDocs project (git repo)
NGINX_CONF="${NGINX_CONF:-/etc/nginx/nginx.conf}"
NGINX_SITES="${NGINX_SITES:-/etc/nginx/sites-enabled}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/ops-toolkit}"
LOG_DIR="${LOG_DIR:-/var/log/ops-toolkit}"
NGINX_ACCESS_LOG="${NGINX_ACCESS_LOG:-/var/log/nginx/access.log}"
NGINX_ERROR_LOG="${NGINX_ERROR_LOG:-/var/log/nginx/error.log}"
MKDOCS_BUILD_LOG="${MKDOCS_BUILD_LOG:-${LOG_DIR}/mkdocs-build.log}"

# ── Git / Deploy ────────────────────────────────────────────────────────────
GIT_BRANCH="${GIT_BRANCH:-master}"
GIT_REMOTE="${GIT_REMOTE:-origin}"

# ── MkDocs ──────────────────────────────────────────────────────────────────
MKDOCS_BIN="${MKDOCS_BIN:-mkdocs}"
MKDOCS_VENV="${MKDOCS_VENV:-}"   # optional: path to venv containing mkdocs

# ── Backup ──────────────────────────────────────────────────────────────────
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-30}"
BACKUP_COMPRESS="${BACKUP_COMPRESS:-true}"          # true|false
# Space-separated list of extra directories to include in file backup
EXTRA_BACKUP_PATHS="${EXTRA_BACKUP_PATHS:-}"
# Optional MySQL/PostgreSQL dump (leave empty to skip)
DB_TYPE="${DB_TYPE:-}"           # mysql | postgres | ""
DB_NAME="${DB_NAME:-}"
DB_USER="${DB_USER:-}"
DB_HOST="${DB_HOST:-127.0.0.1}"

# ── Monitoring thresholds ───────────────────────────────────────────────────
CPU_WARN_PCT="${CPU_WARN_PCT:-80}"
MEM_WARN_PCT="${MEM_WARN_PCT:-85}"
DISK_WARN_PCT="${DISK_WARN_PCT:-90}"

# ── Notifications (optional) ────────────────────────────────────────────────
# Set ALERT_EMAIL to send e-mail alerts when thresholds are breached.
ALERT_EMAIL="${ALERT_EMAIL:-}"
# Set SLACK_WEBHOOK_URL to post Slack notifications.
SLACK_WEBHOOK_URL="${SLACK_WEBHOOK_URL:-}"

# ---------------------------------------------------------------------------
# ──────────────────────────────  HELPERS  ──────────────────────────────────
# ---------------------------------------------------------------------------

# Colours
RED='\033[0;31m';  YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m';      RESET='\033[0m'

_ts()    { date '+%Y-%m-%d %H:%M:%S'; }
_log()   { echo -e "[$(_ts)] $*"; }
_info()  { echo -e "${CYAN}[INFO]${RESET}  $*"; }
_ok()    { echo -e "${GREEN}[OK]${RESET}    $*"; }
_warn()  { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
_error() { echo -e "${RED}[ERROR]${RESET} $*" >&2; }
_die()   { _error "$*"; exit 1; }

_hr() { printf '%0.s─' {1..70}; echo; }

_require() {
    local cmd="$1"
    command -v "$cmd" &>/dev/null || _die "Required command not found: $cmd"
}

_mkdir() { mkdir -p "$1"; }

_confirm() {
    local msg="${1:-Are you sure?}"
    echo -en "${YELLOW}${msg} [y/N] ${RESET}"
    read -r ans
    [[ "${ans,,}" =~ ^(y|yes)$ ]]
}

_notify() {
    local subject="$1" body="$2"
    [[ -n "$ALERT_EMAIL" ]] && echo "$body" | mail -s "$subject" "$ALERT_EMAIL" 2>/dev/null || true
    if [[ -n "$SLACK_WEBHOOK_URL" ]]; then
        local payload
        # Safely escape subject and body for JSON using printf %s with sed
        local subj_escaped body_escaped
        subj_escaped=$(printf '%s' "$subject" | sed 's/\\/\\\\/g; s/"/\\"/g; s/$/\\n/' | tr -d '\n' | sed 's/\\n$//')
        body_escaped=$(printf '%s' "$body"    | sed 's/\\/\\\\/g; s/"/\\"/g; s/$/\\n/' | tr -d '\n' | sed 's/\\n$//')
        payload="{\"text\":\"*${subj_escaped}*\\n${body_escaped}\"}"
        curl -s -X POST -H 'Content-type: application/json' \
            --data "$payload" "$SLACK_WEBHOOK_URL" &>/dev/null || true
    fi
}

# Activate venv if configured
_activate_venv() {
    if [[ -n "$MKDOCS_VENV" && -f "${MKDOCS_VENV}/bin/activate" ]]; then
        # shellcheck source=/dev/null
        source "${MKDOCS_VENV}/bin/activate"
    fi
}

# ---------------------------------------------------------------------------
# ═══════════════════════════  1. AUDIT SYSTEM  ═════════════════════════════
# ---------------------------------------------------------------------------

run_audit() {
    _hr; echo -e "${BOLD}${CYAN}  SYSTEM AUDIT${RESET}"; _hr

    # ── 1.1 System information ──────────────────────────────────────────────
    echo -e "\n${BOLD}▶ System Information${RESET}"
    echo    "  Hostname  : $(hostname -f 2>/dev/null || hostname)"
    echo    "  OS        : $(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME" || uname -o)"
    echo    "  Kernel    : $(uname -r)"
    echo    "  Arch      : $(uname -m)"
    echo    "  Uptime    : $(uptime -p 2>/dev/null || uptime)"
    echo    "  Date/Time : $(_ts) $(date +%Z)"
    echo    "  Load avg  : $(awk '{print $1,$2,$3}' /proc/loadavg)"

    # ── 1.2 Users & logins ──────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Logged-in Users${RESET}"
    who || true
    echo -e "\n${BOLD}▶ Last 5 Logins${RESET}"
    last -n 5 2>/dev/null | head -6 || true
    echo -e "\n${BOLD}▶ Failed SSH Logins (last 20)${RESET}"
    if [[ -r /var/log/auth.log ]]; then
        grep -i 'failed password\|invalid user' /var/log/auth.log 2>/dev/null | tail -20 || true
    elif command -v journalctl &>/dev/null; then
        journalctl -u sshd --no-pager -n 20 2>/dev/null | grep -i 'failed\|invalid' || true
    fi

    # ── 1.3 Open ports ──────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Listening Ports${RESET}"
    if command -v ss &>/dev/null; then
        ss -tlnp 2>/dev/null | grep LISTEN || true
    else
        netstat -tlnp 2>/dev/null | grep LISTEN || true
    fi

    # ── 1.4 Firewall status ─────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Firewall Status${RESET}"
    if command -v ufw &>/dev/null; then
        ufw status 2>/dev/null || true
    elif command -v firewall-cmd &>/dev/null; then
        firewall-cmd --state 2>/dev/null || true
    else
        echo "  No supported firewall detected (ufw / firewalld)"
    fi

    # ── 1.5 SSHD hardening checks ───────────────────────────────────────────
    echo -e "\n${BOLD}▶ SSH Hardening Checks${RESET}"
    local sshd_cfg="/etc/ssh/sshd_config"
    if [[ -r "$sshd_cfg" ]]; then
        local checks=(
            "PermitRootLogin:no"
            "PasswordAuthentication:no"
            "X11Forwarding:no"
            "Protocol:2"
        )
        for chk in "${checks[@]}"; do
            local key="${chk%%:*}" expected="${chk##*:}"
            local val
            val=$(grep -iE "^${key}\s" "$sshd_cfg" 2>/dev/null | awk '{print tolower($2)}' | tail -1)
            if [[ "$val" == "$expected" ]]; then
                _ok  "  ${key}: ${val}"
            elif [[ -z "$val" ]]; then
                _warn "  ${key}: not explicitly set (default may apply)"
            else
                _warn "  ${key}: ${val} (expected: ${expected})"
            fi
        done
    else
        _warn "  Cannot read ${sshd_cfg}"
    fi

    # ── 1.6 World-writable files ────────────────────────────────────────────
    echo -e "\n${BOLD}▶ World-Writable Files in /etc and /usr (first 20)${RESET}"
    find /etc /usr -maxdepth 4 -type f -perm -o+w 2>/dev/null | head -20 || true

    # ── 1.7 SUID/SGID binaries (non-standard) ──────────────────────────────
    echo -e "\n${BOLD}▶ SUID Binaries (first 20)${RESET}"
    find /usr /bin /sbin -type f \( -perm -4000 -o -perm -2000 \) 2>/dev/null | head -20 || true

    # ── 1.8 Package audit ───────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Package Security Updates Available${RESET}"
    if command -v apt-get &>/dev/null; then
        apt-get -s upgrade 2>/dev/null | grep -E '^Inst' | grep -i secur | head -20 || \
            echo "  (run: apt-get update first for accurate results)"
    elif command -v yum &>/dev/null; then
        yum check-update --security 2>/dev/null | head -20 || true
    elif command -v dnf &>/dev/null; then
        dnf check-update --security 2>/dev/null | head -20 || true
    else
        echo "  Unsupported package manager"
    fi

    # ── 1.9 Nginx config test ───────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Nginx Configuration Test${RESET}"
    if command -v nginx &>/dev/null; then
        nginx -t 2>&1 && _ok "  Nginx config OK" || _warn "  Nginx config has errors"
    else
        echo "  Nginx not found"
    fi

    # ── 1.10 Git repo status ────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Git Repository Status (${MKDOCS_PROJECT})${RESET}"
    if [[ -d "${MKDOCS_PROJECT}/.git" ]]; then
        git -C "$MKDOCS_PROJECT" remote -v 2>/dev/null | head -4 || true
        git -C "$MKDOCS_PROJECT" log --oneline -5 2>/dev/null || true
        git -C "$MKDOCS_PROJECT" status --short 2>/dev/null || true
    else
        _warn "  ${MKDOCS_PROJECT} is not a git repository"
    fi

    _hr
    _ok "Audit complete."
}

# ---------------------------------------------------------------------------
# ═══════════════════════════  2. DEPLOY SYSTEM  ════════════════════════════
# ---------------------------------------------------------------------------

run_deploy() {
    _hr; echo -e "${BOLD}${CYAN}  DEPLOY${RESET}"; _hr

    _mkdir "$LOG_DIR"

    # ── 2.1 Pull latest code ────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Step 1/4 — Git Pull${RESET}"
    if [[ ! -d "${MKDOCS_PROJECT}/.git" ]]; then
        _die "Not a git repository: ${MKDOCS_PROJECT}"
    fi
    _info "Fetching ${GIT_REMOTE}/${GIT_BRANCH} …"
    git -C "$MKDOCS_PROJECT" fetch "$GIT_REMOTE" 2>&1
    local local_sha remote_sha
    local_sha=$(git -C "$MKDOCS_PROJECT" rev-parse HEAD)
    remote_sha=$(git -C "$MKDOCS_PROJECT" rev-parse "${GIT_REMOTE}/${GIT_BRANCH}")
    if [[ "$local_sha" == "$remote_sha" ]]; then
        _ok  "Already up to date (${local_sha:0:8})"
    else
        _info "Updating ${local_sha:0:8} → ${remote_sha:0:8}"
        git -C "$MKDOCS_PROJECT" pull "$GIT_REMOTE" "$GIT_BRANCH" 2>&1
        _ok  "Pull complete"
    fi

    # ── 2.2 Build MkDocs ────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Step 2/4 — Build MkDocs${RESET}"
    _activate_venv
    _require "$MKDOCS_BIN"
    _info "Building site …"
    _mkdir "$LOG_DIR"
    if "$MKDOCS_BIN" build \
            --config-file "${MKDOCS_PROJECT}/mkdocs.yml" \
            --site-dir    "${MKDOCS_PROJECT}/site" \
            2>&1 | tee "$MKDOCS_BUILD_LOG"; then
        _ok "Build successful → ${MKDOCS_PROJECT}/site"
    else
        _notify "Deploy Failed" "MkDocs build failed on $(hostname). Check ${MKDOCS_BUILD_LOG}"
        _die "MkDocs build failed. See ${MKDOCS_BUILD_LOG}"
    fi

    # ── 2.3 Sync to web root ────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Step 3/4 — Sync to Web Root${RESET}"
    _require rsync
    _mkdir "$SITE_ROOT"
    _info "Syncing ${MKDOCS_PROJECT}/site/ → ${SITE_ROOT}/ …"
    rsync -a --delete "${MKDOCS_PROJECT}/site/" "${SITE_ROOT}/" 2>&1
    _ok "Sync complete"

    # ── 2.4 Reload Nginx ────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Step 4/4 — Reload Nginx${RESET}"
    if command -v nginx &>/dev/null; then
        if nginx -t 2>&1; then
            if command -v systemctl &>/dev/null; then
                systemctl reload nginx 2>&1 && _ok "Nginx reloaded"
            else
                service nginx reload 2>&1 && _ok "Nginx reloaded"
            fi
        else
            _warn "Nginx config test failed — skipping reload"
        fi
    else
        _warn "Nginx not found — skipping reload"
    fi

    local deploy_ts
    deploy_ts=$(_ts)
    _notify "Deploy Successful" "Deployment completed at ${deploy_ts} on $(hostname)."
    _hr
    _ok "Deploy complete at ${deploy_ts}"
}

# ---------------------------------------------------------------------------
# ═══════════════════════════  3. BACKUP SYSTEM  ════════════════════════════
# ---------------------------------------------------------------------------

run_backup() {
    _hr; echo -e "${BOLD}${CYAN}  BACKUP${RESET}"; _hr
    _mkdir "$BACKUP_DIR" "$LOG_DIR"

    local stamp
    stamp=$(date '+%Y%m%d_%H%M%S')
    local backup_name="backup_${stamp}"
    local backup_path="${BACKUP_DIR}/${backup_name}"
    _mkdir "$backup_path"

    local errors=0

    # ── 3.1 MkDocs project ──────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Backing up MkDocs project (${MKDOCS_PROJECT})${RESET}"
    if [[ -d "$MKDOCS_PROJECT" ]]; then
        tar -czf "${backup_path}/mkdocs_project.tar.gz" \
            -C "$(dirname "$MKDOCS_PROJECT")" \
            "$(basename "$MKDOCS_PROJECT")" 2>&1 \
            && _ok "  MkDocs project archived" \
            || { _warn "  MkDocs project archive failed"; (( errors++ )); }
    else
        _warn "  ${MKDOCS_PROJECT} not found — skipped"
    fi

    # ── 3.2 Web root ────────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Backing up web root (${SITE_ROOT})${RESET}"
    if [[ -d "$SITE_ROOT" ]]; then
        tar -czf "${backup_path}/site_root.tar.gz" \
            -C "$(dirname "$SITE_ROOT")" \
            "$(basename "$SITE_ROOT")" 2>&1 \
            && _ok "  Web root archived" \
            || { _warn "  Web root archive failed"; (( errors++ )); }
    else
        _warn "  ${SITE_ROOT} not found — skipped"
    fi

    # ── 3.3 Nginx config ────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Backing up Nginx config${RESET}"
    local nginx_dirs=()
    if [[ -d /etc/nginx ]]; then
        nginx_dirs=( /etc/nginx )  # prefer whole directory
    else
        [[ -f "$NGINX_CONF"   ]] && nginx_dirs+=( "$NGINX_CONF" )
        [[ -d "$NGINX_SITES"  ]] && nginx_dirs+=( "$NGINX_SITES" )
    fi
    if [[ ${#nginx_dirs[@]} -gt 0 ]]; then
        tar -czf "${backup_path}/nginx_config.tar.gz" \
            "${nginx_dirs[@]}" 2>&1 \
            && _ok "  Nginx config archived" \
            || { _warn "  Nginx config archive failed"; (( errors++ )); }
    else
        _warn "  Nginx config not found — skipped"
    fi

    # ── 3.4 Extra paths ─────────────────────────────────────────────────────
    if [[ -n "$EXTRA_BACKUP_PATHS" ]]; then
        echo -e "\n${BOLD}▶ Backing up extra paths${RESET}"
        read -ra extra_arr <<< "$EXTRA_BACKUP_PATHS"
        local extra_tar="${backup_path}/extra_paths.tar.gz"
        tar -czf "$extra_tar" "${extra_arr[@]}" 2>&1 \
            && _ok "  Extra paths archived" \
            || { _warn "  Extra paths archive failed"; (( errors++ )); }
    fi

    # ── 3.5 Database dump ───────────────────────────────────────────────────
    if [[ -n "$DB_TYPE" && -n "$DB_NAME" ]]; then
        echo -e "\n${BOLD}▶ Database Dump (${DB_TYPE}:${DB_NAME})${RESET}"
        local db_file="${backup_path}/db_${DB_NAME}_${stamp}.sql"
        case "$DB_TYPE" in
            mysql)
                _require mysqldump
                mysqldump -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" > "$db_file" 2>&1 \
                    && gzip "$db_file" \
                    && _ok  "  MySQL dump: ${db_file}.gz" \
                    || { _warn "  MySQL dump failed"; (( errors++ )); }
                ;;
            postgres)
                _require pg_dump
                PGPASSWORD="${PGPASSWORD:-}" \
                pg_dump -h "$DB_HOST" -U "$DB_USER" "$DB_NAME" > "$db_file" 2>&1 \
                    && gzip "$db_file" \
                    && _ok  "  PostgreSQL dump: ${db_file}.gz" \
                    || { _warn "  PostgreSQL dump failed"; (( errors++ )); }
                ;;
            *)
                _warn "  Unknown DB_TYPE '${DB_TYPE}' — skipped"
                ;;
        esac
    fi

    # ── 3.6 Create manifest ─────────────────────────────────────────────────
    {
        echo "Backup created   : $(_ts)"
        echo "Hostname         : $(hostname)"
        echo "Backup directory : ${backup_path}"
        echo ""
        echo "Contents:"
        ls -lh "$backup_path"
        echo ""
        echo "Disk usage:"
        du -sh "$backup_path"
    } > "${backup_path}/MANIFEST.txt"
    _ok "Manifest written: ${backup_path}/MANIFEST.txt"

    # ── 3.7 Retention cleanup ───────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Retention Cleanup (keep ${BACKUP_RETENTION_DAYS} days)${RESET}"
    local removed
    removed=$(find "$BACKUP_DIR" -maxdepth 1 -type d -name 'backup_*' \
        -mtime "+${BACKUP_RETENTION_DAYS}" -print 2>/dev/null | wc -l)
    find "$BACKUP_DIR" -maxdepth 1 -type d -name 'backup_*' \
        -mtime "+${BACKUP_RETENTION_DAYS}" -exec rm -rf {} + 2>/dev/null || true
    _info "Removed ${removed} old backup(s)"

    _hr
    if [[ $errors -eq 0 ]]; then
        _ok "Backup complete → ${backup_path}"
        _notify "Backup Complete" "Backup ${backup_name} created on $(hostname) with 0 errors."
    else
        _warn "Backup finished with ${errors} error(s) → ${backup_path}"
        _notify "Backup Warning" "Backup ${backup_name} on $(hostname) finished with ${errors} error(s)."
    fi
}

# ---------------------------------------------------------------------------
# ═══════════════════════════  4. MONITORING  ═══════════════════════════════
# ---------------------------------------------------------------------------

run_monitor() {
    _hr; echo -e "${BOLD}${CYAN}  MONITORING${RESET}"; _hr
    local alerts=()

    # ── 4.1 CPU usage ───────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ CPU Usage${RESET}"
    local cpu_idle cpu_used
    cpu_idle=$(top -bn1 2>/dev/null | grep 'Cpu(s)' | awk '{print $8}' | grep -oP '[0-9.]+' || echo 0)
    # Handle different top output formats
    if [[ -z "$cpu_idle" ]] || ! [[ "$cpu_idle" =~ ^[0-9.]+$ ]]; then
        cpu_idle=$(top -bn1 2>/dev/null | grep '%Cpu' | awk '{print $8}' | grep -oP '[0-9.]+' || echo 0)
    fi
    if [[ "$cpu_idle" =~ ^[0-9.]+$ ]]; then
        cpu_used=$(awk "BEGIN {printf \"%.1f\", 100 - ${cpu_idle}}")
        echo "  Usage: ${cpu_used}% (idle: ${cpu_idle}%)"
        if awk "BEGIN {exit !(${cpu_used} >= ${CPU_WARN_PCT})}"; then
            _warn "  CPU usage ${cpu_used}% ≥ threshold ${CPU_WARN_PCT}%"
            alerts+=("CPU usage: ${cpu_used}%")
        else
            _ok "  CPU usage ${cpu_used}% < threshold ${CPU_WARN_PCT}%"
        fi
    else
        _warn "  Could not determine CPU usage"
    fi

    # ── 4.2 Memory usage ────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Memory Usage${RESET}"
    local mem_total mem_used mem_pct
    read -r mem_total mem_used _ < <(free -m | awk '/^Mem:/ {print $2, $3, $4}')
    if [[ -n "$mem_total" && "$mem_total" -gt 0 ]]; then
        mem_pct=$(awk "BEGIN {printf \"%.1f\", (${mem_used}/${mem_total})*100}")
        echo "  Used: ${mem_used} MiB / ${mem_total} MiB (${mem_pct}%)"
        if awk "BEGIN {exit !(${mem_pct} >= ${MEM_WARN_PCT})}"; then
            _warn "  Memory ${mem_pct}% ≥ threshold ${MEM_WARN_PCT}%"
            alerts+=("Memory usage: ${mem_pct}%")
        else
            _ok "  Memory ${mem_pct}% < threshold ${MEM_WARN_PCT}%"
        fi
    else
        _warn "  Could not determine memory usage"
    fi

    # ── 4.3 Disk usage ──────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Disk Usage${RESET}"
    while IFS= read -r line; do
        local used_pct mount
        used_pct=$(echo "$line" | awk '{print $5}' | tr -d '%')
        mount=$(echo "$line" | awk '{print $6}')
        echo "  ${line}"
        if [[ "$used_pct" =~ ^[0-9]+$ ]] && \
           awk "BEGIN {exit !(${used_pct} >= ${DISK_WARN_PCT})}"; then
            _warn "    ↳ ${mount} is ${used_pct}% full (threshold: ${DISK_WARN_PCT}%)"
            alerts+=("Disk ${mount}: ${used_pct}%")
        fi
    done < <(df -h --output=source,size,used,avail,pcent,target 2>/dev/null \
        | grep -v tmpfs | grep -v udev | tail -n +2 || \
        df -h 2>/dev/null | grep -v tmpfs | tail -n +2)

    # ── 4.4 Nginx status ────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Nginx Service Status${RESET}"
    if command -v systemctl &>/dev/null; then
        local nginx_status
        nginx_status=$(systemctl is-active nginx 2>/dev/null || echo "unknown")
        if [[ "$nginx_status" == "active" ]]; then
            _ok "  Nginx is running"
        else
            _warn "  Nginx status: ${nginx_status}"
            alerts+=("Nginx service: ${nginx_status}")
        fi
        systemctl status nginx --no-pager -l 2>/dev/null | head -10 || true
    elif command -v service &>/dev/null; then
        service nginx status 2>/dev/null | head -5 || true
    else
        pgrep -x nginx &>/dev/null && _ok "  Nginx process found" \
            || { _warn "  Nginx process not found"; alerts+=("Nginx not running"); }
    fi

    # ── 4.5 MkDocs / Python env ─────────────────────────────────────────────
    echo -e "\n${BOLD}▶ MkDocs / Python Environment${RESET}"
    _activate_venv
    if command -v "$MKDOCS_BIN" &>/dev/null; then
        local mkver
        mkver=$("$MKDOCS_BIN" --version 2>/dev/null | head -1)
        _ok "  ${mkver}"
    else
        _warn "  MkDocs not found"
    fi
    if command -v python3 &>/dev/null; then
        echo "  Python: $(python3 --version 2>&1)"
    fi

    # ── 4.6 Top processes ───────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Top 10 Processes by CPU${RESET}"
    ps aux --sort=-%cpu 2>/dev/null | head -11 || ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -11

    # ── 4.7 Recent OOM events ───────────────────────────────────────────────
    echo -e "\n${BOLD}▶ OOM Killer Events (last 5)${RESET}"
    if command -v journalctl &>/dev/null; then
        journalctl -k --no-pager -n 50 2>/dev/null | grep -i 'oom\|killed process' | tail -5 || \
            echo "  No recent OOM events"
    else
        grep -i 'oom\|killed process' /var/log/kern.log 2>/dev/null | tail -5 || \
            echo "  No recent OOM events"
    fi

    # ── 4.8 Certificates ────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ TLS Certificate Expiry${RESET}"
    local crt_dirs=(/etc/letsencrypt/live /etc/nginx/ssl /etc/ssl/certs)
    local found_certs=false
    for cdir in "${crt_dirs[@]}"; do
        if [[ -d "$cdir" ]]; then
            while IFS= read -r crt; do
                local expiry days_left
                expiry=$(openssl x509 -enddate -noout -in "$crt" 2>/dev/null | cut -d= -f2)
                if [[ -n "$expiry" ]]; then
                    days_left=$(( ( $(date -d "$expiry" +%s 2>/dev/null || date -j -f "%b %d %T %Y %Z" "$expiry" +%s 2>/dev/null || echo 0) - $(date +%s) ) / 86400 ))
                    found_certs=true
                    if [[ $days_left -lt 14 ]]; then
                        _warn "  ${crt}: expires in ${days_left} days (${expiry})"
                        alerts+=("Certificate ${crt}: ${days_left} days")
                    else
                        _ok "  ${crt}: ${days_left} days remaining"
                    fi
                fi
            done < <(find "$cdir" -name '*.crt' -o -name '*.pem' 2>/dev/null | head -10)
        fi
    done
    $found_certs || echo "  No certificates found in common locations"

    # ── 4.9 Summary / alerts ────────────────────────────────────────────────
    echo
    _hr
    if [[ ${#alerts[@]} -gt 0 ]]; then
        _warn "ALERTS (${#alerts[@]}):"
        for a in "${alerts[@]}"; do
            echo "  ⚠  ${a}"
        done
        _notify "Monitor Alerts on $(hostname)" "$(printf '%s\n' "${alerts[@]}")"
    else
        _ok "All checks within normal thresholds."
    fi
}

# ---------------------------------------------------------------------------
# ═══════════════════════════  5. LOGS  ═════════════════════════════════════
# ---------------------------------------------------------------------------

run_logs() {
    local context="${1:-50}"   # lines of context to show
    _hr; echo -e "${BOLD}${CYAN}  LOGS (last ${context} lines each)${RESET}"; _hr

    # ── 5.1 Nginx access log ────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Nginx Access Log (${NGINX_ACCESS_LOG})${RESET}"
    if [[ -r "$NGINX_ACCESS_LOG" ]]; then
        tail -n "$context" "$NGINX_ACCESS_LOG"
        echo -e "\n  ${BOLD}Top 10 IPs:${RESET}"
        awk '{print $1}' "$NGINX_ACCESS_LOG" 2>/dev/null | sort | uniq -c | sort -rn | head -10 || true
        echo -e "\n  ${BOLD}Top 10 URLs:${RESET}"
        awk '{print $7}' "$NGINX_ACCESS_LOG" 2>/dev/null | sort | uniq -c | sort -rn | head -10 || true
        echo -e "\n  ${BOLD}HTTP Status Codes:${RESET}"
        awk '{print $9}' "$NGINX_ACCESS_LOG" 2>/dev/null | grep -E '^[0-9]{3}$' | sort | uniq -c | sort -rn || true
    else
        _warn "  Cannot read ${NGINX_ACCESS_LOG}"
    fi

    # ── 5.2 Nginx error log ─────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Nginx Error Log (${NGINX_ERROR_LOG})${RESET}"
    if [[ -r "$NGINX_ERROR_LOG" ]]; then
        tail -n "$context" "$NGINX_ERROR_LOG"
    else
        _warn "  Cannot read ${NGINX_ERROR_LOG}"
    fi

    # ── 5.3 MkDocs build log ────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ MkDocs Build Log (${MKDOCS_BUILD_LOG})${RESET}"
    if [[ -r "$MKDOCS_BUILD_LOG" ]]; then
        tail -n "$context" "$MKDOCS_BUILD_LOG"
    else
        _warn "  No build log found at ${MKDOCS_BUILD_LOG}. Run deploy first."
    fi

    # ── 5.4 System journal / syslog ─────────────────────────────────────────
    echo -e "\n${BOLD}▶ System Journal / Syslog${RESET}"
    if command -v journalctl &>/dev/null; then
        journalctl --no-pager -n "$context" -p warning..emerg 2>/dev/null || \
            journalctl --no-pager -n "$context" 2>/dev/null | head -"$context"
    elif [[ -r /var/log/syslog ]]; then
        tail -n "$context" /var/log/syslog
    else
        echo "  Neither journalctl nor /var/log/syslog available"
    fi

    # ── 5.5 Auth log ────────────────────────────────────────────────────────
    echo -e "\n${BOLD}▶ Auth Log (last ${context} lines)${RESET}"
    if [[ -r /var/log/auth.log ]]; then
        tail -n "$context" /var/log/auth.log
    elif command -v journalctl &>/dev/null; then
        journalctl --no-pager -n "$context" -u sshd 2>/dev/null || true
    else
        _warn "  Auth log not accessible"
    fi

    _hr
    _ok "Log review complete."
}

# ---------------------------------------------------------------------------
# ════════════════════════════  6. MENU INTERFACE  ══════════════════════════
# ---------------------------------------------------------------------------

show_menu() {
    clear
    echo -e "${BOLD}${CYAN}"
    cat <<'BANNER'
 ╔═══════════════════════════════════════════════════════════════════╗
 ║         Linux Server Operations Toolkit                          ║
 ║         Nginx + GitHub + MkDocs                                  ║
 ╚═══════════════════════════════════════════════════════════════════╝
BANNER
    echo -e "${RESET}"
    echo -e "  ${BOLD}[1]${RESET}  Audit     — security & system health check"
    echo -e "  ${BOLD}[2]${RESET}  Deploy    — git pull → mkdocs build → nginx reload"
    echo -e "  ${BOLD}[3]${RESET}  Backup    — archive project, site, config + optional DB"
    echo -e "  ${BOLD}[4]${RESET}  Monitor   — CPU / memory / disk / services"
    echo -e "  ${BOLD}[5]${RESET}  Logs      — nginx, system, mkdocs build logs"
    echo -e "  ${BOLD}[6]${RESET}  Config    — show current configuration"
    echo -e "  ${BOLD}[q]${RESET}  Quit"
    echo
    echo -n "  Select option: "
}

show_config() {
    _hr
    echo -e "${BOLD}${CYAN}  CURRENT CONFIGURATION${RESET}"
    _hr
    cat <<EOF

  SITE_ROOT             = ${SITE_ROOT}
  MKDOCS_PROJECT        = ${MKDOCS_PROJECT}
  GIT_BRANCH            = ${GIT_BRANCH}
  GIT_REMOTE            = ${GIT_REMOTE}
  MKDOCS_BIN            = ${MKDOCS_BIN}
  MKDOCS_VENV           = ${MKDOCS_VENV:-<none>}
  NGINX_CONF            = ${NGINX_CONF}
  NGINX_SITES           = ${NGINX_SITES}
  BACKUP_DIR            = ${BACKUP_DIR}
  LOG_DIR               = ${LOG_DIR}
  BACKUP_RETENTION_DAYS = ${BACKUP_RETENTION_DAYS}
  EXTRA_BACKUP_PATHS    = ${EXTRA_BACKUP_PATHS:-<none>}
  DB_TYPE               = ${DB_TYPE:-<none>}
  DB_NAME               = ${DB_NAME:-<none>}
  DB_HOST               = ${DB_HOST}
  CPU_WARN_PCT          = ${CPU_WARN_PCT}%
  MEM_WARN_PCT          = ${MEM_WARN_PCT}%
  DISK_WARN_PCT         = ${DISK_WARN_PCT}%
  ALERT_EMAIL           = ${ALERT_EMAIL:-<none>}
  SLACK_WEBHOOK_URL     = ${SLACK_WEBHOOK_URL:+<set>}${SLACK_WEBHOOK_URL:-<none>}

  Override any value by setting the environment variable before running:
    MKDOCS_PROJECT=/my/repo ./ops-toolkit.sh

EOF
    _hr
}

run_menu() {
    while true; do
        show_menu
        read -r choice
        case "$choice" in
            1) run_audit ;;
            2)
                _confirm "Deploy to ${SITE_ROOT}?" && run_deploy \
                    || echo "Deploy cancelled."
                ;;
            3)
                _confirm "Start backup to ${BACKUP_DIR}?" && run_backup \
                    || echo "Backup cancelled."
                ;;
            4) run_monitor ;;
            5)
                echo -n "  Log lines to show [50]: "
                read -r lines
                run_logs "${lines:-50}"
                ;;
            6) show_config ;;
            q|Q) echo "Goodbye."; exit 0 ;;
            *) _warn "Unknown option: ${choice}" ;;
        esac
        echo
        echo -en "  Press ${BOLD}Enter${RESET} to return to menu… "
        read -r
    done
}

# ---------------------------------------------------------------------------
# ═══════════════════════════  ENTRY POINT  ═════════════════════════════════
# ---------------------------------------------------------------------------

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTION]

Options:
  --audit     Run system audit
  --deploy    Run deployment pipeline (git pull → mkdocs build → nginx reload)
  --backup    Run backup procedure
  --monitor   Run monitoring checks
  --logs [N]  Show last N log lines (default 50)
  --config    Show current configuration
  --menu      Open interactive menu (default if no option given)
  -h, --help  Show this help

Environment variables (see --config for full list):
  MKDOCS_PROJECT   Path to the MkDocs git repository  [${MKDOCS_PROJECT}]
  SITE_ROOT        Nginx document root                 [${SITE_ROOT}]
  GIT_BRANCH       Branch to deploy                    [${GIT_BRANCH}]
  BACKUP_DIR       Backup destination                  [${BACKUP_DIR}]
  ALERT_EMAIL      E-mail address for alert messages
  SLACK_WEBHOOK_URL Slack incoming webhook URL
EOF
}

main() {
    case "${1:-}" in
        --audit)   run_audit ;;
        --deploy)  run_deploy ;;
        --backup)  run_backup ;;
        --monitor) run_monitor ;;
        --logs)    run_logs "${2:-50}" ;;
        --config)  show_config ;;
        --menu|"") run_menu ;;
        -h|--help) usage ;;
        *)
            _error "Unknown option: ${1}"
            usage
            exit 1
            ;;
    esac
}

main "$@"
