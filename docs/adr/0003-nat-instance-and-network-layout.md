# ADR 0003: Three tiers × two AZs, NAT instance instead of NAT gateway

- Status: accepted
- Variant: `vpc_cidr = 10.170.0.0/16`, budget $40

## Context
App and data tiers must have no inbound path from the internet but still need
egress for packages, SSM, ECR and S3. Two NAT gateways cost about
2 × ($0.052/h) ≈ **$76/month** + data processing in eu-central-1.

## Decision
- Subnets from 10.170.0.0/16: public `10.170.0.0/24`,`10.170.1.0/24`; app
  `10.170.10.0/24`,`10.170.11.0/24`; data `10.170.20.0/24`,`10.170.21.0/24`.
- One **NAT instance** (`t4g.nano`, Amazon Linux 2023, iptables MASQUERADE,
  source/dest check off) in public-a; both private tiers route 0.0.0.0/0 to it.
- **S3 gateway endpoint** (free) so backups and ECR layers bypass the NAT.
- Layer 1: security groups chained by reference (alb → node → db/ch).
  Layer 2: per-tier **NACLs**, with explicit DENY of 5432/8123/9000 from
  anywhere except the app/data CIDRs and DENY of 22/3389 from the internet.
- VPC flow logs (REJECT) to S3, 14-day expiry.

## Alternatives considered
| Option | Why not |
|---|---|
| NAT gateway per AZ | ~$76/month, over budget |
| One NAT gateway | ~$38/month, still most of the budget |
| VPC interface endpoints (SSM, ECR, STS…) | ~$7.3/month each per AZ |
| Public IPs on nodes | violates "no public compute" design |

## Consequences
- − The NAT instance is a single point of failure for **egress only**: the
  ALB → pods → DB path keeps working if it dies; only package installs/ECR pulls
  of new images and SSM stop. Mitigation: S3 endpoint, cached images, EC2 recovery.
- + ~$3.5/month instead of $38–76.
