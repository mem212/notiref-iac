# NotiRef infrastructure

One EC2 server in AWS (us-east-1) running Nginx, PHP-FPM and PostgreSQL 18 for the two NotiRef
APIs and the admin app, behind Cloudflare:

| Environment | Domain | Code | Database / user |
|---|---|---|---|
| PRODUCTION | `srv.notiref.app` | `/var/www/prod` | `notiref` / `notiref_user` |
| DEVELOPMENT | `srv-dev.notiref.app` | `/var/www/dev` | `notiref_dev` / `notiref_user_dev` |
| ADMIN (notiref-admin) | `admin.notiref.app` | `/var/www/admin` | `notiref` / `notiref_user` (production) |
| ADMIN-DEV (notiref-admin) | `admin-dev.notiref.app` | `/var/www/admin-dev` | `notiref_dev` / `notiref_user_dev` (development) |

Deployment diagram: [diagrams/notiref-deployment.drawio](diagrams/notiref-deployment.drawio).

## Quick start

```sh
# Once: put your e-mail in infrastructure/parameters/production.params (AdminEmail=...)
./deploy.sh
```

Needs the AWS CLI v2 (credentials for the target account), `jq`, `openssl` and `curl`. Run it
again whenever this repository or the settings change: what is already done is skipped.

| Step | What happens |
|---|---|
| 1. Origin certificate | Stored from `secrets/origin.pem` + `secrets/origin-key.pem` if present |
| 2. AWS + server | SSH key pair (first run), CloudFormation stack, then the server configuration |
| 3. Health | Nginx, PHP-FPM, PostgreSQL (and each API once deployed) |

At the end it prints the server IP and the SSH command (see [SSH](#ssh)). Then, once, in Cloudflare:
1. **Origin certificate:** SSL/TLS → Origin Server → Create Certificate, hostnames
   `*.notiref.app` and `notiref.app` (covers srv, srv-dev, admin and admin-dev). Save them as `secrets/origin.pem` and
   `secrets/origin-key.pem` (git-ignored) and run `./deploy.sh` again. Until then Cloudflare
   answers 526.
2. **DNS:** four A records, `srv`, `srv-dev`, `admin` and `admin-dev`, pointing to the IP, **Proxied** (orange cloud).
   No AAAA records.
3. **SSL/TLS:** encryption mode **Full (strict)**, Always Use HTTPS on, minimum TLS 1.2.

Also confirm the "AWS Notification - Subscription Confirmation" e-mail, or alerts are not sent.

**Not in this repository:** the database schema (notiref-db) and the API code (notiref-app)
deploy themselves. Tools they can use: `scripts/local/load-schema.sh` (SQL into an empty
database) and `scripts/local/release.sh` / `/opt/notiref/bin/deploy-app.sh` (API releases).

## What is created

| Resource | Purpose | Monthly cost |
|---|---|---|
| EC2 t4g.micro (1 GB RAM + 2 GB swap), Ubuntu 24.04 ARM64, default VPC | the server | $6.13 |
| Disk gp3 15 GB, encrypted | system, code, PostgreSQL | $1.20 |
| Elastic IP | fixed address for Cloudflare | $3.65 (AWS bills every public IPv4) |
| 2 security groups | server: SSH (22) only from `notiref-cloudshell`, HTTPS (443) open (Nginx answers only Cloudflare); `notiref-cloudshell`: for the CloudShell VPC environment | free |
| S3 bucket | nightly database dumps (kept `BackupRetentionDays`, 7 by default) and the configuration bundle | cents |
| SNS topic `notiref-alerts` | e-mails for alarms and failed backups | free (1,000 e-mails/month) |
| 3 CloudWatch alarms | CPU > 85%, hardware failure (auto-recover), instance not responding (auto-reboot) | free (10 free alarms) |
| Budget `notiref-monthly` | e-mail at 80% / 100% of $20, stops the server at 150% ($30) | free |
| IAM role, Parameter Store | server permissions; origin certificate and stack settings | free |
| **Total** | | **about $11** |

Deleting the stack (turn off its termination protection first) removes everything except the
S3 bucket, which keeps the backups.

## Settings

Everything is in [`parameters/production.params`](parameters/production.params): e-mail, instance
type, disk size, domains, backup retention, budget, extra SSH source. Server tuning (PHP, PostgreSQL memory,
swap, backup time) is in [`config/notiref.conf`](config/notiref.conf). Change, then `./deploy.sh`.

**More memory:** set `Ec2InstanceType=t4g.small` (2 GB, +$6/month, still under the $20 budget)
and double the memory values in `config/notiref.conf`, then `./deploy.sh` (the server
restarts, a few minutes of downtime).

## SSH

SSH (port 22) is accepted **only from AWS CloudShell**, through a CloudShell *VPC environment*
(free). AWS publishes no IP range for CloudShell, so the server allows the security group
`notiref-cloudshell` (created by the stack) instead of an address. HTTPS (443) is open to
everyone; Nginx only answers Cloudflare.

Once, in the AWS console (us-east-1): **CloudShell → Actions → Create VPC environment**
- Name: `notiref`
- VPC: the default VPC · Subnet: any · Security group: **`notiref-cloudshell`**

Then, in that environment:
1. **Actions → Upload file** → `secrets/notiref-ssh.pem` (created by the first `./deploy.sh`;
   AWS shows a private key only once, so back it up). A VPC environment keeps no files between
   sessions: upload it each time.
2. Connect to the server's **private** IP (printed by `./deploy.sh`, output `Ec2PrivateIp`):
   ```sh
   chmod 600 notiref-ssh.pem
   ssh -i notiref-ssh.pem ubuntu@<Ec2PrivateIp>
   ```

Notes:
- Key-only login, no root login, no password.
- A CloudShell VPC environment has no internet access: it is only for reaching the server.
- To also allow another source (e.g. your office), set `SshAllowedCidr=203.0.113.10/32` in
  `production.params` and run `./deploy.sh`.
- Without SSH at all: `aws ssm start-session --target <Ec2InstanceId>` (Session Manager), or
  `scripts/local/run-on-instance.sh "<command>"`.
- PostgreSQL only listens on localhost: run `psql` on the server (`sudo -u postgres psql`).

## Application settings and secrets: not here

Everything the application uses (`.env`, `APP_KEY`, **database passwords**, mail, push, API
keys...) belongs to the web app: it is kept in its GitHub secrets and written by its GitHub
Actions deployment. This repository never creates, reads or changes any of it.

This repository only creates the two databases and their users, **without a password** (nobody
can log in until the web app sets one). The web app's deployment sets it, as root on the server:

```sh
printf '%s' "$DB_PASSWORD" | sudo /opt/notiref/bin/set-db-password.sh production   # or development
```

(the password is read from stdin: never on a command line, never logged). What the `.env` must
contain to match the server:

| | PRODUCTION | DEVELOPMENT | ADMIN |
|---|---|---|---|
| `.env` path | `/var/www/prod/shared/.env` | `/var/www/dev/shared/.env` | `/var/www/admin/shared/.env` |
| owner / mode | `root:notiref-prod` 0640 | `root:notiref-dev` 0640 | `root:notiref-admin` 0640 |
| `DB_HOST` / `DB_PORT` | `127.0.0.1` / `5432` | `127.0.0.1` / `5432` | `127.0.0.1` / `5432` |
| `DB_DATABASE` / `DB_USERNAME` | `notiref` / `notiref_user` | `notiref_dev` / `notiref_user_dev` | `notiref` / `notiref_user` |
| `APP_URL` | `https://srv.notiref.app` | `https://srv-dev.notiref.app` | `https://admin.notiref.app` |

Each app is deployed as a release folder: `/var/www/<dir>/releases/<id>` (code with `vendor/`
and, for the admin, the built `public/build/`), with `storage` and `.env` linked from
`/var/www/<dir>/shared`, then the `/var/www/<dir>/current` symlink switched to it. Nginx serves
`current/public` through the PHP-FPM pool `notiref-<dir>`, which runs as the Linux user
`notiref-<dir>`. The admin site redirects `/` to `/admin`.

Leave `TRUSTED_PROXIES` empty: Nginx already passes the real client IP (from Cloudflare only).

The only secret this repository stores is Nginx's Cloudflare origin certificate
(`/NOTIREF/SSL/ORIGIN_CERT`, `/NOTIREF/SSL/ORIGIN_KEY`, SecureString).

## Admin app deployment (GitHub Actions, no SSH)

The stack creates the GitHub OIDC provider (`CreateGithubOidcProvider=true`; set `false` if the
account already has one) and the role in the output `AdminDeployRoleArn`. Only the `production`
and `development` environments of `AdminGithubRepo` (`mem212/notiref-admin`) can assume it, for one hour, to:
upload/delete `s3://<bucket>/deploy/releases/admin/*`, write the SSM SecureString
`/NOTIREF/ADMIN/ENV` (and `deploy/releases/admin-dev/*`, `/NOTIREF/ADMIN_DEV/ENV` for admin-dev), run `AWS-RunShellScript` on this instance only, and read the command result.
The workflow and its GitHub settings are documented in notiref-admin (`deploy/README.md`).

## Backups

Every night at 03:15 UTC, each database is dumped (`pg_dump`), checked, and uploaded to
`s3://<bucket>/backups/<env>/`. S3 deletes dumps older than `BackupRetentionDays`. A failed
backup sends an e-mail.

```sh
# on the server (sudo)
/opt/notiref/bin/backup-db.sh all                                # backup now
/opt/notiref/bin/restore-db.sh production latest --check-only    # verify the latest backup
/opt/notiref/bin/restore-db.sh production latest                 # restore into a NEW database
/opt/notiref/bin/restore-db.sh production latest --replace --yes # replace the live database
```

A backup can only be restored into its own environment.

## Server layout

- Nginx: `/etc/nginx/notiref/` (sites `prod.conf`, `dev.conf`). TLS with the Cloudflare origin
  certificate; real client IP taken only from Cloudflare's ranges (refreshed on every
  `./deploy.sh`); requests from any other address are dropped; rate limit 20 req/s per IP.
- PHP-FPM 8.4: one pool and one Linux user per environment (`notiref-prod`, `notiref-dev`); each
  user can only read its own code and `.env`.
- PostgreSQL 18 (PGDG): localhost only, SCRAM passwords, each user can only connect to its own
  database.
- Security updates install automatically (reboot at 05:00 UTC when needed). PHP cannot reach the
  instance's AWS credentials (IMDS restricted to root).
- Scripts in `/opt/notiref/bin`, log in `/var/log/notiref/notiref.log`.

## Troubleshooting

- Run a command on the server without SSH: `scripts/local/run-on-instance.sh "<command>"`.
- Re-apply the whole configuration: `./deploy.sh` (or `sudo /opt/notiref/bin/provision.sh` on
  the server).
- Cloudflare 526: the origin certificate is not installed yet (Quick start, step 1).
- Cloudflare 521/522: server stopped (the budget stop?) or Nginx down: `health-check.sh`.
- Static checks before committing: `scripts/local/validate.sh` (needs `cfn-lint`, `checkov`, `shellcheck`).

## Privacy and legal (Canada, USA, EU)

*Engineering notes, not legal advice. Have the privacy policy and transfers reviewed by counsel.*

NotiRef processes subscribers' personal data: e-mail, name, time zone, device push tokens, IP
addresses in logs, and purchase records. Relevant laws:
- **EU:** GDPR.
- **Canada:** PIPEDA and Québec's Law 25.
- **USA:** CCPA/CPRA and other state privacy laws, plus state breach-notification laws.

**What this infrastructure provides:**
- **Security of processing** (GDPR art. 32, PIPEDA safeguards principle, Law 25, CCPA
  "reasonable security"):
  - encryption at rest (EBS, S3, Parameter Store) and in transit (TLS 1.2+ end to end, including
    Cloudflare to origin);
  - least privilege, environment isolation, automatic patching, alarms and nightly backups.
- **Data minimisation and retention:**
  - Logs stay on the server: Nginx and PostgreSQL logs 14 days, script logs 8 weeks. Nginx access logs omit query strings.
  - PostgreSQL logs never contain parameter values. Laravel logs identify users only by
    `public_id`.
  - Backups expire after `BackupRetentionDays`.
- **Right to erasure:** deleted accounts disappear from backups within `BackupRetentionDays`
  (7 days by default). State this period in the privacy policy, and do not restore an old
  backup without re-applying erasures since that date.
- **Environment separation:** production backups cannot be restored into development. Use
  synthetic or anonymized data in development: GDPR purpose limitation, Law 25.

**What you must do outside this repository:**
- **Location and transfers.** Data is stored in the USA (`us-east-1`) and proxied by Cloudflare
  globally.
  - **EU:** rely on the EU–US Data Privacy Framework (AWS and Cloudflare participate) or on the
    Standard Contractual Clauses included in their data processing addenda.
  - **Québec Law 25:** complete a **privacy impact assessment before transferring personal
    information outside Québec**.
  - **PIPEDA:** disclose the foreign processing in the privacy policy.
- **Contracts:** accept the AWS GDPR DPA (part of the AWS Service Terms) and the Cloudflare DPA.
  Keep a list of sub-processors: AWS, Cloudflare, Apple, Google, and your e-mail provider.
- **Records and governance:**
  - keep a GDPR art. 30 record of processing;
  - name a person responsible for privacy, as required by Law 25;
  - publish a privacy policy covering purposes, retention, rights and transfers;
  - handle access, correction, deletion and portability requests;
  - for CCPA, add "Do Not Sell/Share" handling if it ever applies.
- **Breach notification:**
  - **GDPR:** notify the supervisory authority within **72 hours**.
  - **PIPEDA:** report to the Privacy Commissioner and to affected individuals "as soon as
    feasible" when there is a real risk of significant harm, and keep a record of every breach
    for 24 months.
  - **Law 25:** notify the Commission d'accès à l'information and affected individuals promptly,
    and keep a breach register.
  - **US states:** deadlines vary, often 30–60 days.

  The server logs, CloudTrail (90 days of AWS management events, on by default) and the alert
  e-mails support these investigations.
