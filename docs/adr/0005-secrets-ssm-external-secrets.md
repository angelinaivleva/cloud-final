# ADR 0005: Secrets in SSM Parameter Store, delivered by External Secrets

- Status: accepted

## Context
Nothing secret may be in git, images, user-data, or Terraform outputs.
VMs need DB/ClickHouse/k3s credentials at boot; pods need theirs at deploy.

## Decision
- All secrets are **SSM Parameter Store SecureString** (`/ci-angelina-ivleva-0834/...`,
  AWS-managed KMS key), created by `ops/bootstrap-secrets.sh` with generated
  values that satisfy the variant policy (28 chars, ≥2 symbols). Terraform never
  creates or reads their values, so they are not in state either.
- VMs read their own subtree at boot with their **instance role** (db role →
  `db/*`, `pgbackrest/*`; ClickHouse role → `clickhouse/*`; nodes → only the
  4 parameters pods need + the k3s token).
- Pods: **External Secrets Operator** (`ClusterSecretStore aws-ssm`) renders
  `ci-angelina-ivleva-0834-helpdesk-secrets`, mounted as **files** (mode 0440),
  read through `*_FILE` variables; refreshed hourly.
- CI uses **GitHub OIDC** → `ci-angelina-ivleva-0834-github-deploy` role, limited
  to `main`/environment `production`; no access keys anywhere.

## Alternatives considered
| Option | Why not |
|---|---|
| Secrets Manager | $0.40/secret/month (12 secrets ≈ $4.80); built-in rotation not needed for self-hosted DBs |
| Sealed Secrets in git | ciphertext in git, key management in-cluster |
| Terraform `random_password` | value ends up in state |

## Consequences
- + $0 cost, one source of truth, rotation = new SSM value + apply (runbook).
- − Pods use the node role via IMDS (hop limit 2): any pod could read the
  4 parameters the node role allows. Mitigations: minimal node policy,
  restricted Pod Security on the app namespace, no other tenants.
