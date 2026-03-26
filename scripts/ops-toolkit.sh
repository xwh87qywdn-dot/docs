#!/usr/bin/env bash
# =============================================================================
# ops-toolkit.sh — Linux Server + GitHub + Nginx + MkDocs Operations Toolkit
# =============================================================================
# Provides a unified menu-driven interface for:
#   - System & security audit
#   - MkDocs site deployment (git pull → build → nginx reload)
#   - Encrypted backup & restore
#   - Real-time monitoring dashboard
#   - Centralised log viewer
#
# Usage:
#   chmod +x ops-toolkit.sh
#   sudo ./ops-toolkit.sh          # run interactively (menu)
#   sudo ./ops-toolkit.sh deploy   # run a single command non-interactively
#
# Supported non-interactive commands:
#   audit | deploy | backup | restore | monitor | logs | help
#
# Requirements (installed automatically when missing):
#   git, python3, pip3, mkdocs, nginx, tar, openssl, curl, bc
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Configuration — override via environment variables before running
# ---------------------------------------------------------------------------
SITE_DIR="${SITE_DIR:-/var/www/docs}"           # Nginx document root
REPO_DIR="${REPO_DIR:-/opt/docs}"               # Local git clone of this repo
REPO_URL="${REPO_URL:-https://github.com/webhooksite/docs.git}"
BRANCH="${BRANCH:-master}"
NGINX_CONF_DIR="${NGINX_CONF_DIR:-/etc/nginx/sites-available}"
NGINX_ENABLED_DIR="${NGINX_ENABLED_DIR:-/etc/nginx/sites-enabled}"
NGINX_CONF_NAME="${NGINX_CONF_NAME:-docs-site.conf}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/docs}"
LOG_DIR="${LOG_DIR:-/var/log/ops-toolkit}"
LOG_FILE="${LOG_DIR}/ops-toolkit.log"
MONITOR_INTERVAL="${MONITOR_INTERVAL:-3}"       # seconds between refreshes
BACKUP_KEEP="${BACKUP_KEEP:-7}"                 # days of backups to retain
# Optional: set BACKUP_PASSPHRASE in environment to enable encrypted backups
BACKUP_PASSPHRASE="${BACKUP_PASSPHRASE:-}"

# ---------------------------------------------------------------------------
# ANSI colour helpers
# ---------------------------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

c()  { printf "${1}${2}${RESET}"; }
cr() { c "$RED"    "$1"; }
cg() { c "$GREEN"  "$1"; }
cy() { c "$YELLOW" "$1"; }
cb() { c "$BLUE"   "$1"; }
cc() { c "$CYAN"   "$1"; }

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
_init_log() {
    mkdir -p "$LOG_DIR"
    touch "$LOG_FILE"
}

log() {
    local level="$1"; shift
    local msg="$*"
    local ts; ts="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '[%s] [%s] %s\n' "$ts" "$level" "$msg" >> "$LOG_FILE"
    case "$level" in
        INFO)  printf "${GREEN}[INFO]${RESET}  %s\n" "$msg" ;;
        WARN)  printf "${YELLOW}[WARN]${RESET}  %s\n" "$msg" ;;
        ERROR) printf "${RED}[ERROR]${RESET} %s\n" "$msg" >&2 ;;
        STEP)  printf "${CYAN}[STEP]${RESET}  %s\n" "$msg" ;;
    esac
}

# ---------------------------------------------------------------------------
# Privilege check
# ---------------------------------------------------------------------------
_check_root() {
    if [[ "$EUID" -ne 0 ]]; then
        cr "ERROR: This toolkit must be run as root (use sudo).\n"
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# Dependency installer
# ---------------------------------------------------------------------------
_require() {
    local cmd="$1"
    local pkg="${2:-$1}"
    if ! command -v "$cmd" &>/dev/null; then
        log WARN "$cmd not found — installing $pkg …"
        apt-get install -y "$pkg" &>/dev/null || {
            log ERROR "Failed to install $pkg. Please install it manually."
            return 1
        }
        log INFO "$pkg installed."
    fi
}

_ensure_deps() {
    log STEP "Checking dependencies …"
    _require git   git
    _require python3 python3
    _require pip3  python3-pip
    _require nginx nginx
    _require curl  curl
    _require bc    bc
    _require openssl openssl
    # mkdocs + material
    if ! python3 -m mkdocs --version &>/dev/null 2>&1; then
        log WARN "mkdocs not found — installing via pip …"
        pip3 install --quiet mkdocs mkdocs-material mkdocs-material-extensions \
            mkdocs-redirects mkdocs-git-revision-date-localized-plugin \
            pymdown-extensions attrs mkdocs-glightbox
        log INFO "mkdocs installed."
    fi
}

# =============================================================================
# MODULE 1 — SYSTEM & SECURITY AUDIT
# =============================================================================
run_audit() {
    log STEP "Starting system audit …"
    local sep; sep="$(printf '%0.s─' {1..60})"

    echo ""
    cc "╔══════════════════════════════════════════════════════════╗\n"
    cc "║           SYSTEM & SECURITY AUDIT REPORT                 ║\n"
    cc "╚══════════════════════════════════════════════════════════╝\n"
    printf "%s\n" "$sep"

    # --- System identity ---
    echo ""
    cb "▶ System Identity\n"
    printf "  Hostname  : %s\n" "$(hostname -f 2>/dev/null || hostname)"
    printf "  OS        : %s\n" "$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME" || uname -o)"
    printf "  Kernel    : %s\n" "$(uname -r)"
    printf "  Arch      : %s\n" "$(uname -m)"
    printf "  Uptime    : %s\n" "$(uptime -p 2>/dev/null || uptime)"
    printf "  Date/Time : %s\n" "$(date)"
    printf "  Timezone  : %s\n" "$(timedatectl show --property=Timezone --value 2>/dev/null || date +%Z)"

    # --- CPU ---
    echo ""
    cb "▶ CPU\n"
    local cpu_model cpu_cores cpu_load
    cpu_model="$(grep -m1 'model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2 | xargs || echo 'unknown')"
    cpu_cores="$(nproc)"
    cpu_load="$(uptime | awk -F'load average:' '{print $2}' | xargs)"
    printf "  Model     : %s\n" "$cpu_model"
    printf "  Cores     : %s\n" "$cpu_cores"
    printf "  Load avg  : %s\n" "$cpu_load"

    # --- Memory ---
    echo ""
    cb "▶ Memory\n"
    free -h | awk '
        NR==1 { printf "  %-10s %8s %8s %8s\n", "", $1, $2, $3 }
        NR==2 { printf "  %-10s %8s %8s %8s\n", "RAM:", $2, $3, $4 }
        NR==3 { printf "  %-10s %8s %8s %8s\n", "Swap:", $2, $3, $4 }
    '

    # --- Disk ---
    echo ""
    cb "▶ Disk Usage\n"
    df -h --output=source,size,used,avail,pcent,target 2>/dev/null | \
        grep -v tmpfs | grep -v udev | \
        awk 'NR==1{printf "  %-20s %6s %6s %6s %5s  %s\n",$1,$2,$3,$4,$5,$6; next}
             {printf "  %-20s %6s %6s %6s %5s  %s\n",$1,$2,$3,$4,$5,$6}'

    # --- Network ---
    echo ""
    cb "▶ Network Interfaces\n"
    ip -brief addr 2>/dev/null | awk '{printf "  %-12s %-10s %s\n",$1,$2,$3}' \
        || ifconfig 2>/dev/null | grep -E 'inet |flags' | head -20

    # --- Open ports ---
    echo ""
    cb "▶ Listening Ports\n"
    if command -v ss &>/dev/null; then
        ss -tlnp 2>/dev/null | awk 'NR>1{printf "  %s\n",$0}' | head -20
    else
        netstat -tlnp 2>/dev/null | awk 'NR>2{printf "  %s\n",$0}' | head -20
    fi

    # --- Services ---
    echo ""
    cb "▶ Key Services Status\n"
    local services=("nginx" "ssh" "ufw" "fail2ban" "cron")
    for svc in "${services[@]}"; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            printf "  %-12s : %b\n" "$svc" "$(cg 'running')"
        elif systemctl list-unit-files --quiet "$svc.service" &>/dev/null; then
            printf "  %-12s : %b\n" "$svc" "$(cr 'stopped')"
        else
            printf "  %-12s : %b\n" "$svc" "$(cy 'not installed')"
        fi
    done

    # --- Nginx config test ---
    echo ""
    cb "▶ Nginx Configuration Test\n"
    if command -v nginx &>/dev/null; then
        if nginx -t 2>&1 | grep -q "syntax is ok"; then
            printf "  Config syntax : %b\n" "$(cg 'OK')"
        else
            printf "  Config syntax : %b\n" "$(cr 'ERRORS FOUND')"
            nginx -t 2>&1 | awk '{printf "    %s\n",$0}'
        fi
    else
        printf "  %b\n" "$(cy 'nginx not installed')"
    fi

    # --- MkDocs ---
    echo ""
    cb "▶ MkDocs\n"
    if python3 -m mkdocs --version &>/dev/null 2>&1; then
        printf "  Version : %s\n" "$(python3 -m mkdocs --version 2>&1)"
    else
        printf "  %b\n" "$(cy 'mkdocs not installed')"
    fi
    if [[ -f "${REPO_DIR}/mkdocs.yml" ]]; then
        printf "  Config  : %b (%s)\n" "$(cg 'found')" "${REPO_DIR}/mkdocs.yml"
    else
        printf "  Config  : %b (expected at %s)\n" "$(cy 'not found')" "${REPO_DIR}/mkdocs.yml"
    fi

    # --- Repo ---
    echo ""
    cb "▶ Git Repository\n"
    if [[ -d "${REPO_DIR}/.git" ]]; then
        local current_branch last_commit
        current_branch="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        last_commit="$(git -C "$REPO_DIR" log -1 --format='%h %s (%ar)' 2>/dev/null || echo '?')"
        printf "  Path         : %s\n" "$REPO_DIR"
        printf "  Branch       : %s\n" "$current_branch"
        printf "  Last commit  : %s\n" "$last_commit"
    else
        printf "  %b (expected at %s)\n" "$(cy 'repo not cloned')" "$REPO_DIR"
    fi

    # --- Security: failed logins ---
    echo ""
    cb "▶ Recent Failed Login Attempts (last 10)\n"
    if [[ -f /var/log/auth.log ]]; then
        grep -i "Failed password\|authentication failure" /var/log/auth.log 2>/dev/null \
            | tail -10 | awk '{printf "  %s\n",$0}' || printf "  none found\n"
    else
        printf "  /var/log/auth.log not available\n"
    fi

    # --- Security: UFW ---
    echo ""
    cb "▶ Firewall (UFW)\n"
    if command -v ufw &>/dev/null; then
        ufw status 2>/dev/null | awk '{printf "  %s\n",$0}' | head -20
    else
        printf "  ufw not installed\n"
    fi

    # --- Package updates ---
    echo ""
    cb "▶ Pending Package Updates\n"
    local updates
    updates="$(apt-get -s upgrade 2>/dev/null | grep '^Inst' | wc -l || echo 'unknown')"
    if [[ "$updates" == "0" ]]; then
        printf "  %b\n" "$(cg 'System is up to date')"
    else
        printf "  %b packages can be upgraded\n" "$(cy "$updates")"
    fi

    printf "\n%s\n" "$sep"
    log INFO "Audit complete."
    echo ""
}

# =============================================================================
# MODULE 2 — DEPLOY
# =============================================================================
_clone_or_pull() {
    if [[ -d "${REPO_DIR}/.git" ]]; then
        log STEP "Pulling latest changes …"
        git -C "$REPO_DIR" fetch --all
        git -C "$REPO_DIR" reset --hard "origin/${BRANCH}"
        git -C "$REPO_DIR" clean -fd
    else
        log STEP "Cloning repository …"
        mkdir -p "$REPO_DIR"
        git clone --branch "$BRANCH" "$REPO_URL" "$REPO_DIR"
    fi
    log INFO "Repository up to date."
}

_install_python_deps() {
    local req="${REPO_DIR}/requirements.txt"
    if [[ -f "$req" ]]; then
        log STEP "Installing Python dependencies …"
        pip3 install --quiet -r "$req"
        log INFO "Python dependencies installed."
    fi
}

_build_mkdocs() {
    log STEP "Building MkDocs site …"
    mkdir -p "$SITE_DIR"
    python3 -m mkdocs build \
        --config-file "${REPO_DIR}/mkdocs.yml" \
        --site-dir    "$SITE_DIR" \
        --clean \
        --strict 2>&1 | tee -a "$LOG_FILE"
    log INFO "MkDocs build complete → ${SITE_DIR}"
}

_setup_nginx() {
    local conf_src="${REPO_DIR}/scripts/nginx/${NGINX_CONF_NAME}"
    local conf_dst="${NGINX_CONF_DIR}/${NGINX_CONF_NAME}"
    local conf_link="${NGINX_ENABLED_DIR}/${NGINX_CONF_NAME}"

    if [[ -f "$conf_src" ]]; then
        log STEP "Installing Nginx configuration …"
        mkdir -p "$NGINX_CONF_DIR" "$NGINX_ENABLED_DIR"
        cp "$conf_src" "$conf_dst"
        ln -sf "$conf_dst" "$conf_link"
        log INFO "Nginx config installed."
    else
        log WARN "Nginx config not found at ${conf_src} — skipping nginx setup."
    fi
}

_reload_nginx() {
    if systemctl is-active --quiet nginx 2>/dev/null; then
        log STEP "Testing Nginx config …"
        nginx -t 2>&1 | tee -a "$LOG_FILE"
        log STEP "Reloading Nginx …"
        systemctl reload nginx
        log INFO "Nginx reloaded."
    else
        log WARN "Nginx is not running — attempting to start …"
        systemctl start nginx && log INFO "Nginx started." || log ERROR "Failed to start Nginx."
    fi
}

run_deploy() {
    log STEP "=== DEPLOY START ==="
    _ensure_deps
    _clone_or_pull
    _install_python_deps
    _build_mkdocs
    _setup_nginx
    _reload_nginx
    log INFO "=== DEPLOY COMPLETE ==="
    cg "\n✔ Deployment finished successfully.\n\n"
}

# =============================================================================
# MODULE 3 — BACKUP & RESTORE
# =============================================================================
_backup_name() {
    echo "docs-backup-$(date '+%Y%m%d-%H%M%S').tar.gz"
}

run_backup() {
    log STEP "=== BACKUP START ==="
    mkdir -p "$BACKUP_DIR"

    local archive="${BACKUP_DIR}/$(_backup_name)"

    log STEP "Creating archive …"
    local targets=()
    [[ -d "$REPO_DIR" ]]  && targets+=("$REPO_DIR")
    [[ -d "$SITE_DIR" ]]  && targets+=("$SITE_DIR")
    [[ -d "$NGINX_CONF_DIR" ]] && targets+=("$NGINX_CONF_DIR")

    if [[ ${#targets[@]} -eq 0 ]]; then
        log WARN "Nothing to back up — directories not found."
        return 1
    fi

    tar -czf "$archive" "${targets[@]}" 2>&1 | tee -a "$LOG_FILE"

    if [[ -n "$BACKUP_PASSPHRASE" ]]; then
        log STEP "Encrypting backup …"
        openssl enc -aes-256-cbc -pbkdf2 -iter 100000 \
            -in  "$archive" \
            -out "${archive}.enc" \
            -pass "pass:${BACKUP_PASSPHRASE}"
        rm -f "$archive"
        archive="${archive}.enc"
        log INFO "Backup encrypted."
    fi

    local size; size="$(du -sh "$archive" | cut -f1)"
    log INFO "Backup saved: ${archive} (${size})"

    # Prune old backups
    log STEP "Pruning backups older than ${BACKUP_KEEP} days …"
    find "$BACKUP_DIR" -name 'docs-backup-*.tar.gz*' -mtime "+${BACKUP_KEEP}" -delete 2>/dev/null || true
    log INFO "=== BACKUP COMPLETE ==="
    cg "\n✔ Backup finished: ${archive}\n\n"
}

run_restore() {
    log STEP "=== RESTORE ==="
    mkdir -p "$BACKUP_DIR"

    # List available backups
    local backups
    mapfile -t backups < <(ls -1t "${BACKUP_DIR}"/docs-backup-*.tar.gz* 2>/dev/null)

    if [[ ${#backups[@]} -eq 0 ]]; then
        log ERROR "No backups found in ${BACKUP_DIR}."
        return 1
    fi

    echo ""
    cb "Available backups:\n"
    local i=1
    for b in "${backups[@]}"; do
        printf "  [%d] %s (%s)\n" "$i" "$(basename "$b")" "$(du -sh "$b" | cut -f1)"
        (( i++ ))
    done

    echo ""
    printf "Select backup number to restore [1-%d]: " "${#backups[@]}"
    local choice
    read -r choice
    if ! [[ "$choice" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#backups[@]} )); then
        log ERROR "Invalid selection."
        return 1
    fi

    local selected="${backups[$((choice-1))]}"
    log STEP "Restoring ${selected} …"

    local restore_file="$selected"
    if [[ "$selected" == *.enc ]]; then
        if [[ -z "$BACKUP_PASSPHRASE" ]]; then
            printf "Enter backup passphrase: "
            read -rs BACKUP_PASSPHRASE
            echo ""
        fi
        restore_file="${selected%.enc}"
        openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -d \
            -in  "$selected" \
            -out "$restore_file" \
            -pass "pass:${BACKUP_PASSPHRASE}"
        log INFO "Backup decrypted."
    fi

    tar -xzf "$restore_file" -C / 2>&1 | tee -a "$LOG_FILE"
    [[ "$restore_file" != "$selected" ]] && rm -f "$restore_file"

    log INFO "=== RESTORE COMPLETE ==="
    cg "\n✔ Restore finished.\n\n"
}

# =============================================================================
# MODULE 4 — REAL-TIME MONITORING DASHBOARD
# =============================================================================
_bar() {
    local pct="$1" width="${2:-30}"
    local filled=$(( pct * width / 100 ))
    local empty=$(( width - filled ))
    local bar_filled bar_empty
    bar_filled="$(printf '%*s' "$filled" '' | tr ' ' '#')"
    bar_empty="$(printf '%*s' "$empty" '')"
    printf '%s%s' "$bar_filled" "$bar_empty"
}

run_monitor() {
    log INFO "Starting monitoring dashboard (Ctrl+C to exit) …"
    trap 'printf "\n"; log INFO "Monitoring stopped."; return 0' INT

    while true; do
        clear
        cc "╔══════════════════════════════════════════════════════════╗\n"
        cc "║         REAL-TIME MONITORING DASHBOARD                   ║\n"
        cc "║         $(date '+%Y-%m-%d %H:%M:%S')   [interval: ${MONITOR_INTERVAL}s]           ║\n"
        cc "╚══════════════════════════════════════════════════════════╝\n"
        echo ""

        # --- CPU ---
        cb "CPU\n"
        local cpu_idle cpu_pct load1 load5 load15
        cpu_idle="$(vmstat 1 2 2>/dev/null | tail -1 | awk '{print $15}' || echo 0)"
        cpu_pct=$(( 100 - cpu_idle ))
        read -r load1 load5 load15 _ < /proc/loadavg
        printf "  Usage : [%s] %3d%%   Load: %s %s %s\n" \
            "$(_bar "$cpu_pct")" "$cpu_pct" "$load1" "$load5" "$load15"
        echo ""

        # --- Memory ---
        cb "Memory\n"
        local mem_total mem_used mem_pct
        mem_total="$(free | awk '/^Mem/{print $2}')"
        mem_used="$(free  | awk '/^Mem/{print $3}')"
        mem_pct=$(( mem_used * 100 / (mem_total + 1) ))
        local mem_total_h mem_used_h
        mem_total_h="$(free -h | awk '/^Mem/{print $2}')"
        mem_used_h="$(free -h  | awk '/^Mem/{print $3}')"
        printf "  RAM   : [%s] %3d%%   Used: %s / %s\n" \
            "$(_bar "$mem_pct")" "$mem_pct" "$mem_used_h" "$mem_total_h"

        local swap_total swap_used swap_pct swap_total_h swap_used_h
        swap_total="$(free | awk '/^Swap/{print $2}')"
        swap_used="$(free  | awk '/^Swap/{print $3}')"
        swap_pct=$(( swap_total > 0 ? swap_used * 100 / swap_total : 0 ))
        swap_total_h="$(free -h | awk '/^Swap/{print $2}')"
        swap_used_h="$(free -h  | awk '/^Swap/{print $3}')"
        printf "  Swap  : [%s] %3d%%   Used: %s / %s\n" \
            "$(_bar "$swap_pct")" "$swap_pct" "$swap_used_h" "$swap_total_h"
        echo ""

        # --- Disk ---
        cb "Disk\n"
        df -h --output=pcent,target 2>/dev/null | grep -v 'Use%' | grep -v tmpfs | \
        while read -r pct mount; do
            local p="${pct/\%/}"
            printf "  %-15s : [%s] %s\n" "$mount" "$(_bar "$p" 20)" "$pct"
        done
        echo ""

        # --- Top processes by CPU ---
        cb "Top 5 Processes (CPU)\n"
        ps axo pid,pcpu,pmem,comm --sort=-pcpu 2>/dev/null | head -6 | \
            awk 'NR==1{printf "  %-8s %6s %6s  %s\n","PID","CPU%","MEM%","COMMAND"; next}
                 {printf "  %-8s %6s %6s  %s\n",$1,$2,$3,$4}'
        echo ""

        # --- Services ---
        cb "Service Status\n"
        local svcs=("nginx" "ssh" "ufw" "fail2ban" "cron")
        for svc in "${svcs[@]}"; do
            if systemctl is-active --quiet "$svc" 2>/dev/null; then
                printf "  %-12s : %b\n" "$svc" "$(cg '● running')"
            elif systemctl list-unit-files --quiet "${svc}.service" &>/dev/null; then
                printf "  %-12s : %b\n" "$svc" "$(cr '○ stopped')"
            else
                printf "  %-12s : %b\n" "$svc" "$(cy '- N/A    ')"
            fi
        done
        echo ""

        # --- Nginx request rate (last 60 s) ---
        cb "Nginx (last 60 s)\n"
        local access_log="/var/log/nginx/access.log"
        if [[ -f "$access_log" ]]; then
            local req_count
            req_count="$(awk -v d="$(date -d '60 seconds ago' '+%d/%b/%Y:%H:%M:%S' 2>/dev/null)" \
                '$4 > "["d' "$access_log" 2>/dev/null | wc -l || echo 0)"
            printf "  Requests : %s\n" "$req_count"
            printf "  Last 5   :\n"
            tail -5 "$access_log" 2>/dev/null | awk '{printf "    %s\n",$0}' || true
        else
            printf "  %b\n" "$(cy 'no nginx access log found')"
        fi

        printf "\n%b\n" "$(cy '  Press Ctrl+C to exit')"
        sleep "$MONITOR_INTERVAL"
    done
}

# =============================================================================
# MODULE 5 — LOG VIEWER
# =============================================================================
run_logs() {
    local log_sources=(
        "${LOG_FILE}"
        "/var/log/nginx/access.log"
        "/var/log/nginx/error.log"
        "/var/log/syslog"
        "/var/log/auth.log"
    )

    echo ""
    cb "Log Viewer\n"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    local i=1
    declare -a available_logs
    for src in "${log_sources[@]}"; do
        if [[ -f "$src" ]]; then
            local size; size="$(du -sh "$src" 2>/dev/null | cut -f1)"
            printf "  [%d] %s (%s)\n" "$i" "$src" "$size"
            available_logs+=("$src")
            (( i++ ))
        fi
    done

    if [[ ${#available_logs[@]} -eq 0 ]]; then
        log WARN "No log files found yet."
        return 0
    fi

    echo ""
    printf "Select log [1-%d] or 'a' for all: " "${#available_logs[@]}"
    local choice
    read -r choice

    echo ""
    printf "Lines to show [default 50]: "
    local lines
    read -r lines
    lines="${lines:-50}"

    if [[ "$choice" == "a" ]]; then
        for src in "${available_logs[@]}"; do
            cb "=== ${src} ===\n"
            tail -"$lines" "$src" 2>/dev/null | awk '{printf "  %s\n",$0}' || true
            echo ""
        done
    elif [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#available_logs[@]} )); then
        local src="${available_logs[$((choice-1))]}"
        cb "=== ${src} (last ${lines} lines) ===\n"
        tail -"$lines" "$src" 2>/dev/null | awk '{printf "  %s\n",$0}' || true
        echo ""
        printf "Follow log? [y/N]: "
        local follow
        read -r follow
        if [[ "${follow,,}" == "y" ]]; then
            log INFO "Following ${src} — Ctrl+C to stop"
            tail -f "$src"
        fi
    else
        log ERROR "Invalid selection."
    fi
}

# =============================================================================
# MENU INTERFACE
# =============================================================================
_print_banner() {
    clear
    cc "
╔══════════════════════════════════════════════════════════════╗
║                                                              ║
║     ██████╗ ██████╗ ███████╗    ████████╗██╗  ██╗           ║
║    ██╔═══██╗██╔══██╗██╔════╝       ██╔══╝╚██╗██╔╝           ║
║    ██║   ██║██████╔╝███████╗       ██║    ╚███╔╝            ║
║    ██║   ██║██╔═══╝ ╚════██║       ██║    ██╔██╗            ║
║    ╚██████╔╝██║     ███████║       ██║   ██╔╝ ██╗           ║
║     ╚═════╝ ╚═╝     ╚══════╝       ╚═╝   ╚═╝  ╚═╝           ║
║                                                              ║
║        Linux + GitHub + Nginx + MkDocs Ops Toolkit           ║
╚══════════════════════════════════════════════════════════════╝
"
    printf "  %b%s%b\n\n" "$BOLD" "Log: ${LOG_FILE}" "$RESET"
}

_print_menu() {
    echo "  ┌─────────────────────────────────────────┐"
    echo "  │  Select an operation:                   │"
    echo "  ├─────────────────────────────────────────┤"
    printf "  │  %b[1]%b  System & Security Audit           │\n" "$CYAN" "$RESET"
    printf "  │  %b[2]%b  Deploy (pull → build → reload)    │\n" "$GREEN" "$RESET"
    printf "  │  %b[3]%b  Backup                            │\n" "$YELLOW" "$RESET"
    printf "  │  %b[4]%b  Restore from Backup               │\n" "$YELLOW" "$RESET"
    printf "  │  %b[5]%b  Real-time Monitoring              │\n" "$BLUE" "$RESET"
    printf "  │  %b[6]%b  Log Viewer                        │\n" "$BLUE" "$RESET"
    printf "  │  %b[q]%b  Quit                              │\n" "$RED" "$RESET"
    echo "  └─────────────────────────────────────────┘"
    echo ""
    printf "  Choice: "
}

run_menu() {
    while true; do
        _print_banner
        _print_menu
        local choice
        read -r choice
        echo ""
        case "$choice" in
            1) run_audit   ;;
            2) run_deploy  ;;
            3) run_backup  ;;
            4) run_restore ;;
            5) run_monitor ;;
            6) run_logs    ;;
            q|Q|quit|exit)
                cg "Goodbye!\n"
                exit 0
                ;;
            *)
                cr "Invalid choice: ${choice}\n"
                ;;
        esac
        echo ""
        printf "  Press Enter to return to menu …"
        read -r
    done
}

# =============================================================================
# ENTRY POINT
# =============================================================================
_init_log

case "${1:-menu}" in
    audit)   _check_root; run_audit   ;;
    deploy)  _check_root; run_deploy  ;;
    backup)  _check_root; run_backup  ;;
    restore) _check_root; run_restore ;;
    monitor) _check_root; run_monitor ;;
    logs)    _check_root; run_logs    ;;
    menu)    _check_root; run_menu    ;;
    help|--help|-h)
        printf "
Usage: %s [COMMAND]

Commands:
  audit    Run system and security audit
  deploy   Pull latest code, build MkDocs site, reload Nginx
  backup   Create encrypted backup of repo, site, and nginx config
  restore  Restore from a previous backup
  monitor  Launch real-time monitoring dashboard
  logs     Open log viewer
  menu     Interactive menu (default)
  help     Show this help message

Environment variables:
  SITE_DIR           Nginx document root          (default: /var/www/docs)
  REPO_DIR           Local git clone path         (default: /opt/docs)
  REPO_URL           Git remote URL               (default: webhooksite/docs)
  BRANCH             Git branch to deploy         (default: master)
  BACKUP_DIR         Backup storage directory     (default: /var/backups/docs)
  BACKUP_KEEP        Days to retain backups       (default: 7)
  BACKUP_PASSPHRASE  Passphrase for encryption    (default: none)
  LOG_DIR            Toolkit log directory        (default: /var/log/ops-toolkit)
  MONITOR_INTERVAL   Dashboard refresh (seconds)  (default: 3)
  NGINX_CONF_NAME    Nginx config filename        (default: docs-site.conf)
" "$(basename "$0")"
        ;;
    *)
        cr "Unknown command: ${1}\n"
        printf "Run '%s help' for usage.\n" "$(basename "$0")"
        exit 1
        ;;
esac
