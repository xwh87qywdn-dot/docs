# Security Hardening Audit

This page documents the security hardening audit framework for the Linux server, GitHub repository, Nginx web server, and MkDocs deployment that powers this documentation site.

!!! warning "Before making changes"
    Do not change SSH settings before confirming key-based access works. Do not enable the firewall without explicitly allowing SSH first. Do not rotate or remove secrets before updating dependent services. Do not restart Nginx before syntax validation.

---

## Scope

| Item | Description |
|------|-------------|
| **Mode** | Audit |
| **Scope** | Linux Server · GitHub · Nginx · MkDocs Deployment · Company Systems |
| **Priority** | High |

---

## Layer 1 — Current State

Before hardening, collect the current state of each component.

| Component | Status | Command |
|-----------|--------|---------|
| Server | Unknown | `hostname && whoami && uptime` |
| Repository | Unknown | `git remote -v && git branch && git status` |
| Nginx | Unknown | `sudo systemctl status nginx --no-pager` |
| SSH | Unknown | `sudo systemctl status ssh --no-pager` |
| Site | Unknown | `curl -I http://127.0.0.1` |

---

## Layer 2 — Risk Areas

The following risks are evaluated during the audit:

- Improper file permissions
- Public-facing services without firewall rules
- Plaintext secrets in repository or git history
- Weak SSH policies
- Missing backup validation
- Unmonitored logs
- Missing branch protection rules
- Excessive sudo permissions

---

## Layer 3 — Action Plan

1. Collect current server, service, repository, and network state
2. Review repository visibility, collaborators, branch protection, and secrets handling
3. Review SSH, sudo, firewall, and exposed ports
4. Review Nginx configuration, TLS status, and public site behaviour
5. Review logs, backups, and recovery readiness

---

## Layer 4 — Data Collection Commands

Run the following commands and capture the output for analysis.

### Server identity and uptime

```bash
hostname && whoami && uptime
```

### Service status

```bash
sudo systemctl status ssh --no-pager
sudo systemctl status nginx --no-pager
```

### Open ports

```bash
sudo ss -tulnp | grep -E ':22|:80|:443' || true
```

### Firewall rules

```bash
sudo ufw status verbose || sudo iptables -S
```

### Repository state

```bash
cd <REPO_PATH>
git remote -v
git branch
git status
```

---

## Layer 5 — Validation Checks

### Nginx configuration syntax

```bash
sudo nginx -t
```

### HTTP/HTTPS connectivity

```bash
curl -I http://127.0.0.1
curl -I https://<DOMAIN>
```

### SSH hardening settings

```bash
sudo grep -E 'PasswordAuthentication|PermitRootLogin' /etc/ssh/sshd_config
```

Expected values:

```
PasswordAuthentication no
PermitRootLogin no
```

---

## Layer 6 — Log Inspection

### Authentication log (last 50 lines)

```bash
sudo tail -n 50 /var/log/auth.log
```

### Nginx error log (last 50 lines)

```bash
sudo tail -n 50 /var/log/nginx/error.log
```

---

## Layer 7 — Warnings and Cautions

!!! danger "Critical cautions — read before proceeding"
    - **SSH**: Confirm key-based authentication works before modifying `sshd_config`. Locking yourself out of SSH requires physical or console access.
    - **Firewall**: Always add an explicit allow rule for port 22 (SSH) before activating `ufw` or applying `iptables` rules.
    - **Secrets**: Never rotate or remove a secret before updating every service that depends on it. Coordinate secret rotation with deployments.
    - **Nginx**: Always run `sudo nginx -t` and confirm the syntax check passes before running `sudo systemctl reload nginx` or `sudo systemctl restart nginx`.

---

## Layer 8 — Required Inputs

The following values must be confirmed or collected before the hardening block can be applied:

| Input | Description |
|-------|-------------|
| `REPO_PATH` | Absolute path to the cloned repository on the server |
| `repo_visibility` | Public or private (GitHub repository settings) |
| `github_collaborators` | List of users/teams with write or admin access |
| `branch_protection_status` | Whether branch protection rules are enabled on `master` / `main` |
| `nginx_server_block_path` | Path to the active Nginx server block (e.g. `/etc/nginx/sites-enabled/docs`) |
| `tls_certificate_status` | Certificate issuer, expiry date, and auto-renewal status |
| `allowed_admin_ips` | IP addresses permitted to access SSH and admin endpoints |
| `backup_location` | Path or remote target where backups are stored |
| `backup_schedule` | Cron schedule or service responsible for backups |

---

## Layer 9 — Next Steps

1. Run the commands in [Layer 4](#layer-4-data-collection-commands) and collect all output.
2. Fill in the missing inputs listed in [Layer 8](#layer-8-required-inputs).
3. Send the collected output and filled inputs back to build a precise hardening configuration block.
4. Apply hardening changes incrementally, validating each layer before proceeding to the next.
5. Re-run the validation checks in [Layer 5](#layer-5-validation-checks) after each change.
