---
title: Security Hardening Guide
---

# Security Hardening Guide

This guide covers the security audit and hardening checklist for the Webhook.site open-source deployment stack, including Linux server, SSH, Nginx, GitHub repository, and monitoring.

!!! warning
    Read all warnings in the [Warnings](#warnings) section before applying any changes.
    In particular, **always confirm key-based SSH access works before disabling password authentication**, and **always allow SSH before enabling a firewall**.

---

## Layer 1 – State Assessment

Before making any changes, collect the current state of the server and services.

```bash
# Basic server info
hostname && whoami && uptime

# SSH and Nginx service status
sudo systemctl status ssh --no-pager
sudo systemctl status nginx --no-pager

# Open ports
sudo ss -tulnp | grep -E ':22|:80|:443' || true

# Firewall rules
sudo ufw status verbose || sudo iptables -S

# Repository status
cd <REPO_PATH> && git remote -v && git branch && git status
```

---

## Layer 2 – Risk Assessment

The following risks are commonly found in Linux + Nginx + MkDocs deployments and should be evaluated:

| Risk | Description |
|------|-------------|
| Improper file permissions | World-readable config files, weak ownership on web root |
| Exposed services without firewall | Ports open to the public without need |
| Plaintext secrets in repo or history | API keys, tokens, or passwords committed to git |
| Weak SSH policies | Password auth enabled, root login allowed |
| Missing backup validation | Backups exist but are never tested for restore |
| Unmonitored logs | No alerting on auth failures or Nginx errors |
| Missing branch protection | Direct pushes to `master` without review |
| Excessive sudo permissions | Users or service accounts with unrestricted `sudo` |

---

## Layer 3 – Action Plan

1. Collect current server, service, repo, and network state (Layer 1 commands).
2. Review repository visibility, collaborators, branch protection, and secrets handling.
3. Review SSH configuration, sudo permissions, firewall rules, and exposed ports.
4. Review Nginx configuration, TLS certificate status, and public-facing site behavior.
5. Review logs, backups, and recovery readiness.

---

## Layer 4 – Hardening Steps

### SSH

```bash
# Check current SSH settings
sudo grep -E 'PasswordAuthentication|PermitRootLogin' /etc/ssh/sshd_config
```

Recommended `/etc/ssh/sshd_config` settings (apply only after confirming key-based access works):

```
PasswordAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
```

After editing, reload SSH:

```bash
sudo systemctl reload ssh
```

### Firewall

!!! danger
    Always allow SSH **before** enabling the firewall to avoid locking yourself out.

```bash
# Allow SSH, HTTP, and HTTPS; enable UFW
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw enable
sudo ufw status verbose
```

### Sudo Permissions

Review who has passwordless or unrestricted sudo access:

```bash
sudo cat /etc/sudoers
sudo ls /etc/sudoers.d/
```

Restrict service accounts (e.g. `www-data`) to only the commands they need.

### File Permissions

```bash
# Web root should not be world-writable
find /var/www -type f -perm /o+w
find /var/www -type d -perm /o+w

# Config files should not be world-readable
ls -la /etc/nginx/sites-available/
```

---

## Layer 5 – Nginx Validation

### Syntax Check

```bash
sudo nginx -t
```

### Connectivity Check

```bash
curl -I http://127.0.0.1
curl -I https://<YOUR_DOMAIN>
```

### Security Headers

Add the following to your Nginx server block to improve security posture:

```nginx
server {
    # ... existing config ...

    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;

    # Hide Nginx version
    server_tokens off;
}
```

### TLS / HTTPS

Use [Certbot](https://certbot.eff.org/) to obtain and auto-renew a free Let's Encrypt certificate:

```bash
sudo apt install certbot python3-certbot-nginx
sudo certbot --nginx -d <YOUR_DOMAIN>
```

---

## Layer 6 – GitHub Repository Security

### Repository Settings

- Set repository visibility appropriately (private for internal tools).
- Remove collaborators who no longer need access.
- Enable **branch protection** on `master` / `main`:
    - Require pull request reviews before merging.
    - Require status checks to pass before merging.
    - Disallow force pushes and deletions.

### Secrets Handling

- Never commit secrets, API keys, or passwords to the repository.
- Use [GitHub Secrets](https://docs.github.com/en/actions/security-guides/encrypted-secrets) for CI/CD credentials.
- Rotate any secrets that were previously exposed in the git history.
- Scan history for exposed secrets:

```bash
git log --all --full-history -p | grep -iE '(password|secret|token|api_key)\s*='
```

### CI/CD Workflow Hardening

- Pin GitHub Actions to a specific commit SHA rather than a mutable tag when possible.
- Use `permissions` blocks in workflow files to limit the token scope (principle of least privilege):

```yaml
permissions:
  contents: write
```

- Review third-party actions used in workflows for supply-chain risk.

---

## Layer 7 – Log Review

### Authentication Logs

```bash
sudo tail -n 50 /var/log/auth.log
```

Look for repeated failed logins, unexpected `sudo` usage, and logins from unknown IPs.

### Nginx Error Logs

```bash
sudo tail -n 50 /var/log/nginx/error.log
```

Look for upstream errors, permission-denied messages, and repeated 4xx/5xx entries.

### Log Rotation

Ensure `/etc/logrotate.d/nginx` and `/etc/logrotate.d/rsyslog` are configured so logs do not grow unbounded.

---

## Layer 8 – Backups and Recovery

- Verify that automated backups are running on schedule.
- Periodically restore from backup into a test environment to validate integrity.
- Store backups off-site or in a separate cloud region from the primary server.
- Document the recovery procedure and estimated recovery time objective (RTO).

---

## Warnings

!!! danger "Before changing SSH settings"
    Confirm that key-based SSH authentication is working in a second terminal **before** disabling `PasswordAuthentication`.

!!! danger "Before enabling the firewall"
    Explicitly allow port 22 (SSH) before running `ufw enable`, or you will be locked out of the server.

!!! warning "Before rotating or removing secrets"
    Update all dependent services to use the new secret before removing the old one.

!!! warning "Before restarting Nginx"
    Always run `sudo nginx -t` to verify the configuration syntax is valid before restarting.

---

## Missing Inputs Checklist

When applying this guide, you will need to supply the following site-specific values:

- `<REPO_PATH>` – Absolute path to the repository on the server
- Repository visibility setting (public / private)
- List of current GitHub collaborators
- Branch protection status for `master` / `main`
- Path to the Nginx server block configuration file
- TLS certificate status and expiry date
- Allowed admin IP ranges for firewall rules
- Backup storage location and schedule
