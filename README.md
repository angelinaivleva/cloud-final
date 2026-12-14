# ci-angelina-ivleva-0834: IT Helpdesk Tickets platform on AWS

CSS4005 Cloud Infrastructure Construction, final project (Narxoz University), Angelina Ivleva.
A production-shaped platform for a small helpdesk-ticket API: **k3s across two AZs
behind an ALB, self-hosted PostgreSQL primary/replica + ClickHouse on VMs,
everything in Terraform, secrets in SSM, CI/CD with security gates, Prometheus/Grafana/Loki,
backups that meet RPO 1 h / RTO 30 min, inside a $40/month budget.**

Report: [REPORT.md](REPORT.md) · Architecture: [docs/architecture.md](docs/architecture.md) ·
ADRs: [docs/adr](docs/adr) · Runbooks: [docs/runbooks.md](docs/runbooks.md) · **Step-by-step deploy guide: [docs/DEPLOY_GUIDE.md](docs/DEPLOY_GUIDE.md)**

## My variant (applied everywhere)
| Field | Value | Applied in |
|---|---|---|
| theme | IT helpdesk tickets | `k8s/app/configmap.yaml` (`APP_NAME`), DB `helpdesk` |
| resource_prefix | `ci-angelina-ivleva-0834` | `terraform/variables.tf` (`prefix`), every resource name/tag, k8s namespace + names |
| vpc_cidr | `10.170.0.0/16` | `terraform/variables.tf`, `terraform/modules/network` |
| traffic_pattern | spiky | `k8s/app/hpa.yaml` (fast up / slow down), ASG target tracking, `ops/load-test.js` |
| rpo / rto | 1 h / 30 min | WAL archive ≤5 min + replica, hourly incr; `ops/db-failover.sh`, `ops/db-restore-drill.sh` |
| monthly_budget_usd | 40 | `terraform/modules/monitoring` (AWS Budget), `ops/pause.sh` |
| db_engine | PostgreSQL 18 (self-hosted VMs) | `terraform/modules/database`, `terraform/templates/postgres.sh.tftpl` |
| clickhouse_required | yes | `terraform/modules/clickhouse`, `CLICKHOUSE_URL` secret |
| cluster | managed-k8s-if-credits → **k3s on autoscaled VMs** | `terraform/modules/k3s`, [ADR 0001](docs/adr/0001-k3s-on-autoscaled-vms-instead-of-eks.md) |
| hpa_cpu_target | 50 % | `k8s/app/hpa.yaml`, ASG target tracking |
| password policy | min 15 + symbol | PostgreSQL credcheck, ClickHouse `password_complexity`, `PASSWORD_MIN_LENGTH=15`, CI job `password-policy` |
| alerts | CPU > 60 %, 5xx > 20/min | `terraform/modules/monitoring`, `k8s/app/prometheusrule.yaml` |
| backup_retention_days | 14 | pgBackRest, S3 lifecycle, DLM snapshots, etcd snapshots |

## Repository layout
```
app/                 FastAPI service (template) + presigned-URL endpoint, SQL roles
terraform/           root stack + modules: network security storage iam k3s database clickhouse edge monitoring
terraform/bootstrap  remote-state bucket (versioned, encrypted, TLS-only)
terraform/templates  cloud-init / startup scripts (hardening, k3s, PostgreSQL, ClickHouse)
k8s/app              Deployment, Service, Ingress, HPA, PDB, NetworkPolicy, ExternalSecret, alerts
k8s/platform         External Secrets, kube-prometheus-stack, Loki, Alloy, node termination handler, dashboards
ops/                 up/down/pause, deploy/rollback, failover, restore drill, zone drill, load test, evidence
docs/                architecture, ADRs, runbooks
.github/workflows    ci-cd (checks → build → push → deploy → smoke → rollback), rollback
```

## Quick start (AWS)
Prerequisites: AWS CLI v2 with admin credentials for the first apply, Terraform ≥ 1.10, jq, kustomize.
```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars   # set alert_email
ops/up.sh                       # state bucket, SSM secrets, terraform apply (~15 min)
# GitHub → Settings → Environments → production: vars AWS_DEPLOY_ROLE_ARN (terraform output
#   github_deploy_role_arn), AWS_REGION=eu-central-1, APP_URL (terraform output app_url)
git push origin main            # CI builds, scans, pushes and deploys
ops/collect-evidence.sh         # outputs for the report
ops/pause.sh                    # stop paying for compute between sessions
ops/down.sh                     # destroy + leftover check
```

---

# Template documentation (app)

## What the app does

- Stores **items** (title, description) in a relational database:
  **PostgreSQL** or **MySQL**.
- Stores **attachments** in object storage: a local folder, **Amazon S3** or
  **Google Cloud Storage**.
- Optionally records every write as an event in **ClickHouse** (analytics).
- Exposes **health checks**, **Prometheus metrics** and **JSON logs**.
- Has a **password policy checker** you can use in your security checks.

## Run it locally (5 minutes)

You need Docker with Compose.

```bash
cp .env.example .env            # edit the values; never commit .env
docker compose up --build       # app + PostgreSQL
curl localhost:8000/readyz      # {"ready":true,...}
curl -X POST localhost:8000/api/items -H 'content-type: application/json' -d '{"title":"hello"}'
```

Other local setups:

```bash
# MySQL instead of PostgreSQL: switch DB_URL in .env to the mysql line, then
docker compose --profile mysql up --build
# ClickHouse analytics: uncomment CLICKHOUSE_URL in .env, then
docker compose --profile clickhouse up --build
# Prometheus (:9090) + Grafana (:3000, admin / GRAFANA_ADMIN_PASSWORD) with a ready dashboard
docker compose --profile monitoring up --build
# Port already taken on your machine? APP_PORT=8080 GRAFANA_PORT=3300 docker compose ...
```

Run the tests and the linter without Docker:

```bash
make venv && make test && make lint
```

## Configuration (environment variables)

Every setting is an environment variable. **Any secret can instead be read from
a file**: set `NAME_FILE=/path/to/file` (this is how Kubernetes and Docker
secrets are mounted).

| Variable | Required | Example / default | Meaning |
|---|---|---|---|
| `SECRET_KEY` | **yes** | 48 random chars | App secret. The app refuses to start if it's missing or shorter than 32 characters. |
| `DB_URL` | **yes** | `postgresql+psycopg://app_rw:${DB_PASSWORD}@db:5432/campus` | Database. Use `mysql+pymysql://...` for MySQL. |
| `DB_PASSWORD` | if `DB_URL` has `${DB_PASSWORD}` | from your secret manager | Filled into `DB_URL` and URL-encoded by the app. |
| `CLICKHOUSE_URL` | no | `clickhouse://analytics:PW@clickhouse:8123/campus` | Enables the ClickHouse events table. |
| `STORAGE_BACKEND` | no | `local` · `s3` · `gcs` | Where attachments go. |
| `BUCKET` | for s3/gcs | `ivanov-230103-files` | Bucket name (or a folder for `local`). |
| `APP_NAME` | no | `campus-app` | Shown on the home page. |
| `APP_OWNER` | no | `Ivanov Ivan (230103001)` | **Put your name and ID here.** Shown on `/` and `/info`. |
| `APP_VERSION`, `GIT_SHA` | no | set by your CI | Shown on `/info`; useful to prove which release is running. |
| `LOG_LEVEL`, `LOG_FORMAT` | no | `INFO`, `json` | Logging. Keep JSON in production. |
| `PASSWORD_MIN_LENGTH` | no | `12` | Used by the password checker. |

Cloud credentials are **not** configured here. boto3 (AWS) and
google-cloud-storage (GCP) use their default credential chains: an instance
role or service account in the cloud, `AWS_ENDPOINT_URL` for local emulators.
Never put access keys in the image, the repo or `.env` files you commit.

## Endpoints

| Method & path | What it does |
|---|---|
| `GET /` | HTML page with app name, owner, version and the host that served it |
| `GET /info` | JSON: version, git sha, hostname, db engine, storage backend |
| `GET /healthz` | Liveness: the process is up (no dependencies checked) |
| `GET /readyz` | Readiness: database and storage reachable, else **503** |
| `GET /metrics` | Prometheus: `http_requests_total`, `http_request_duration_seconds`, `items_total`, `db_up` |
| `GET/POST /api/items` | List (with `limit`, `offset`) / create items |
| `GET/PUT/DELETE /api/items/{id}` | Read / update / delete one item |
| `POST/GET /api/items/{id}/attachment` | Upload / download a file (multipart field `file`, max 10 MB) |
| `POST /api/admin/check-password` | `{"password": "..."}` → which policy rules pass |

Interactive API docs: `http://localhost:8000/docs`.

## What's in the repo

```
app/                 the service (FastAPI, SQLAlchemy, prometheus-client)
app/sql/             EXAMPLE least-privilege roles for PostgreSQL / MySQL, ClickHouse DDL
tests/               pytest suite (uses SQLite, no services needed)
Dockerfile           multi-stage, non-root, with HEALTHCHECK
compose.yaml         LOCAL development only
deploy/local/        Prometheus + Grafana config for the local monitoring profile
.github/workflows/   ci.yml: lint + tests only
```

## What is deliberately left for you

The template stops at "runs on my laptop". Your project adds, depending on your
course and variant:

- **Infrastructure as code** (Terraform) for your cloud: AWS **or** GCP.
- **Networking**: your own VPC, subnets and firewall rules; the database is
  never reachable from the internet.
- **Orchestration**: Kubernetes manifests or a Helm chart (Deployment,
  Service, Ingress, probes using `/healthz` and `/readyz`, resource limits,
  autoscaling), or the platform your variant requires.
- **Database**: your own PostgreSQL / MySQL (and ClickHouse if your variant
  has it) with separate roles (`admin`, `app_rw`, `app_ro`), a password policy
  and backups. Start from `app/sql/`, then harden it.
- **Secrets**: a cloud secret manager (AWS Secrets Manager / SSM Parameter
  Store, or GCP Secret Manager), delivered to the app as env vars or files.
- **CI/CD**: extend `ci.yml` with image build, security checks (secret scan,
  image scan, dependency audit, password policy), push to a registry, deploy
  and rollback.
- **Monitoring and logging**: scrape `/metrics`, dashboards, alert rules,
  central collection of the JSON logs.

Keep the app code mostly as it is: you're graded on how you build, ship, secure
and run it, not on new features.

## What I learned
- **Size the control plane for peak, not idle:** the 2 GB k3s server ran out of memory under deploys and load; resizing to 4 GB fixed it.
- **Spot capacity can disappear:** one instance type in one zone is not enough for spiky traffic; use several spot pools and keep N+1 nodes.
- **Drills find real bugs:** the node/zone drills led to soft zone spreading and 30 s tolerations; the DB drills proved RTO (failover 15 s, restore 59 s).
- **Everything as code pays off:** after a broken NAT image the whole platform was destroyed and rebuilt from this repository with one command.
- **Small details break automation:** SSM runs `/bin/sh`, Postgres needs `include_dir`, and GitHub OIDC can use an immutable-id subject.

Demo video: https://youtu.be/MycS0mPW-7A · Release: `final`
