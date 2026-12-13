# ADR 0004: ALB → Traefik NodePort, TLS at the ALB

- Status: accepted
- Variant: `traffic_pattern = spiky`

## Context
Users need HTTPS on a cloud load balancer spanning two AZs with health checks
on `/readyz`, in front of a k3s cluster (no AWS Load Balancer Controller
without EKS/IRSA).

## Decision
- Internet-facing **ALB** in both public subnets, HTTP→HTTPS 301, TLS 1.3
  policy, `drop_invalid_header_fields`.
- Target group = **every k3s node on NodePort 30080** (Traefik), registered
  by the agent ASG (and the server). Health check `GET /readyz` through Traefik
  → the app pods: a node is healthy only if it can reach a ready pod.
- Certificate: ACM certificate for `var.domain_name` if a domain is set,
  otherwise a self-signed cert imported into ACM (browser warning, documented).
- k3s `servicelb` disabled; Traefik runs 2 replicas spread by zone.

## Alternatives considered
| Option | Why not |
|---|---|
| NLB | no HTTP health checks on a path/L7 metrics for 5xx alarm |
| AWS LB Controller (target type ip) | needs IRSA/EKS-style identity; extra controller |
| Elastic IP on one node | single AZ, no LB (rubric R5) |
| Let's Encrypt in Traefik | needs a public domain; TLS at ALB keeps certs out of the cluster |

## Consequences
- + 5xx and latency come straight from ALB metrics (CloudWatch alarm at 20/min).
- − One extra hop (NodePort → kube-proxy → pod), negligible at this scale.
- − ~$20/month fixed ALB cost: the biggest line of the budget (see cost section).
