# Architecture: ci-angelina-ivleva-0834 (IT helpdesk tickets)

```mermaid
flowchart TB
  user([Users / k6 load test]) -->|HTTPS 443, HTTP 80 -> 301| alb
  gh([GitHub Actions]) -->|OIDC role, no keys| ecr[(ECR helpdesk<br/>IMMUTABLE tags, scan on push)]
  gh -->|S3 bundle + SSM Run Command| srv
  subgraph aws[AWS eu-central-1]
    subgraph vpc[VPC 10.170.0.0/16]
      subgraph aza[AZ eu-central-1a]
        pubA[public 10.170.0.0/24<br/>ALB node, NAT instance t4g.nano]
        appA[app 10.170.10.0/24<br/>k3s server 10.170.10.10 + agents]
        dataA[data 10.170.20.0/24<br/>PostgreSQL PRIMARY pg-a 10.170.20.10]
      end
      subgraph azb[AZ eu-central-1b]
        pubB[public 10.170.1.0/24<br/>ALB node]
        appB[app 10.170.11.0/24<br/>k3s agents spot]
        dataB[data 10.170.21.0/24<br/>PostgreSQL REPLICA pg-b 10.170.21.10<br/>ClickHouse 10.170.21.20]
      end
      alb[ALB ci-angelina-ivleva-0834-alb<br/>health check /readyz] --> np[NodePort 30080 on every node<br/>Traefik x2] --> pods[helpdesk pods<br/>HPA 2-10 @ 50% CPU]
      pods -->|5432 TLS, app_rw| dataA
      dataA -->|streaming replication| dataB
      pods -->|8123 analytics| dataB
      prom[Prometheus + Alertmanager + Grafana + Loki/Alloy] -.scrape.-> pods
      prom -.9187/9100/9363.-> dataA & dataB
    end
    ssm[(SSM Parameter Store<br/>SecureString /ci-angelina-ivleva-0834/*)] --> eso[External Secrets] --> pods
    s3a[(S3 attachments<br/>versioned, KMS, BPA, presigned URLs)]
    s3b[(S3 backups<br/>pgBackRest WAL+full/incr, ClickHouse, etcd<br/>14-day lifecycle)]
    pods --> s3a
    dataA -->|WAL every <=5 min| s3b
    dlm[DLM daily EBS snapshots 14 d] -.-> dataA & dataB
    cw[CloudWatch alarms<br/>CPU>60%, 5xx>20/min] --> sns[SNS alerts] --> mail([e-mail])
    prom --> sns
    budget[AWS Budget $40<br/>50/80/100% + forecast] --> sns
  end
```

| Layer | Component | Where |
|---|---|---|
| Edge | ALB (2 AZ), ACM cert, 80→443 | `terraform/modules/edge` |
| Network | VPC, 6 subnets, NAT instance, S3 endpoint, NACLs, flow logs | `terraform/modules/network` |
| Firewall | SGs chained by reference | `terraform/modules/security` |
| Compute | k3s server + agent ASG (launch templates, cloud-init) | `terraform/modules/k3s`, `terraform/templates/k3s-*.sh.tftpl` |
| Database | PostgreSQL 18 primary/replica, pgBackRest, credcheck | `terraform/modules/database`, `terraform/templates/postgres.sh.tftpl` |
| Analytics | ClickHouse (events from the app) | `terraform/modules/clickhouse` |
| Storage | S3 buckets, ECR | `terraform/modules/storage` |
| Identity | instance roles, GitHub OIDC role, DLM role | `terraform/modules/iam` |
| Ops | alarms, budget, snapshots, dashboard | `terraform/modules/monitoring` |
| Workload | Deployment, HPA, PDB, Ingress, NetworkPolicy, ExternalSecret | `k8s/app` |
| Platform | ESO, kube-prometheus-stack, Loki, Alloy, NTH | `k8s/platform` |

## Shared responsibility
| AWS manages | I manage (because the DB and cluster are self-hosted) |
|---|---|
| Physical hosts, hypervisor, AZ power/network | OS patching (unattended-upgrades), sysctl hardening, no SSH |
| EBS durability, S3 durability (11 nines) | PostgreSQL/ClickHouse install, config, upgrades, tuning |
| ALB scaling and availability | Replication, failover procedure, DNS switch |
| KMS key storage, SSM availability | Backups (pgBackRest), restore tests, retention |
| IAM service | Least-privilege policies, secret rotation |
| ACM / ALB TLS termination | k3s control plane, etcd snapshots, Kubernetes upgrades |

With RDS, patching, backups, PITR, Multi-AZ failover and monitoring would move
to the left column; self-hosting moves them to me (see report section 7).
