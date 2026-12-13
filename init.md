# NOTIREF.APP — AWS PRODUCTION INFRASTRUCTURE

## Objective

Design and implement a secure, low-cost, production-ready AWS infrastructure for NotiRef.app using AWS CloudFormation.

The infrastructure must host two independent Laravel APIs (PRODUCTION and DEVELOPMENT), each with its own PostgreSQL database, on a single EC2 instance.

Cloudflare manages DNS, HTTPS at the edge, and reverse proxying.

CloudFormation must be the source of truth for AWS infrastructure. Infrastructure must be reproducible and maintainable.

Do not deploy or create AWS resources without my explicit approval.

remove the init.md file after you create the cloudformation script.

Generate a read me, with a quick start section at the beggining, and document all the infra. dont complicate things unecessarly.

Make this script re-runnable and non-destructive if we update and re-run our cloudformation script. The goal is to be able to modify and deploy infra changes without impact on the existing.

---

# 1. AWS REGION AND INITIAL CONFIGURATION

AWS Region: `us-east-1`

Initial EC2 configuration:

- Instance type: `t4g.small`
- Architecture: ARM64 / AWS Graviton
- Operating system: Ubuntu 24.04 LTS ARM64
- Root EBS volume: 30 GB gp3
- Encryption: Enabled
- Public IPv4: Elastic IP
- EC2 instance profile: IAM role with least-privilege permissions

Make the instance type and EBS volume size configurable through CloudFormation parameters so I can scale vertically later.

The infrastructure must support upgrading from t4g.small to t4g.medium, t4g.large or another compatible instance type without redesigning the architecture.

Do not introduce unnecessary infrastructure.

Initially, do not use:
- RDS
- ECS / EKS
- Application Load Balancer
- NAT Gateway
- API Gateway
- Multiple EC2 instances

billing type : On demand.

---

# 2. APPLICATION ARCHITECTURE

Host two independent Laravel API deployments.

PRODUCTION:
- Domain: `srv.notiref.app`
- Directory: `/var/www/prod`
- Environment: production
- Database: notiref

DEVELOPMENT:
- Domain: `srv-dev.notiref.app`
- Directory: `/var/www/dev`
- Environment: development
- Database: notiref_dev

Both APIs run on the same EC2 instance but must remain logically isolated.

Use:
- Nginx
- PHP-FPM
- Separate Nginx virtual hosts
- Separate PHP-FPM pools where practical
- Separate Linux application users
- Separate application environment configurations
- Separate PostgreSQL database users
- Separate Laravel storage directories and permissions

Never use `php artisan serve`.

Nginx must serve only Laravel's `public` directories.

I want security ( cors ) however the api will be called from phones. dev can accept api requests from anywhere.

Do not allow DEVELOPMENT to access PRODUCTION database credentials or application files.

I will use cloudflare, so if we cam proxy something to void paying for a static ip address do it and document it.

---

# 3. PHP, COMPOSER AND NODE.JS

Install:

- A supported and security-patched PHP version compatible with the Laravel applications.
- PHP-FPM.
- Required Laravel PHP extensions.
- Composer from its official distribution, verifying its installer signature.

Composer is required for the initial deployment strategy.

Deployment commands should include:

`composer install --no-dev --prefer-dist --optimize-autoloader`

Also configure:

- `php artisan optimize`
- Appropriate Laravel cache configuration.
- Safe migration execution.
- Correct ownership and permissions.

Node.js and npm must NOT be installed on EC2 by default.

If frontend assets become necessary, build them outside EC2 and deploy the compiled artifacts.

Keep the deployment architecture compatible with future CI/CD deployment artifacts containing the Composer `vendor` directory and compiled frontend assets.


---

# 4. POSTGRESQL

Install PostgreSQL 18 using a trusted official PostgreSQL package repository.

Create two databases:

- notiref (production)
- notiref_dev

Create independent users:

- notiref_user
- notiref_user_dev

Requirements:

- Generate independent strong passwords.
- Use SCRAM-SHA-256 authentication.
- Listen on localhost only.
- Never expose TCP port 5432 publicly.
- Restrict each database user to its respective database.
- Do not use the PostgreSQL superuser for Laravel.
- Configure conservative memory settings suitable for 2 GB RAM.
- Enable PostgreSQL service recovery after reboot.
- Configure log rotation.
- Configure automated database backups to S3. ( dont use a paid service for that)
- Test database restoration.

Make PostgreSQL memory and connection settings configurable.

Ensure development data and credentials cannot access production resources.

---

# 5. CLOUDFLARE DNS AND SSL

Cloudflare is the public DNS provider and reverse proxy.

The following endpoints must be supported:

PRODUCTION:
`https://srv.notiref.app`

DEVELOPMENT:
`https://srv-dev.notiref.app`

Both hostnames will resolve to the EC2 Elastic IP through Cloudflare-proxied DNS records.

Configure Nginx to route requests based on the hostname.

## TLS requirements

Use Cloudflare Origin CA certificates.

Create a certificate covering:

- srv.notiref.app
- srv-dev.notiref.app

The certificate and private key must be stored in AWS Systems Manager Parameter Store as SecureString parameters ()

Parameter names:

- `/NOTIREF/SSL/ORIGIN_CERT`
- `/NOTIREF/SSL/ORIGIN_KEY`

The EC2 instance must retrieve them using its IAM role.

Requirements:

- Never place private keys in Git.
- Never put private keys directly in CloudFormation templates.
- Never expose private keys in logs.
- Store the certificate with root-only read permissions.
- Use TLS 1.2 or newer.
- Configure Nginx with secure TLS settings.
- Redirect HTTP to HTTPS where HTTP is enabled.
- Reject requests using unknown hostnames.
- Configure Cloudflare SSL/TLS mode to Full (strict).
- Never use Flexible SSL.

Use the Cloudflare Origin CA certificate only for the Cloudflare-to-origin connection. Document that direct browser access to the origin is not intended to be trusted.

## Cloudflare origin protection

The EC2 Security Group must restrict inbound HTTPS to official Cloudflare proxy IP ranges.

Do not expose SSH publicly.

Prefer AWS Systems Manager Session Manager for administrative access.

The Cloudflare IP ranges must be obtained from Cloudflare's official published IP range source.

Implement a maintainable mechanism for updating Security Group rules when Cloudflare changes its IP ranges.

Document the update process.

Do not assume Cloudflare proxying alone prevents direct-origin access.

---

# 6. AWS SECURITY GROUP

Apply least privilege.

Inbound rules:

- TCP 443: Cloudflare IPv4 and IPv6 ranges only.
- TCP 80: Closed by default.
- TCP 22: accessible only through cloudshell.
- TCP 5432: Never publicly accessible.
- All other inbound ports: Denied.

Do not use `0.0.0.0/0` or `::/0` for administrative or database access.

Configure appropriate outbound rules.

Document every required exception.

---

# 7. SECRETS MANAGEMENT

Use AWS Systems Manager Parameter Store with SecureString and AWS KMS encryption.

Store:

- PRODUCTION_DB_PASSWORD
- DEVELOPMENT_DB_PASSWORD
- Cloudflare origin certificate
- Cloudflare origin private key
- Any other required application secrets.

Requirements:

- Never commit secrets to Git.
- Never hardcode passwords in CloudFormation templates.
- Never print secrets in deployment output.
- Never expose secrets in CloudFormation outputs.
- Use least-privilege IAM access.
- Keep production and development secrets isolated.
- Support secret rotation.

Laravel must receive its standard environment variable names:

- APP_ENV
- APP_DEBUG
- APP_KEY
- DB_CONNECTION
- DB_HOST
- DB_PORT
- DB_DATABASE
- DB_USERNAME
- DB_PASSWORD

Important: Do not rename mandatory Laravel environment variables.

Use uppercase names for infrastructure parameters, database names, database users, configuration variables and deployment-level environment identifiers.

---

# 8. LARAVEL CONFIGURATION

PRODUCTION:

- APP_ENV=production
- APP_DEBUG=false
- APP_URL=https://srv.notiref.app
- Production database credentials only.

DEVELOPMENT:

- APP_ENV=dev
- APP_DEBUG=true
- APP_URL=https://srv-dev.notiref.app
- Development database credentials only.

Generate independent APP_KEY values.

Configure:
- Trusted proxies for Cloudflare.
- Correct client IP detection.
- Separate CORS policies.
- API throttling.
- Secure error handling.
- Appropriate logging.
- Production-safe permissions.
- Separate PHP-FPM pools.
- Separate storage and cache directories.

Never trust arbitrary client-supplied forwarding headers.

Only trust forwarding headers from official Cloudflare proxy IP ranges.

---

# 9. BACKUPS AND RECOVERY

Create an S3 backup bucket.

Requirements:

- S3 server-side encryption.
- Block public access.
- Enable versioning where appropriate.
- Configure lifecycle and retention policies.
- Separate PRODUCTION and DEVELOPMENT backup prefixes.
- Use IAM instance roles.
- Never store backup credentials on EC2.

Automate PostgreSQL backups using systemd timers or cron.

Provide:
- Backup script.
- Restore script.
- Backup verification.
- Documented recovery procedure.

Backups must be stored outside the EC2 instance.

Do not consider a backup successful until its integrity has been verified.

---

# 10. SECURITY HARDENING AND VULNERABILITY MANAGEMENT

Security is a primary requirement.

No system can guarantee zero unknown zero-day vulnerabilities. The goal is to minimize exposure, detect known vulnerabilities and respond quickly to new disclosures.

## Operating system

- Use the latest patched Ubuntu 24.04 LTS ARM64 AMI available at deployment time.
- Configure unattended security updates.
- Configure daily security update checks.
- Implement controlled reboots when required.
- Keep OpenSSL, Nginx, PHP and PostgreSQL patched.
- Remove unnecessary packages and services.
- Configure secure filesystem permissions.
- Configure log rotation.
- Enable appropriate kernel security settings.

## Application dependencies

- Run `composer audit` before deployment.
- Reject deployments with unresolved critical vulnerabilities.
- Review high-severity findings.
- Pin dependencies.
- Verify package sources.
- Avoid abandoned dependencies.
- Generate an SBOM.

If npm is introduced later, run `npm audit` as part of the build pipeline.

## Infrastructure security

- Validate CloudFormation templates with cfn-lint.
- Scan templates using Checkov or cfn-nag.
- Enable AWS Inspector EC2 vulnerability assessments where appropriate.
- Configure CloudWatch monitoring and alarms.
- Use IAM least privilege.
- Use Systems Manager Session Manager.
- Do not expose PostgreSQL.
- Enforce HTTPS.
- Restrict direct-origin access.
- Never expose production debug information.

## Incident response

Document procedures for:
- Critical vulnerability detection.
- Emergency security updates.
- Application rollback.
- Database recovery.
- Compromised credential rotation.
- EC2 replacement and restoration.

Never claim that the infrastructure is completely vulnerability-free.

---

# 11. MONITORING

Configure CloudWatch for:

- EC2 CPU utilization.
- EC2 status checks.
- Disk utilization.
- Memory utilization using the CloudWatch Agent.
- PostgreSQL service availability.
- Nginx availability.
- PHP-FPM availability.
- Backup success/failure.
- System logs and relevant application logs.

Keep monitoring costs low.

Configure alarms for important failures and resource exhaustion.

---

# 12. CLOUDFORMATION STRUCTURE

Use maintainable CloudFormation YAML templates.

Suggested structure:

`infrastructure/`

- `main.yaml`
- `parameters/`
- `templates/`
- `scripts/`
- `nginx/`
- `postgresql/`
- `systemd/`
- `security/`
- `README.md`

Use CloudFormation parameters for:

- AWS_REGION
- EC2_INSTANCE_TYPE
- EC2_KEY_PAIR (only if genuinely required)
- EBS_VOLUME_SIZE
- PRODUCTION_API_DOMAIN
- DEVELOPMENT_API_DOMAIN
- BACKUP_RETENTION_DAYS
- ADMIN_EMAIL
- SSM_PARAMETER_PREFIX

Use uppercase naming conventions for infrastructure configuration variables and database identifiers.

Keep CloudFormation resource logical IDs valid according to CloudFormation requirements.

Use CloudFormation outputs for:

- EC2_INSTANCE_ID
- EC2_ELASTIC_IP
- PRODUCTION_API_URL
- DEVELOPMENT_API_URL
- BACKUP_BUCKET_NAME
- SECURITY_GROUP_ID

Use CloudFormation intrinsic functions and references instead of hardcoded resource identifiers.

Design resources for safe stack updates and replacement.

Do not accidentally destroy the backup bucket or production data during normal stack updates.

---

# 13. DEPLOYMENT SCRIPTS

Provide scripts for:

- EC2 bootstrap.
- PostgreSQL initialization.
- Database and user creation.
- Laravel production deployment.
- Laravel development deployment.
- Laravel migration execution.
- PHP-FPM reload/restart.
- Nginx validation and reload.
- PostgreSQL backup.
- PostgreSQL restoration.
- Security update verification.
- Cloudflare IP range updates.
- Health checks.

Deployment must not overwrite existing `.env` files or production secrets.

Use atomic release deployment where practical.

Provide rollback support for application releases.

---

# 14. DOCUMENTATION

Create a complete README explaining:

1. Architecture.
2. AWS prerequisites.
3. Required IAM permissions.
4. CloudFormation deployment.
5. Parameter Store configuration.
6. Cloudflare Origin Certificate creation.
7. DNS configuration.
8. SSL Full (strict) configuration.
9. Application deployment.
10. Database backup and restoration.
11. Security updates.
12. Monitoring.
13. Scaling the EC2 instance.
14. Recovery after EC2 replacement.
15. Monthly cost estimate for us-east-1.

Clearly separate manual Cloudflare actions from CloudFormation-managed AWS resources.

---

# 15. IMPLEMENTATION PROCESS

Do not immediately start creating AWS resources.

First:

1. Analyze the complete architecture.
2. Identify potential security and operational problems.
3. Identify missing information.
4. Propose the CloudFormation design.
5. Estimate the monthly AWS cost.
6. Explain all prerequisites.
7. Present the implementation plan.

Then implement the files locally.

Validate:
- CloudFormation syntax.
- CloudFormation resource dependencies.
- IAM policies.
- Security Group rules.
- Nginx configuration.
- PostgreSQL configuration.
- Shell scripts.
- Laravel deployment scripts.

Run available static security scanners.

Do not deploy the stack until I explicitly approve.

Do not invent application repository URLs, credentials, domain names or AWS account identifiers.

Ask for genuinely required missing information before implementation.

The final implementation must prioritize security, low cost, maintainability, reproducibility and production readiness.


Take into consideration legal requirments for data collection, storage and processing. ( Canada, USA and europe).