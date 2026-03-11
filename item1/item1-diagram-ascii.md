# AWS Global Payment Services Platform — Architecture Diagram

```
                                  ┌────────────────┐
                                  │ Internet Users │
                                  └───────┬────────┘
                                          │
                                          ▼
                                  ┌───────────────┐
                                  │  Route 53     │
                                  │  + ARC        │
                                  └───────┬───────┘
                                          │
                                          ▼
                                  ┌───────────────┐
                                  │  CloudFront   │
                                  │  + WAF v2     │
                                  │  + Shield Adv │
                                  └────┬─────┬────┘
                            ┌──────────┘     └ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ┐
                            │                          (failover)  │
                            ▼                                      ▼
┌─────────────────────────────────────────────┐ ┌────────────────────────────────────────────┐
│         us-east-1  (PRIMARY / ACTIVE)       │ │         eu-west-1  (PASSIVE / DR)          │
│                                             │ │                                            │
│  ┌─ PUBLIC /22 ─────────────────────────┐   │ │  ┌─ PUBLIC /22 ─────────────────────────┐  │
│  │                                      │   │ │  │                                      │  │
│  │ ┌─────┐ ┌────────────────┐ ┌──────┐  │   │ │  │ ┌─────┐ ┌────────────────┐ ┌──────┐  │  │
│  │ │ ALB │ │ Network        │ │ NAT  │  │   │ │  │ │ ALB │ │ Network        │ │ NAT  │  │  │
│  │ │     │ │ Firewall (NFW) │ │ GW   │  │   │ │  │ │     │ │ Firewall (NFW) │ │ GW   │  │  │
│  │ └──┬──┘ └───────┬────────┘ └──┬───┘  │   │ │  │ └──┬──┘ └────────────────┘ └──────┘  │  │
│  └────│────────────│─────────────│──────┘   │ │  └────│─────────────────────────────────┘  │
│       │            │             │          │ │       │                                    │
│       ▼            │             │          │ │       ▼                                    │
│  ┌─ APP /20 ───────│─────────────│───────┐  │ │  ┌─ APP /20 ────────────────────────────┐  │
│  │                 │             │       │  │ │  │                                      │  │
│  │  ┌─ EKS + Istio Mesh (STRICT mTLS) ┐  │  │ │  │  ┌─ EKS + Istio (warm standby) ──┐   │  │
│  │  │                                  │ │  │ │  │  │  1 replica per service        │   │  │
│  │  │  ┌────────────────┐              │ │  │ │  │  │  HPA scales on failover       │   │  │
│  │  │  │ Web Server     │              │ │  │ │  │  └───────────────────────────────┘   │  │
│  │  │  └───────┬────────┘              │ │  │ │  │                                      │  │
│  │  │          │ gRPC                  │ │  │ │  └──────────────────────────────────────┘  │
│  │  │  ┌───────▼────────┐              │ │  │ │                                            │
│  │  │  │ External API   │              │ │  │ │                                            │
│  │  │  └───────┬────────┘              │ │  │ │                                            │
│  │  │          │ gRPC                  │ │  │ │                                            │
│  │  │  ┌───────▼────────┐              │ │  │ │                                            │
│  │  │  │ Internal API   │              │ │  │ │                                            │
│  │  │  └───┬────────────┘              │ │  │ │                                            │
│  │  └──────│───────────────────────────┘ │  │ │                                            │
│  │         │                             │  │ │                                            │
│  │         │ HTTPS (VPC Endpoint)        │  │ │                                            │
│  │         ▼                             │  │ │                                            │
│  │  ┌────────────┐                       │  │ │                                            │
│  │  │ SQS Queue  │ (outside Istio mesh)  │  │ │                                            │
│  │  └─────┬──────┘                       │  │ │                                            │
│  │        │                              │  │ │                                            │
│  │        ▼                              │  │ │                                            │
│  │  ┌─ PCI Nodes (taint: pci=true)  ──┐  │  │ │                                            │
│  │  │                                 │  │  │ │                                            │
│  │  │  ┌─────────────────────┐        │  │  │ │                                            │
│  │  │  │ Payment Processor   │        │  │  │ │                                            │
│  │  │  └──────────┬──────────┘        │  │  │ │                                            │
│  │  │             │                   │  │  │ │                                            │
│  │  └─────────────│───────────────────┘  │  │ │                                            │
│  │                │                      │  │ │                                            │
│  └────────────────│──────────────────────┘  │ │                                            │
│                   │                         │ │                                            │
│                   ▼  NFW (FQDN allowlist)   │ │                                            │
│                   ▼  NAT GW (stable EIP)    │ │                                            │
│                   │                         │ │                                            │
│              ┌────▼──────────────────┐      │ │                                            │
│              │ External Processors   │      │ │                                            │
│              │ (Stripe, Adyen)       │      │ │                                            │
│              └───────────────────────┘      │ │                                            │
│                                             │ │                                            │
│  ┌─ DATA /22 (isolated ── no internet) ──┐  │ │  ┌─ DATA /22 (isolated) ────────────────┐  │
│  │                                       │  │ │  │                                      │  │
│  │  ┌──────────────────┐ ┌────────────┐  │  │ │  │  ┌──────────────────┐ ┌────────────┐ │  │
│  │  │ Aurora PG        │ │ ElastiCache│  │  │ │  │  │ Aurora PG        │ │ ElastiCache│ │  │
│  │  │ Writer + 2 Read  │ │ Redis      │  │  │ │  │  │ Reader (replica) │ │ Redis      │ │  │
│  │  │ Global Database  │ │ Cluster    │  │  │ │  │  │ Global Database  │ │ Replica    │ │  │
│  │  │                  │ │ Global DS  │  │  │ │  │  │                  │ │ Global DS  │ │  │
│  │  └────────┬─────────┘ └─────┬──────┘  │  │ │  │  └──────────┬───────┘ └─────┬──────┘ │  │
│  │           │                 │         │  │ │  │             │               │        │  │
│  └───────────│─────────────────│─────────┘  │ │  └─────────────│───────────────│────────┘  │
│              │                 │            │ │                │               │           │
└──────────────│─────────────────│────────────┘ └────────────────│───────────────│───────────┘
               │                 │                               │               │
               │    ┌─ CROSS-REGION REPLICATION ──────────────┐  │               │
               │    │                                         │  │               │
               └────│──── Aurora Global DB (<1s lag) ─────────│──┘               │
                    │                                         │                  │
                    │──── ElastiCache Global DS (~1s lag) ────│──────────────────┘
                    │                                         │
                    └─────────────────────────────────────────┘


 TRAFFIC FLOW
 ════════════
 Internet ──▶ Route 53 ──▶ CloudFront + WAF ──▶ ALB
          ──▶ Istio Ingress GW ──▶ Web Server
          ──▶ External API (gRPC) ──▶ Internal API (gRPC)
          ──▶ SQS (VPC Endpoint) ──▶ Payment Processor (PCI Nodes)
          ──▶ Network Firewall (FQDN) ──▶ NAT GW ──▶ External Processors

 Response: HTTP 202 Accepted + transaction ID (sub-second)
           Client polls GET /v1/transactions/{id} for terminal status


 LEGEND
 ══════
 ┌───────┐
 │       │    Service / component box
 └───────┘
 ──────▶      Active traffic flow
 ─ ─ ─ ▶      Failover / async replication path
 │  ▼         Vertical connector and direction

 ALB          Application Load Balancer (SG: CloudFront prefix list)
 NFW          AWS Network Firewall (FQDN-based egress filtering)
 NAT GW       NAT Gateway (1 per AZ, stable EIP for egress)
 PCI Nodes    Dedicated EKS node group (taint: pci=true:NoSchedule)
 SQS          Amazon SQS via VPC Endpoint (outside Istio mesh)
 /22, /20     Subnet CIDR size per AZ (3 AZs per region)


 SECURITY LAYERS (defense in depth)
 ═══════════════
 Edge:       CloudFront ──▶ WAF v2 ──▶ Shield Advanced
 Network:    Security Groups (7) ──▶ NACLs ──▶ Network Firewall ──▶ VPC Endpoints
 Workload:   Istio STRICT mTLS ──▶ AuthorizationPolicy ──▶ OPA/Gatekeeper ──▶ Falco
 Data:       KMS CMKs (4 keys) ──▶ Secrets Manager ──▶ IRSA ──▶ Macie
 Audit:      CloudTrail ──▶ GuardDuty ──▶ Inspector ──▶ Security Hub
```
