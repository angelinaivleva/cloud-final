# CSS4005 Final Project Report: ci-angelina-ivleva-0834 (IT Helpdesk Tickets)

## 0. Cover

| | |
|---|---|
| Student | Angelina Ivleva, s23069373 |
| Course / stream | CSS4005 Cloud Infrastructure Construction, CSS4005-ENG-1 |
| Track | AWS, own account (Free plan credits) |
| Region / zones | eu-central-1 (Frankfurt), eu-central-1a + eu-central-1b |
| Repository | https://github.com/angelinaivleva/cloud-final |
| Final commit / tag | tag `final` on `main` |
| Demo video | https://youtu.be/MycS0mPW-7A (4:23, subtitled; platform torn down after recording) |
| Submission date | 2026-12-14 |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | IT helpdesk tickets (items = tickets) | `k8s/app/configmap.yaml` `APP_NAME: "IT Helpdesk Tickets"`, DB name `helpdesk`, load test creates tickets. Figures A1–A2 |
| resource_prefix | `ci-angelina-ivleva-0834` | `terraform/variables.tf` `prefix` → every AWS name + `Project` tag (`default_tags`), k8s namespace and object names, SSM path `/ci-angelina-ivleva-0834/*`. Figure A11 (EC2 console filtered by tag) |
| vpc_cidr | `10.170.0.0/16` | `terraform/variables.tf` `vpc_cidr`, subnets via `cidrsubnet()` in `terraform/modules/network/main.tf` (table §3) |
| traffic_pattern | spiky | `k8s/app/hpa.yaml` behavior (scale-up 0 s window, +100 %/15 s; scale-down 300 s), ASG target tracking in `terraform/modules/k3s/main.tf`, spot capacity, `ops/load-test.js` (two spikes) |
| rpo | 1 h | WAL archived to S3 every ≤ 5 min (`archive_timeout = 300`), streaming replica, hourly incremental + daily full pgBackRest; alert `PostgresWalArchiveStale` > 3600 s |
| rto | 30 min | `ops/db-failover.sh` and `ops/db-restore-drill.sh` print the measured seconds vs 1800 s (§7) |
| monthly_budget_usd | 40 | `aws_budgets_budget` `ci-angelina-ivleva-0834-monthly-40usd` (50/80/100 % actual + 100 % forecast) in `terraform/modules/monitoring/main.tf`; `ops/pause.sh` |
| db_engine | PostgreSQL 18 (self-hosted) | `terraform/modules/database` (primary `pg-a` AZ a, replica `pg-b` AZ b), `terraform/templates/postgres.sh.tftpl` |
| clickhouse_required | yes | `terraform/modules/clickhouse` (VM in data-b), `CLICKHOUSE_URL` from External Secrets, `/info` → `"analytics": true` |
| cluster | managed-k8s-if-credits → k3s on autoscaled VMs | `terraform/modules/k3s` (server + agent ASG over 2 AZs), [ADR 0001](docs/adr/0001-k3s-on-autoscaled-vms-instead-of-eks.md) |
| hpa_cpu_target | 50 | `k8s/app/hpa.yaml` `averageUtilization: 50`; also the node ASG target value (`var.hpa_cpu_target`) |
| password_min_length | 15 | PostgreSQL `credcheck.password_min_length = 15`; ClickHouse `<password_complexity>` `.{15}`; app `PASSWORD_MIN_LENGTH: "15"`; CI `tests/test_variant_policy.py` |
| password_require_symbol | yes | `credcheck.password_min_special = 1`; ClickHouse rule `[^a-zA-Z0-9]`; app rule `has_symbol`; CI job `password-policy`; generator `ops/gen-password.py` |
| alert_cpu_pct | 60 | CloudWatch `ci-angelina-ivleva-0834-*-cpu-above-60` (each VM + agent ASG); Prometheus `NodeCpuAbove60` |
| alert_5xx_per_min | 20 | CloudWatch `ci-angelina-ivleva-0834-5xx-above-20-per-min` (target + ELB 5xx, 60 s sum); Prometheus `HelpdeskHigh5xxRate` |
| backup_retention_days | 14 | pgBackRest `repo1-retention-full=14`; S3 lifecycle on the backups bucket; DLM EBS snapshots `retain 14 DAYS`; k3s etcd snapshots 56 × 6 h; flow logs 14 d |

## 2. Architecture

### 2.1 Diagram
See [docs/architecture.md](docs/architecture.md) (Mermaid, rendered by GitHub).
Summary: users → **ALB** (public subnets in 2 AZs, HTTPS) → **NodePort 30080** on every
k3s node → **Traefik** → **helpdesk pods** (HPA 2–10). Pods talk to the **PostgreSQL primary**
(data-a) through `db-primary.ci-angelina-ivleva-0834.internal`, which streams to the **replica**
(data-b); events go to **ClickHouse** (data-b). Attachments are in S3, backups in a second
bucket, images in ECR, secrets in SSM Parameter Store, egress through a NAT instance,
monitoring with Prometheus/Alertmanager/Grafana/Loki inside the cluster plus CloudWatch
alarms and an AWS Budget → SNS → e-mail. CI/CD is GitHub Actions with OIDC.

Evidence: the Mermaid diagram in `docs/architecture.md` renders on GitHub; Figures A6–A11 show the built network.

### 2.2 Shared responsibility
| AWS is responsible for | I am responsible for |
|---|---|
| Data centres, hosts, hypervisor, AZ isolation | Guest OS patching and hardening on 7 VMs |
| EBS / S3 durability, KMS key storage | Encryption settings, bucket policies, Block Public Access |
| ALB availability and scaling, ACM | Listener/TLS policy, health checks, target registration |
| SSM, IAM, CloudWatch services | Least-privilege policies, secrets, alarms |
| (with RDS: patching, backups, Multi-AZ failover) | **Because the DB is self-hosted:** PostgreSQL install/upgrade, replication, pgBackRest backups, restore tests, failover, monitoring, password policy |
| (with EKS: control plane) | **Because k3s is self-hosted:** control-plane upgrades, etcd snapshots, node joining |

### 2.3 Architecture Decision Records
Six ADRs in [docs/adr](docs/adr), each with Context / Decision / Alternatives / Consequences:
1. [k3s on autoscaled VMs instead of EKS](docs/adr/0001-k3s-on-autoscaled-vms-instead-of-eks.md): EKS fee $73/month > $40 budget.
2. [Self-hosted PostgreSQL primary + replica + pgBackRest](docs/adr/0002-self-hosted-postgres-primary-replica-pgbackrest.md): RPO/RTO met without Patroni.
3. [3 tiers × 2 AZs with a NAT instance](docs/adr/0003-nat-instance-and-network-layout.md): $3.5 instead of $38–76/month.
4. [ALB → Traefik NodePort, TLS at the ALB](docs/adr/0004-alb-traefik-nodeport-and-tls.md).
5. [Secrets in SSM + External Secrets](docs/adr/0005-secrets-ssm-external-secrets.md): $0 vs Secrets Manager; pods read files.
6. [Graviton + spot, target tracking for spiky traffic](docs/adr/0006-graviton-spot-and-scaling-for-spiky-traffic.md).

## 3. Networking

### Subnet plan
| Tier | Zone | CIDR | Route table / default route |
|---|---|---|---|
| public | eu-central-1a | 10.170.0.0/24 | `ci-angelina-ivleva-0834-rt-public` → IGW |
| public | eu-central-1b | 10.170.1.0/24 | `…-rt-public` → IGW |
| app | eu-central-1a | 10.170.10.0/24 | `…-rt-private` → NAT instance ENI (egress only) |
| app | eu-central-1b | 10.170.11.0/24 | `…-rt-private` → NAT instance ENI |
| data | eu-central-1a | 10.170.20.0/24 | `…-rt-private` → NAT instance ENI |
| data | eu-central-1b | 10.170.21.0/24 | `…-rt-private` → NAT instance ENI |
S3 gateway endpoint on both route tables. No subnet maps public IPs automatically; only the NAT instance has one.

### Security groups (chained by reference)
| SG | Rule | Source | Port | Why |
|---|---|---|---|---|
| alb-sg | in | 0.0.0.0/0 | 443 | HTTPS for users |
| alb-sg | in | 0.0.0.0/0 | 80 | redirect to HTTPS only |
| alb-sg | out | node-sg | 30080 | only to Traefik |
| node-sg | in | **alb-sg** | 30080 | ALB → Traefik |
| node-sg | in | node-sg | all | k3s API 6443, kubelet, VXLAN, etcd between nodes |
| db-sg | in | **node-sg** | 5432, 9100, 9187 | app + Prometheus only |
| db-sg | in | db-sg | 5432 | replication |
| db-sg | out | 0.0.0.0/0 | 80, 443; VPC 53/123 udp | packages, SSM, S3; no other egress |
| ch-sg | in | **node-sg** | 8123, 9000, 9363, 9100 | app + Prometheus only |
| nat-sg | in | 10.170.0.0/16 | all | traffic to be NATed |
No rule anywhere opens port 22 (no SSH; SSM Session Manager).

### Second layer: NACLs
- public: allow 80/443 and ephemeral from anywhere, all from the VPC, **deny 22/3389 from the internet**.
- app: allow all from the VPC, ephemeral returns, **deny 22/3389 from the internet**.
- data: allow only from the app and data CIDRs, then **explicit DENY 5432, 8123, 9000 from 0.0.0.0/0**, then ephemeral returns.
Why: a mistake in one security group (e.g. 5432 from 0.0.0.0/0) is still blocked at the subnet boundary. Flow logs (REJECT) go to S3 for 14 days.

### Evidence that the DB is unreachable
`ops/check-db-unreachable.sh`: (1) DB VMs have no public IP; (2) laptop → ALB:5432 blocked;
(3) **public tier (NAT instance) → 10.170.20.10:5432 blocked** by db-sg; (4) app tier → open.
Evidence: Figures A8 and A10 (db-sg and data NACL); `ops/check-db-unreachable.sh` output recorded with the evidence script.

## 4. Compute, Linux and the Kubernetes cluster

**Launch templates + startup scripts** (`terraform/modules/*`, `terraform/templates/`):
`k3s-server`, `k3s-agent`, `pg_a`, `pg_b`, `clickhouse`; all Ubuntu 24.04 arm64 (latest AMI via SSM public parameter), IMDSv2 required, encrypted gp3 root, no key pair. A shared `hardening.sh` runs first on every VM: full upgrade + **unattended-upgrades**, **SSH daemon disabled**, kernel/network sysctls, AWS CLI. Secrets are fetched from SSM at boot (none in user-data). Services run as their own users (`postgres`, `clickhouse`, `prometheus`; pods as uid 10001).
Evidence: `ss -tulpn` on server and DB (`ops/collect-evidence.sh` → `open-ports-*.txt`), `systemctl is-active ssh` → inactive, SSM session screenshot.

**Cluster build:** k3s channel v1.33, server with embedded etcd + `secrets-encryption` + etcd snapshots to S3; agents in ASG `ci-angelina-ivleva-0834-k3s-agents` across both AZs; nodes labelled `topology.kubernetes.io/zone`.
Evidence: Figure A5 (`kubectl get nodes -L topology.kubernetes.io/zone`, nodes in eu-central-1a and 1b); Figure A4 (all VMs managed by SSM, nodes Ready).

**Workload** (`k8s/app`): Deployment `ci-angelina-ivleva-0834-helpdesk`, 2+ replicas, requests 100m/160Mi, limits 500m/320Mi, startup + liveness `/healthz`, readiness `/readyz`, non-root uid 10001, read-only root FS, all capabilities dropped, seccomp RuntimeDefault, namespace Pod Security `restricted`. `topologySpreadConstraints` by zone (DoNotSchedule) and host. Service (ClusterIP) → Ingress (traefik) → NodePort 30080 → ALB. ConfigMap for settings; the Secret is created by **External Secrets** from SSM and mounted as files. PDB `minAvailable: 1`, NetworkPolicy (only Traefik + Prometheus).

**HPA:** CPU 50 %, min 2 / max 10. Evidence: `k8s/app/hpa.yaml`; HPA scaled to 10 replicas during the load test (rollback output in Figure A34 shows 10 replicas).

**Rolling update and rollback:** `maxUnavailable 0, maxSurge 1`; CD waits for `rollout status` and runs `rollout undo` if pods never become Ready; manual `ops/rollback.sh`.
Evidence: Figure A34 (`rollout history` with CI change-causes, `rollout undo` to the previous revision).

**Node/zone failure drill:** `ops/zone-drill.sh node` and `ops/zone-drill.sh zone eu-central-1a` (probe every second during the drill).
| Drill | Pods rescheduled | Recovered after | Failed probes |
|---|---|---|---|
| kill one pod | yes (Deployment recreated it, other replica kept serving) | 21 s | 0 / 40 |
| terminate one agent (run right after the load test + a rollback of 10 replicas) | yes, all pods ended on the surviving agent | 676 s | 470 / 497 (**failed**) |
| lose AZ a agents | not run: no spot t4g.small capacity in eu-central-1a on the drill day (see §5) | — | — |

*Why the node drill failed.* It ran in the worst state: 10 HPA replicas from the load test were still being rolled back, a second spot agent was reclaimed during the drill, so one t4g.small agent had to carry every pod; pods restarted (liveness under CPU starvation) and the ALB saw few healthy targets. Lesson: the cluster has no headroom at N-1 with 2 small agents. Fixes: `agent_min = 3` (N+1), a PodDisruptionBudget + HPA `maxReplicas` sized to what N-1 nodes can hold, more spot pools, and the 30 s tolerations below. *Earlier attempt.* The first run coincided with a real spot interruption: NTH cordoned the node, and pods went *Pending* because the zone spread was `DoNotSchedule`. Fixes found by the drill: zone spread → `ScheduleAnyway` (keeps spreading when possible, never blocks scheduling), `not-ready`/`unreachable` tolerations 30 s (default 300 s) so pods leave a dead node in ~30 s, and the drill script now waits until the VM is really gone before it measures recovery.

## 5. Load balancing and auto scaling
- **ALB** `ci-angelina-ivleva-0834-alb`: listeners 443 (TLS 1.3 policy) and 80 → 301; target group `…-tg` HTTP:30080, health check `/readyz` every 10 s (2 healthy / 3 unhealthy), deregistration delay 30 s. Figures A12–A13 (listeners, healthy targets).
- **Pod scaling:** HPA as above; fast scale-up suits short spikes, 300 s scale-down keeps capacity warm for the next spike.
- **Node scaling:** ASG target tracking 50 % CPU, min 2 max 4, warm-up 180 s, 1 on-demand + spot, capacity rebalance, Node Termination Handler. Why for spiky: reacts automatically to unpredictable bursts; scheduled actions would be wrong for this pattern.
- **Load test** (`ops/load-test.sh`, k6, two spikes 5 → 150 and 5 → 250 req/s, 13 min): the run *failed* and taught the most. The 2 GB k3s server had run out of memory just before the test, so all ALB targets (NodePort on every node, routed through the server) were unhealthy and k6 saw ELB 502s (`http_req_failed` 100 %). The monitoring worked as designed: CloudWatch **CPU > 60 %** and **5xx > 20/min** alarms both went *In alarm* and e-mailed, then returned to *OK*; the agent ASG tried to scale out to 3 (target tracking) but spot capacity in 1a was missing. Fix: server resized to t4g.medium (`/readyz` 200 again), see §14. Figures A14–A17.
- **Load test, second run** (after the resize, same profile): 68 203 requests, **49.7 % succeeded**, median 8 ms, p95 2 s, avg 86 req/s. Base load and spike 1 were served; spike 2 (250 req/s, 50× base) saturated the two t4g.small agents while the ASG could not get spot capacity for a third node, so the ALB returned 5xx and both alarms fired again. HPA added pods up to the CPU available on the nodes. Conclusion: pod scaling and alerting work; node scaling for spiky load needs (a) more spot pools, (b) a warm minimum of 3 agents or a scheduled minimum before known peaks, (c) a lower HPA target so node scaling starts earlier. Figure A18 (k6 summary of the second run).
- **Finding: spot capacity.** During the load test the ASG activity shows repeated `UnfulfillableCapacity` for spot t4g.small in eu-central-1a, so both agents ran in 1b. The app stayed up (ALB + 2 replicas), but zone balance was lost. The ASG already allows t4g.small and t4g.medium; next step is more spot pools (m6g.medium, c7g.medium, m7g.medium) with `price-capacity-optimized` allocation, so the ASG can pick whatever pool has capacity.
- **Self-healing:** pod kill (ReplicaSet), agent termination (ASG + ELB health check), server/DB host failure (CloudWatch EC2 auto-recover alarms).
- **HTTPS:** ACM certificate; with no domain a self-signed cert is imported into ACM (browser warning accepted for the course; `domain_name` switches to a DNS-validated public cert).

## 6. Storage
| Bucket | Versioning | Lifecycle | Public access | Encryption |
|---|---|---|---|---|
| `ci-angelina-ivleva-0834-attachments` | on | STANDARD_IA after 30 d, noncurrent 30 d, abort MPU 1 d | all 4 blocks + ownership enforced + TLS-only policy | SSE-KMS (aws/s3) + bucket key |
| `ci-angelina-ivleva-0834-backups` | on | **expire 15 d** (pgBackRest prunes at 14), noncurrent 1 d | same | SSE-KMS + pgBackRest AES-256 |
| `ci-angelina-ivleva-0834-artifacts` | on | 30 d | same | SSE-KMS |
**Presigned URLs:** new endpoint `GET /api/items/{id}/attachment-url` returns a 300 s S3 URL. `ops/presign-demo.sh`: unsigned → 403, signed → 200, after expiry → 403. Figure A22.
**DB disks:** each DB/ClickHouse VM has a separate encrypted gp3 **data volume** (`/var/lib/postgresql`, `/var/lib/clickhouse`), tagged `Snapshot=ci-angelina-ivleva-0834-db`; **DLM** daily 03:00 UTC snapshots, retained **14 days**. Figure A23 (DLM policy, 14-day retention).

## 7. Self-hosted database
- **Engine:** PostgreSQL 18 (PGDG), primary `pg-a` 10.170.20.10 (eu-central-1a), replica `pg-b` 10.170.21.10 (eu-central-1b), streaming replication with physical slots, `hot_standby_feedback`, TLS required (`hostssl`). Replication state `streaming` shown by `ops/db-rejoin.sh` (Figure A24) and `pg_stat_replication` in the evidence script output.
- **ClickHouse** 10.170.21.20: the app writes one event per ticket create/update/delete/attach into `helpdesk.events` (user `analytics`); `analyst` is read-only. Query: `SELECT toStartOfHour(ts), action, count() …`.
- **Roles** (`app/sql/postgres_roles.sql`): `admin` (CREATEROLE, owns DB), `app_rw` (DML + CREATE in schema), `app_ro` (SELECT), plus `replicator`, `monitor`. Denied actions: `app_ro` INSERT → *permission denied*; `app_rw` CREATE ROLE / DROP DATABASE → *permission denied*. `pg_hba.conf`: app roles only from the app CIDRs, replication only from data CIDRs, everything else `reject`. Evidence: `ops/db-check-roles.sh` output in the demo video (permission denied for `app_ro` INSERT and `app_rw` CREATE ROLE / DROP DATABASE).
- **Password policy:** `credcheck` (min 15, special ≥ 1, upper/lower/digit); weak passwords rejected at the DB, at ClickHouse (`password_complexity`) and at `/api/admin/check-password`. Figure A26; DB and ClickHouse rejections shown in the demo video (`ops/db-check-roles.sh`).
- **Backups vs RPO 1 h:** continuous WAL archive (≤ 5 min) + hourly incremental + daily full to S3, plus daily EBS snapshots; worst case data loss ≈ 5 min (S3) or seconds (replica). Alerts: WAL archive age > 1 h, last backup > 2 h.
- **Restore test** (`ops/db-restore-drill.sh`): restore latest full + incr + WAL into a scratch dir on the replica, start on port 5433, compare ticket count. Result: **4 of 4 tickets restored** (newest = the failover marker written minutes before, so WAL replay was complete), **59 s** (restore 52 s) vs RTO 30:00. Output: `evidence/db-restore.txt`. Rejoin: old primary rebuilt as replica, `streaming` again (`evidence/db-rejoin.txt`).
- **Failover drill** (`ops/db-failover.sh`, planned failover): marker ticket → `pg_promote()` → Route 53 `db-primary` moved → pods restarted → writable again after **15 s** (RTO budget 1800 s); marker ticket present → **no data loss** (RPO met). Output: `evidence/db-failover.txt` (`RESULT failover_seconds=15 rto_budget=1800`). Old primary rebuilt with `ops/db-rejoin.sh`.

| | Self-hosted (this project) | RDS PostgreSQL Multi-AZ |
|---|---|---|
| Backups | pgBackRest + WAL to S3, my scripts/timers | automatic, PITR built in |
| Patching | unattended-upgrades + manual major upgrades | maintenance window, managed |
| Failover | manual script, ~1–2 min + DNS TTL | automatic, ~60–120 s |
| Monitoring | postgres_exporter + Prometheus alerts I wrote | CloudWatch / Performance Insights |
| Cost (2 × micro, eu-central-1) | ≈ $14/month compute + $2 EBS | db.t4g.micro Multi-AZ ≈ $30+/month |
| Effort | high (all of §7 is my work) | low |
**Conclusion:** for a real helpdesk with no DBA I would choose RDS; self-hosting was required here and taught replication, backups and failover, at about half the price.

## 8. Identity and secrets
| Identity | Can do (only) |
|---|---|
| `…-k3s-server-role` | SSM core; read 4 SSM params + k3s token + grafana; S3 attachments `items/*`; etcd snapshots `backups/etcd/*`; read `artifacts/deploy/*`; ECR pull + token; SNS publish (Alertmanager) |
| `…-k3s-agent-role` | same as nodes minus etcd/deploy/ECR (pull secret comes from the server) |
| `…-db-role` | SSM core; `db/*`, `pgbackrest/*`; S3 `backups/pgbackrest/*` |
| `…-clickhouse-role` | SSM core; `clickhouse/*`; S3 `backups/clickhouse/*` |
| `…-github-deploy` (OIDC, `main` / env `production` only) | ECR push to one repo; put `artifacts/deploy/*`; `ssm:SendCommand` only to instances tagged `Role=k3s-server` with `AWS-RunShellScript` |
| `…-dlm-role` | AWS managed DLM policy |
- **Secrets:** 12 SecureString parameters under `/ci-angelina-ivleva-0834/`, generated by `ops/bootstrap-secrets.sh` (28 chars, ≥ 2 symbols); VMs read them at boot, pods via External Secrets (files, mode 0440); config files with secrets are 0640 root:service.
- **Proof nothing leaks:** gitleaks on full history in CI; `.dockerignore`; user-data contains only parameter *names*; Terraform never handles secret values; outputs are ids/URLs only. Figure A30 (gitleaks: no leaks detected), Figure A28 (Parameter Store holds names only).
- **Rotation plan:** [docs/runbooks.md#rotation](docs/runbooks.md#rotation), every 90 days or on suspicion; ESO refresh 1 h.

## 9. Containers and CI/CD
- **Image:** multi-stage, non-root uid 10001, HEALTHCHECK, `apt-get upgrade` in runtime stage; built for **arm64 + amd64**; ECR `ci-angelina-ivleva-0834/helpdesk`, **IMMUTABLE** tags = first 12 chars of the git SHA, scan on push, keep last 15.
- **Pipeline** (`.github/workflows/ci.yml`): lint-test → password-policy → secret-scan (gitleaks) → iac-scan (Checkov + shellcheck) → terraform fmt/validate → k8s-validate (kustomize + kubeconform with CRD schemas) → dependency-audit (pip-audit) → image-scan (Trivy) → **build-push** → **deploy** (readiness-gated) → smoke test (`/info.git_sha` = commit) → rollback on failure. Deploy jobs run only on `main` after **all** checks.
Evidence: Figure A30 (green run: 8 checks → build-push → deploy), Figures A31–A32 (PR #16: weakened password test blocked by CI).
- **CI → AWS:** GitHub OIDC, short-lived credentials, role restricted by repo + branch/environment; no long-lived keys (why: nothing to leak or rotate).

## 10. Security checks: findings table
| Check | Tool | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | gitleaks (full history) | 0 leaks; `.env.example` placeholders allow-listed | n/a | fixed / clean |
| Image scan | Trivy (CI) + ECR scan on push | 0 fixable HIGH/CRITICAL (gate green on every main run) | — | fixable HIGH/CRITICAL block the pipeline |
| Dependency audit | pip-audit | no known vulnerabilities (2026-12-13) | n/a | clean |
| IaC scan | Checkov (terraform, k8s, Dockerfile) | 315 + 88 + 99 passed, 0 failed; accepted skips with reasons in `.checkov.yaml` | low–medium | fixed: NACL 22/3389 deny, multipart abort, ACM CBD, EBS-optimized, secrets as files; accepted: WAF/ALB logs/CMKs/detailed monitoring (cost), hop limit 2 (ESO), ALB port 80 (redirect) |
| Password policy | credcheck, ClickHouse password_complexity, app checker, CI test | weak passwords rejected at all 4 places | high if missing | enforced |
| Network review | manual + `ops/check-db-unreachable.sh` | DB only from node-sg; no port 22; NACL deny for DB ports | — | ok |
| Storage review | manual | BPA ×4, ownership enforced, TLS-only, KMS, versioning | — | ok |
| IAM review | manual | no `*` actions except `ecr:GetAuthorizationToken` (API limitation); OIDC trust pinned to repo/branch | — | ok |
| TLS | manual | ALB TLS 1.3 policy, HTTP → 301; DB `hostssl`; self-signed cert without a domain | medium | accepted (no domain), switchable |

## 11. Infrastructure as Code
```
terraform/
  bootstrap/            state bucket (versioned, KMS, BPA, TLS-only, prevent_destroy)
  backend.tf            S3 backend, use_lockfile = true (S3-native locking)
  main.tf dns.tf ...    root: wires the modules, SNS, private zone
  modules/{network,security,storage,iam,k3s,database,clickhouse,edge,monitoring}
  templates/            hardening.sh, k3s-server/agent, postgres, clickhouse
k8s/{app,platform}      kustomize; platform charts installed by the k3s Helm controller
```
State is never in git (`.gitignore`), encrypted, versioned (old versions 30 d), private and locked. CI runs `terraform fmt -check` and `validate` on every push.
**Reproducibility:** proven for real on 2026-12-13: after a broken NAT image the whole environment was destroyed with `ops/down.sh` (153 resources destroyed) and rebuilt from the repository with `ops/up.sh` + one CI deploy, with no manual console changes. `ops/rebuild-timed.sh <tag>` automates and times the same cycle.

## 12. Monitoring and logging
- **Dashboards:** CloudWatch `ci-angelina-ivleva-0834-overview` (ALB requests/5xx/p95/healthy hosts, CPU per VM + ASG, ASG size); Grafana `Helpdesk app (RED + pods)`, `PostgreSQL + ClickHouse` (`k8s/platform/config/dashboards`), plus kube-prometheus-stack node/pod dashboards. Grafana at `https://<alb>/grafana/` (admin password from SSM).
- **Alerts** (≥ 4, variant thresholds): CloudWatch: CPU > 60 % (×5), 5xx > 20/min, unhealthy targets, p95 > 1 s, auto-recover; Prometheus: `HelpdeskHigh5xxRate` (> 20/min), `NodeCpuAbove60`, `PostgresDown`, `PostgresReplicationLag`, `PostgresWalArchiveStale` (RPO), `PostgresBackupStale`, `HelpdeskNoReadyPods`, `HelpdeskHpaAtMax`, `ClickHouseDown`. All → SNS → e-mail.
Evidence: Figure A15 (CPU > 60 % and 5xx > 20/min alarms **firing** during the load test) and Figure A16 (back to **OK**); dashboards Figures A14, A35.
- **Logs:** Alloy → Loki (7 d). Saved query following one request:
  `{namespace="ci-angelina-ivleva-0834"} | json | request_id="<x-request-id>"` → Figure A36.

## 13. High availability, Well-Architected and cost
**Zone drill:** see §4 table (pod drill passed; node drill failed and is analysed; full zone drill not possible because of missing spot capacity in 1a).

**Well-Architected review**
- *Operational excellence:* everything as code (Terraform, kustomize, cloud-init), one-command up/down/pause, runbooks, evidence script, CI gates.
- *Security:* no SSH/keys, SSM only, IMDSv2, SG chaining + NACLs, private data tier, KMS everywhere, secrets in SSM as files, OIDC CI, scans in CI, password policy in 4 places.
- *Reliability:* 2 AZs for ALB, nodes, pods (zone spread) and DB (primary/replica); auto-recover alarms; ASG replacement; backups with tested restore/failover inside RPO/RTO. Known SPOFs: k3s server (changes only), NAT instance (egress only).
- *Performance efficiency:* Graviton, HPA + ASG target tracking for spiky load, load-tested; ClickHouse offloads analytics.
- *Cost optimization:* see below.
- *Sustainability:* Graviton (better perf/W), scale to zero with `ops/pause.sh`, short log/metric retention.

**Cost** (eu-central-1 on-demand prices):
| Item | Qty | ≈ $/month 24/7 |
|---|---|---|
| t4g.medium (k3s server) | 1 | 28.0 |
| t4g.small (1 agent on-demand, ClickHouse) | 2 | 28.0 |
| t4g.small spot agent | 1 | ~4.5 |
| t4g.micro (PostgreSQL ×2) | 2 | 14.0 |
| t4g.nano NAT instance | 1 | 3.5 |
| ALB (hours + ~0.5 LCU) | 1 | ~22.6 |
| Public IPv4 (ALB ×2, NAT) | 3 | 11.0 |
| EBS gp3 (~122 GB) + snapshots | | ~13.1 |
| S3, Route 53 zone, CloudWatch alarms, ECR | | ~2.4 |
| **Total if left running 24/7** | | **≈ $127** |
**How the $40 cap is met:** the platform runs only for build/test/demo sessions (`ops/pause.sh` between sessions cuts it to ≈ $1.1/day: EBS + ALB + IPs; `ops/down.sh` to $0). Actual spend for the whole project (Cost Explorer, 2026-12-01 → 2026-12-14, two build/test/drill sessions plus one full rebuild): **$2.93** incl. tax (EC2 compute $1.87, ELB $0.27, VPC/public IPv4 $0.19, EBS/other $0.18, S3 $0.02, tax $0.40), i.e. **7 % of the $40 budget**; Cost Explorer lags ~24 h, so the final figure is slightly higher; budget alert at $40 with 50/80/100 % and forecast notifications (Figure A37).
**Optimizations (implemented):** (1) k3s instead of EKS: −$73/month; (2) NAT instance instead of 2 NAT gateways: −$70; (3) SSM Parameter Store instead of Secrets Manager: −$4.8; (4) Graviton t4g + spot agents: −20–70 % per node; (5) S3 gateway endpoint (no NAT data charges for backups/images); (6) pause/resume and destroy between sessions; (7) basic 5-min EC2 monitoring, 7-day Prometheus/Loki retention, S3 lifecycle rules.

**Teardown proof (done 2026-12-14 ~11:25 Asia/Almaty):** `ops/down.sh` (Terraform destroy) → `ops/leftovers.sh`: all 5 VMs *terminated* (agents were in the ASG), **0 volumes, 0 load balancers, 0 elastic IPs**; the 3 DLM snapshots were deleted by hand; only the tfstate bucket and SSM parameter names remain (no cost). The tagging API keeps listing deleted ARNs for up to ~1 h, which is expected. Output saved as `evidence/teardown.txt`; shown at the defense on request.

## 14. Reflection
- *Hardest problem:* making the platform survive real failures, not just deploy. Problems found and fixed during deployment and drills:

| Problem | Root cause | Fix |
|---|---|---|
| Private VMs had no internet, SSM timed out | NAT user-data on Amazon Linux 2023 (`service iptables save` missing, `dnf` stalled on 512 MB) | NAT on Ubuntu 24.04 (iptables preinstalled), rules in a systemd unit; full destroy + rebuild |
| Restore/rejoin scripts failed under SSM | SSM `AWS-RunShellScript` runs `/bin/sh` (dash): no `set -o pipefail`; pgBackRest refuses `--target-action` without a target type | `ssm_run` wraps every remote script in `bash -c`; target options only for PITR |
| Replica could not connect to primary | Our `createcluster.conf` dropped `include_dir = 'conf.d'`, so `listen_addresses` / `archive_mode` were ignored | add `include_dir` in the template, rebuild DB pair |
| CI could not assume the AWS role | GitHub OIDC `sub` used the immutable-id format `repo:owner@id/repo@id:…` | trust policy accepts both formats |
| k3s server ran out of memory (three times: first deploy, a later deploy, before the load test) | 2 GB was too small for etcd + API server + Helm controller + NodePort proxying of ALB traffic | taint `CriticalAddonsOnly=true:NoExecute` and kubelet `system-reserved` / eviction thresholds helped but were not enough; server resized to t4g.medium (4 GB, +$14/month 24/7, cents for the hours it ran) |
| Loki stuck *Pending* / CrashLoop | PVC pinned to a node that was gone (spot) | Loki uses `emptyDir` (logs are short-lived, 7 d) |
| Pods *Pending* after node loss | hard zone spread + 300 s default tolerations | `ScheduleAnyway` spread, 30 s tolerations |
| Spot capacity missing in one AZ | single instance type | mixed instance types (next step) |
- *What I would do differently / next:* Patroni (automatic DB failover), Cluster Autoscaler instead of CPU target tracking, a real domain for a public certificate, Argo CD for GitOps, VPC interface endpoints to remove the NAT single point of failure.
- *Sources and tools:* AWS, k3s, PostgreSQL/pgBackRest, ClickHouse, External Secrets, kube-prometheus-stack and Grafana Loki documentation; course labs. AI assistant: Claude (Anthropic) was used to draft Terraform modules, scripts and this report skeleton; I reviewed, deployed and tested every part and can explain each file.
