# Operations Toolkit

A self-contained, menu-driven bash script that covers every aspect of running
the Webhook.site documentation server: auditing, deploying, backing up,
monitoring, and viewing logs — all from a single entry point.

---

## Quick Start

```bash
# 1. Clone (if you haven't already)
git clone https://github.com/webhooksite/docs.git /opt/docs
cd /opt/docs

# 2. Make the script executable
chmod +x scripts/ops-toolkit.sh

# 3. Run (requires root / sudo)
sudo ./scripts/ops-toolkit.sh
```

The interactive menu appears immediately.  
To run a single operation non-interactively (e.g. from a cron job):

```bash
sudo ./scripts/ops-toolkit.sh deploy
sudo ./scripts/ops-toolkit.sh backup
sudo ./scripts/ops-toolkit.sh audit
```

---

## Environment Variables

All defaults can be overridden by setting environment variables before running:

| Variable | Default | Description |
|---|---|---|
| `SITE_DIR` | `/var/www/docs` | Nginx document root for the built site |
| `REPO_DIR` | `/opt/docs` | Local git clone of this repository |
| `REPO_URL` | `https://github.com/webhooksite/docs.git` | Git remote URL |
| `BRANCH` | `master` | Branch to build and deploy |
| `BACKUP_DIR` | `/var/backups/docs` | Where backups are stored |
| `BACKUP_KEEP` | `7` | Days of backups to retain (older ones are pruned) |
| `BACKUP_PASSPHRASE` | *(empty)* | When set, backups are AES-256 encrypted |
| `LOG_DIR` | `/var/log/ops-toolkit` | Toolkit log directory |
| `MONITOR_INTERVAL` | `3` | Monitoring dashboard refresh interval (seconds) |
| `NGINX_CONF_NAME` | `docs-site.conf` | Nginx config filename inside `scripts/nginx/` |

Example — deploy with a custom site directory and encrypted backups:

```bash
sudo SITE_DIR=/srv/www/docs \
     BACKUP_PASSPHRASE=my-secret-passphrase \
     ./scripts/ops-toolkit.sh deploy
```

---

## Modules

### 1 — System & Security Audit

```bash
sudo ./scripts/ops-toolkit.sh audit
```

Produces a structured report covering:

- **System identity** — hostname, OS, kernel, uptime, timezone  
- **CPU** — model, cores, load averages  
- **Memory & Swap** — total / used / free  
- **Disk** — usage per mount point  
- **Network interfaces** — IP addresses  
- **Listening ports** — open TCP ports and owning processes  
- **Service status** — nginx, ssh, ufw, fail2ban, cron  
- **Nginx config test** — `nginx -t` output  
- **MkDocs** — installed version and config file presence  
- **Git repository** — branch, last commit  
- **Failed login attempts** — last 10 entries from `/var/log/auth.log`  
- **Firewall rules** — UFW status  
- **Pending package updates** — count of upgradable packages  

### 2 — Deploy

```bash
sudo ./scripts/ops-toolkit.sh deploy
```

Runs a complete zero-downtime deployment pipeline:

1. **Install missing dependencies** — `git`, `nginx`, `python3`, `pip3`, `mkdocs-material`, etc.  
2. **Pull latest code** — `git fetch && git reset --hard origin/master`  
3. **Install Python dependencies** — `pip3 install -r requirements.txt`  
4. **Build MkDocs site** — `mkdocs build --strict --clean`  
5. **Install Nginx config** — copies `scripts/nginx/docs-site.conf` to `/etc/nginx/sites-available/` and enables it  
6. **Reload Nginx** — `nginx -t && systemctl reload nginx`  

### 3 — Backup

```bash
sudo ./scripts/ops-toolkit.sh backup
```

Creates a timestamped `.tar.gz` archive of:

- The git repository (`REPO_DIR`)  
- The built static site (`SITE_DIR`)  
- Nginx configuration (`/etc/nginx/sites-available`)  

When `BACKUP_PASSPHRASE` is set, the archive is additionally encrypted with
AES-256-CBC using `openssl enc` and saved as `.tar.gz.enc`.  
Archives older than `BACKUP_KEEP` days are automatically pruned.

### 4 — Restore

```bash
sudo ./scripts/ops-toolkit.sh restore
```

Lists available backups with sizes, prompts for a selection, decrypts (if
needed), and extracts the archive back to its original paths.

### 5 — Real-time Monitoring

```bash
sudo ./scripts/ops-toolkit.sh monitor
```

A continuously-refreshing dashboard (press **Ctrl+C** to exit) showing:

- CPU usage bar + load averages  
- RAM and Swap usage bars  
- Disk usage per mount point  
- Top 5 processes by CPU  
- Service status (nginx, ssh, ufw, fail2ban, cron)  
- Nginx request rate (last 60 s) + last 5 access-log lines  

### 6 — Log Viewer

```bash
sudo ./scripts/ops-toolkit.sh logs
```

Presents a numbered list of available log files:

- Toolkit log (`/var/log/ops-toolkit/ops-toolkit.log`)  
- Nginx access log  
- Nginx error log  
- System syslog  
- Auth log  

You can select a log, choose how many lines to display, and optionally
**follow** the file live (like `tail -f`).

---

## Nginx Configuration

The Nginx server block lives at `scripts/nginx/docs-site.conf`.  
The `deploy` command installs it automatically, but you can review and
customise it before running deploy.

Key features included:

- HTTP → HTTPS redirect  
- TLS 1.2 / 1.3 with modern cipher suite  
- HSTS, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`,
  `Content-Security-Policy`  
- Gzip compression for text assets  
- 30-day cache headers for static assets (CSS, JS, images, fonts)  
- Custom 404 page (uses MkDocs-generated `404.html`)  
- Block access to `.env`, `.git`, `.htaccess`, and other sensitive files  

Before deploying, edit `scripts/nginx/docs-site.conf` and replace every
occurrence of `docs.example.com` with your actual domain, and update the
TLS certificate paths to match your Certbot / Let's Encrypt setup.

### Obtaining a TLS Certificate

```bash
sudo apt install certbot python3-certbot-nginx
sudo certbot --nginx -d docs.example.com
```

---

## Automated Deployment with GitHub Actions

The `.github/workflows/main.yml` workflow already deploys the site to GitHub
Pages automatically on every push to `master`.

To additionally deploy to your own server, add a deploy step to the workflow
(using a self-hosted runner or SSH action) that calls:

```bash
sudo SITE_DIR=/var/www/docs ./scripts/ops-toolkit.sh deploy
```

---

## Scheduling Automated Backups

Add a cron job to run nightly backups:

```bash
sudo crontab -e
```

```cron
# Daily backup at 02:00
0 2 * * * BACKUP_PASSPHRASE=your-passphrase /opt/docs/scripts/ops-toolkit.sh backup >> /var/log/ops-toolkit/cron.log 2>&1
```

---

## Repository Layout (scripts/)

```
scripts/
├── ops-toolkit.sh          # Main operations toolkit (this script)
└── nginx/
    └── docs-site.conf      # Nginx server block configuration
```

---

## Requirements

The toolkit auto-installs missing packages via `apt-get`.  
Manual prerequisites on a fresh Ubuntu/Debian server:

```bash
sudo apt update
sudo apt install -y git nginx python3 python3-pip curl bc openssl
```
