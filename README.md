# notiref-iac

AWS infrastructure for NotiRef.app (CloudFormation): one Graviton EC2 host running the PRODUCTION
(`srv.notiref.app`) and DEVELOPMENT (`srv-dev.notiref.app`) Laravel APIs with PostgreSQL 18, behind Cloudflare.

```sh
./deploy.sh      # deploys everything; run it again after any change
```

Set `AdminEmail` in [infrastructure/parameters/production.params](infrastructure/parameters/production.params) first.
Documentation: **[infrastructure/README.md](infrastructure/README.md)**.
Deployment diagram: [infrastructure/diagrams/notiref-deployment.drawio](infrastructure/diagrams/notiref-deployment.drawio) (open with draw.io / diagrams.net).
