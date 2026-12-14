# ADR 0001: k3s on autoscaled EC2 instead of EKS

- Status: accepted (2026-12-13)
- Variant: `cluster = managed-k8s-if-credits`, `monthly_budget_usd = 40`

## Context
The variant allows a managed cluster (EKS) only if credits cover it; otherwise
k3s on autoscaled VMs, documented in an ADR. The EKS control plane alone costs
$0.10/h = **$73/month**, almost twice the whole $40 budget, before any node.
The cluster must still span two AZs, autoscale nodes and survive a node/zone loss.

## Decision
Run **k3s** (channel v1.33) on Graviton EC2:
- 1 **server** (`t4g.medium`, resized from t4g.small after OOM in drills, AZ a, fixed IP 10.170.10.10) with embedded etcd,
  secrets encryption, and etcd snapshots to S3 every 6 h (kept 14 days),
  EC2 auto-recovery alarm.
- **Agents** in an Auto Scaling group across `eu-central-1a` and `-1b`
  (min 2, max 4; 1 on-demand + spot), target-tracking at 50 % CPU, ELB health
  checks, instance refresh. Agents join with a token read from SSM at boot.
- Nodes are labelled `topology.kubernetes.io/zone` so pods spread by zone.

## Alternatives considered
| Option | Why not |
|---|---|
| EKS + managed node group | $73/month fixed fee; IRSA and the AWS LB controller would be nicer, but the budget rules it out |
| 3 k3s servers (HA etcd) | +$28/month; a lost server is recovered from the etcd S3 snapshot instead (RTO minutes, not seconds) |
| kind/k3d locally | rubric caps R4 at 1.5/3 |

## Consequences
- + ~$0 control-plane fee; whole cluster fits a few dollars per day.
- − The control plane is a single point of failure for *changes* (running pods
  keep serving through Traefik on the agents if the server dies). Mitigated by
  auto-recovery + etcd snapshots; documented as a known risk.
- − No IRSA: pods use the node instance role through IMDS (hop limit 2). The
  role is kept minimal (ADR 0005).
- − We own k3s upgrades (`INSTALL_K3S_CHANNEL`, instance refresh for agents).
