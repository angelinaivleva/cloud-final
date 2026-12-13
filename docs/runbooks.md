# Runbooks: ci-angelina-ivleva-0834

All commands run from a laptop with AWS credentials; nothing needs SSH.
Shell on any VM: `aws ssm start-session --target <instance-id>`.

## Bring up / tear down
| Step | Command | Notes |
|---|---|---|
| Everything from zero | `TAG=<sha> ops/up.sh` | state bucket → secrets → terraform apply → deploy |
| Pause (save money) | `ops/pause.sh` / `ops/resume.sh` | stops VMs, agents to 0 |
| Destroy + proof | `ops/down.sh` | prints leftovers |
| Timed rebuild | `ops/rebuild-timed.sh <sha>` | IaC reproducibility evidence |

## Deploy / rollback
- Normal path: merge to `main` → CI checks → build/push `:<sha12>` → `ops/deploy.sh`.
- Manual: `ops/deploy.sh <tag>`; rollback: `ops/rollback.sh [revision]` or the *rollback* workflow.

## <a id="5xx"></a>Alert: 5xx above 20/min
1. Grafana → *Helpdesk app*: which route? `kubectl -n ci-angelina-ivleva-0834 get pods`.
2. Loki: `{namespace="ci-angelina-ivleva-0834"} | json | status >= 500`.
3. Follow one request: `{namespace="ci-angelina-ivleva-0834"} | json | request_id="<id from x-request-id header>"`.
4. Bad release → `ops/rollback.sh`. DB down → see failover.

## Alert: CPU above 60 %
Expected during spikes: HPA/ASG scale out. If sustained and HPA at max (`HelpdeskHpaAtMax`), raise `agent_max`.

## DB failover (RTO 30 min)
`ops/db-failover.sh` (planned) or `ops/db-failover.sh --crash` (drill). Then `ops/db-rejoin.sh <old-instance-id>`.

## Restore test
`ops/db-restore-drill.sh ["<timestamp>"]` restores the latest backup + WAL (or PITR) on the replica host, port 5433.

## <a id="rotation"></a>Secret rotation
| Secret | Steps |
|---|---|
| app_rw password | `ops/bootstrap-secrets.sh --rotate db/app_rw_password`; on the primary: `ALTER ROLE app_rw PASSWORD '<new>'` (read it from SSM in the session); `kubectl -n ci-angelina-ivleva-0834 annotate externalsecret ci-angelina-ivleva-0834-helpdesk-secrets force-sync=$(date +%s) --overwrite`; `kubectl rollout restart deploy/ci-angelina-ivleva-0834-helpdesk` |
| SECRET_KEY | rotate in SSM → force-sync → rollout restart |
| ClickHouse analytics | rotate → `ALTER USER analytics IDENTIFIED BY ...` → force-sync → restart |
| Grafana admin | rotate → force-sync → restart Grafana |
| k3s token | rotate only with a cluster rebuild (agents re-join with the new token) |
Schedule: every 90 days, and immediately if a value may have leaked.
