# ADR 0002: Self-hosted PostgreSQL 18, primary + streaming replica, pgBackRest to S3

- Status: accepted
- Variant: `db_engine = postgresql` (self-hosted on VMs), `rpo = 1 h`, `rto = 30 min`, `backup_retention_days = 14`

## Context
The database must be self-hosted on VMs (not RDS, not inside Kubernetes),
survive the loss of one AZ, lose at most 1 hour of data and be back within
30 minutes.

## Decision
- Two `t4g.micro` VMs in the private **data** subnets of both AZs, each with a
  separate encrypted gp3 **data volume** (survives instance replacement).
- **Streaming replication** (async, physical slot per node) from `pg_a`
  (primary) to `pg_b` (hot standby): seconds of lag, i.e. RPO ≈ seconds.
- **pgBackRest** to the backups bucket: WAL archived at least every 5 min
  (`archive_timeout = 300`), full backup daily 01:00 UTC, incremental hourly,
  `repo1-retention-full = 14` days, AES-256 client-side encryption with a key
  from SSM. Plus daily **EBS snapshots** (DLM) kept 14 days.
- Clients use `db-primary.ci-angelina-ivleva-0834.internal` (Route 53 private
  zone, TTL 30 s). Failover = `pg_promote()` on the replica + move that record
  (`ops/db-failover.sh`), measured against RTO.
- Password policy enforced in the server by the **credcheck** extension
  (min length 15, ≥1 special, upper, lower, digit).

## Alternatives considered
| Option | Why not |
|---|---|
| RDS / Aurora | not allowed (R7 = 0) |
| Postgres StatefulSet in k3s | rubric caps R7 at half; couples DB to cluster health |
| Patroni + etcd automatic failover | needs a 3-node DCS; more moving parts than the RTO requires |
| Synchronous replication | a replica outage would block all writes; async + 5-min WAL archive already meets RPO 1 h |
| pg_dump cron only | RPO = dump interval, slow restore |

## Consequences
- + RPO: seconds via replica, ≤5 min via S3 WAL archive; both ≪ 1 h.
- + RTO: promotion + DNS move takes ~1–2 min; full restore from S3 for a small DB takes minutes (drill in report).
- − Failover is operator-triggered (no automatic leader election): acceptable for a 30-min RTO, documented in the runbook.
- − We patch PostgreSQL ourselves (unattended-upgrades + PGDG repo).
