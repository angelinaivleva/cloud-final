# ADR 0006: Scaling for spiky traffic on Graviton + spot

- Status: accepted
- Variant: `traffic_pattern = spiky`, `hpa_cpu_target = 50`, budget $40

## Context
Spiky traffic means short bursts several times the baseline. The platform must
add capacity within seconds (pods) and minutes (nodes), then give it back.

## Decision
- **Pods:** HPA on CPU, target **50 %** of a 100m request, min 2 / max 10,
  `scaleUp` with no stabilization (up to +100 % or +4 pods every 15 s),
  `scaleDown` stabilization 300 s (max −50 %/min) so a second spike finds pods warm.
- **Nodes:** ASG **target tracking** at 50 % average CPU (variant meaning of
  "spiky"), warm-up 180 s, min 2 (one per AZ), max 4.
- Graviton `t4g` everywhere (≈20 % cheaper than x86); the agents ASG keeps 1
  on-demand base instance and fills the rest with **spot** (price-capacity-optimized,
  t4g.small/t4g.medium), with capacity rebalancing and the AWS Node Termination
  Handler draining nodes on the 2-minute notice.
- Images are built multi-arch (arm64 + amd64).

## Alternatives considered
| Option | Why not |
|---|---|
| Scheduled scaling | traffic is not predictable (that is the scheduled-peaks variant) |
| Step scaling | more tuning; target tracking is the documented choice for spiky |
| Cluster Autoscaler | reacts to Pending pods (better bin-packing) but needs extra IAM + config; can be added later |
| All on-demand | +~$10/month per extra agent |

## Consequences
- + A spike is absorbed first by pod headroom on 2 nodes, then by new nodes.
- − Target tracking looks at CPU, not Pending pods; if pods are memory-bound the
  HPA could hit max before nodes scale (alert `HelpdeskHpaAtMax`).
- − Spot nodes can disappear; PDB `minAvailable: 1`, 2+ replicas spread by zone.
