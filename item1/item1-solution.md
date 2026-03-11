# AWS Network Architecture: Global Payment Services Platform

## Executive Summary

This document presents a production-ready AWS architecture for a global payment services platform processing financial transactions across 6 core services. The design targets PCI-DSS v4.0 compliance (assessed via Report on Compliance (ROC), as required for a Level 1 service provider processing >6M transactions annually) with a multi-region active-passive deployment on Amazon EKS with Istio service mesh.

Key architectural choices:

- **Three-tier VPC** with public, private-app, and isolated-data subnets across 3 AZs per region
- **EKS + Istio** for container orchestration and zero-trust service mesh with strict mTLS
- **Aurora PostgreSQL Global Database** for sub-second cross-region replication
- **AWS Network Firewall** for FQDN-based egress filtering in the payment CDE
- **Warm standby DR** in eu-west-1 with sub-5-minute RTO
- **Defense in depth** at every layer: WAF, Shield Advanced, Network Firewall, SGs, NACLs, Istio AuthorizationPolicies, OPA/Gatekeeper, KMS encryption, and Macie for PAN detection

---

## Architecture Diagrams

### Diagram 1: High-Level Overview

```mermaid
graph LR
    Users([Internet]) --> R53[Route 53 + ARC]
    R53 --> CF[CloudFront + WAF]
    CF --> Primary
    CF -.->|failover| DR

    subgraph Primary["us-east-1 (Active)"]
        ALB1[ALB] --> EKS1[EKS + Istio]
        EKS1 --> Data1[(Aurora + Redis)]
        EKS1 -->|Network Firewall| NAT1[NAT GW] --> PSP([Payment Processors])
    end

    subgraph DR["eu-west-1 (Passive)"]
        ALB2[ALB] --> EKS2[EKS Warm Standby]
        Data2[(Aurora Reader + Redis Replica)]
    end

    Data1 -.->|async replication| Data2

    classDef active fill:#e1f5fe,stroke:#0277bd
    classDef passive fill:#fff3e0,stroke:#e65100
    classDef global fill:#f3e5f5,stroke:#6a1b9a
    classDef external fill:#f5f5f5,stroke:#616161

    class ALB1,EKS1,NAT1 active
    class ALB2,EKS2 passive
    class R53,CF global
    class Users,PSP external
    class Data1 active
    class Data2 passive
```

### Diagram 2: VPC Network Layout

```mermaid
graph LR
    subgraph VPC["VPC us-east-1 10.0.0.0/16"]
        subgraph PubAZ["Public /22"]
            ALB[ALB<br/>SG: CF prefix list]
            NFW[Network Firewall<br/>FQDN allowlist]
            NAT[NAT GW x3<br/>1 per AZ]
        end

        subgraph AppAZ["App /20"]
            EKS_GEN[General Nodes<br/>Web, APIs, System<br/>3 AZs]
            EKS_PCI[PCI Nodes<br/>Payment Processor<br/>taint: pci=true]
        end

        subgraph DataAZ["Data /22 -- Isolated"]
            AUR[(Aurora PG<br/>Writer + 2 Readers)]
            RED[(ElastiCache Redis<br/>Cluster Mode)]
        end

        subgraph VPCE["VPC Endpoints"]
            EP[ECR, S3, KMS<br/>Secrets Mgr, STS<br/>CW Logs, X-Ray, SQS]
        end
    end

    IGW([Internet GW]) --> PubAZ
    AppAZ -->|egress via NFW| PubAZ
    AppAZ -->|5432, 6379| DataAZ
    AppAZ -->|443| VPCE
    DataAZ -.-x|no internet route| IGW

    classDef pub fill:#e8eaf6,stroke:#283593
    classDef app fill:#e1f5fe,stroke:#0277bd
    classDef data fill:#e8f5e9,stroke:#2e7d32
    classDef endpoint fill:#fce4ec,stroke:#c62828

    class ALB,NFW,NAT pub
    class EKS_GEN,EKS_PCI app
    class AUR,RED data
    class EP endpoint
```

### Diagram 3: EKS Service Architecture

```mermaid
graph LR
    ALB([ALB]) --> IG[Istio Ingress GW]

    subgraph Mesh["Istio Mesh (STRICT mTLS)"]
        IG -->|mTLS| WEB[Web Server]
        WEB -->|gRPC| EAPI[External API]
        EAPI -->|gRPC| IAPI[Internal API]
    end

    IAPI -->|HTTPS via VPC Endpoint| SQS[[SQS Queue]]
    SQS -->|HTTPS via VPC Endpoint| PAY[Payment Processor]

    IAPI -->|TLS| REDIS[(Redis)]
    IAPI -->|TLS| AURORA[(Aurora PG)]
    PAY -->|TLS| AURORA
    PAY -->|TLS| REDIS
    PAY -->|TLS| NFW[Network Firewall]
    NFW --> EXT([External Processors])

    subgraph Scaling["Auto-Scaling"]
        direction TB
        HPA[HPA: CPU, RPS]
        KEDA[KEDA: SQS depth]
        KARP[Karpenter: Nodes]
    end

    classDef svc fill:#e1f5fe,stroke:#0277bd
    classDef data fill:#e8f5e9,stroke:#2e7d32
    classDef infra fill:#fff9c4,stroke:#f57f17
    classDef queue fill:#f3e5f5,stroke:#6a1b9a
    classDef scale fill:#e0e0e0,stroke:#616161
    classDef pci fill:#fce4ec,stroke:#c62828

    class WEB,EAPI,IAPI,IG svc
    class PAY pci
    class REDIS,AURORA data
    class NFW infra
    class SQS queue
    class HPA,KEDA,KARP scale
```

### Diagram 4: Security and Compliance Layers

```mermaid
graph TB
    subgraph Edge["Edge Security"]
        CF[CloudFront] --> WAF[AWS WAF v2<br/>OWASP, rate limit, geo]
        WAF --> SHIELD[Shield Advanced<br/>L3/L4/L7 DDoS]
    end

    subgraph Network["Network Security"]
        SG[Security Groups<br/>7 groups, least privilege]
        NACL[NACLs<br/>Stateless per subnet tier]
        NFW[Network Firewall<br/>FQDN egress allowlist]
        VPCE[VPC Endpoints<br/>No public internet for AWS APIs]
    end

    subgraph Workload["Workload Security"]
        MTLS[Istio STRICT mTLS<br/>All east-west traffic]
        AUTHZ[Istio AuthorizationPolicy<br/>Service-level access control]
        OPA[OPA / Gatekeeper<br/>Admission control]
        FALCO[Falco<br/>Runtime anomaly detection]
        FIM[FIM<br/>Image + IaC integrity]
    end

    subgraph Data["Data Protection"]
        KMS[KMS CMKs<br/>4 keys: Aurora, Redis, EBS, PAN]
        SM[Secrets Manager<br/>Auto-rotation, cross-region]
        IRSA[IRSA<br/>Per-service IAM roles]
        MACIE[Macie<br/>PAN-in-logs detection]
    end

    subgraph Audit["Monitoring + Audit"]
        CT[CloudTrail<br/>7-year retention]
        GD[GuardDuty<br/>EKS runtime monitoring]
        INSP[Inspector<br/>ECR + node scanning]
        SH[Security Hub<br/>PCI-DSS compliance dashboard]
    end

    GD --> SH
    INSP --> SH
    CT --> SH
    MACIE --> SH

    classDef edge fill:#f3e5f5,stroke:#6a1b9a
    classDef net fill:#e8eaf6,stroke:#283593
    classDef work fill:#e1f5fe,stroke:#0277bd
    classDef protect fill:#e8f5e9,stroke:#2e7d32
    classDef audit fill:#fce4ec,stroke:#c62828

    class CF,WAF,SHIELD edge
    class SG,NACL,NFW,VPCE net
    class MTLS,AUTHZ,OPA,FALCO,FIM work
    class KMS,SM,IRSA,MACIE protect
    class CT,GD,INSP,SH audit
```

### Diagram 5: Observability Pipeline

```mermaid
graph LR
    subgraph Sources["Data Sources"]
        APP[Application Pods]
        ISTIO[Istio Sidecars]
        AWS_SVC[AWS Services<br/>ALB, Aurora, Redis]
        VPC_FL[VPC Flow Logs]
        NFW_LOG[Network Firewall Logs]
        TRAIL[CloudTrail]
    end

    subgraph Collectors["Collection"]
        FB[Fluent Bit<br/>DaemonSet]
        OTEL[OTel Collector]
    end

    subgraph Metrics["Metrics Pipeline"]
        AMP[Managed Prometheus<br/>150-day retention]
        AMG[Managed Grafana<br/>Dashboards + Alerts]
    end

    subgraph Logs["Logging Pipeline"]
        CWL[CloudWatch Logs<br/>90-day hot]
        S3[S3 Archive<br/>7-year PCI retention]
        MACIE[Macie<br/>PAN scanning]
    end

    subgraph Traces["Tracing Pipeline"]
        XRAY[AWS X-Ray<br/>End-to-end traces]
    end

    subgraph Alerting["Alert Routing"]
        CWA[CloudWatch Alarms]
        SNS[SNS]
        PD[PagerDuty<br/>P1/P2]
        SLACK[Slack<br/>P3]
    end

    APP --> FB
    APP --> OTEL
    ISTIO --> OTEL
    AWS_SVC --> AMP
    VPC_FL --> S3
    NFW_LOG --> CWL
    TRAIL --> S3

    FB --> CWL
    OTEL --> AMP
    OTEL --> XRAY

    CWL --> S3
    S3 --> MACIE
    AMP --> AMG

    AMG --> CWA
    CWA --> SNS
    SNS --> PD
    SNS --> SLACK

    classDef source fill:#e1f5fe,stroke:#0277bd
    classDef collect fill:#fff9c4,stroke:#f57f17
    classDef metric fill:#e8f5e9,stroke:#2e7d32
    classDef log fill:#e8eaf6,stroke:#283593
    classDef trace fill:#f3e5f5,stroke:#6a1b9a
    classDef alert fill:#fce4ec,stroke:#c62828

    class APP,ISTIO,AWS_SVC,VPC_FL,NFW_LOG,TRAIL source
    class FB,OTEL collect
    class AMP,AMG metric
    class CWL,S3,MACIE log
    class XRAY trace
    class CWA,SNS,PD,SLACK alert
```

### Diagram 6: PCI-DSS Cardholder Data Environment (CDE) Scope

```mermaid
graph TB
    subgraph CDE["IN SCOPE -- CDE"]
        direction TB
        PCI_NODES[PCI-Tainted EKS Nodes<br/>Dedicated node group]
        PAY_PODS[Payment Processor Pods<br/>PAN encrypt/decrypt]
        SQS_Q[SQS Payment Queue<br/>Contains transaction IDs +<br/>encrypted PAN references]
        KMS_PAN[KMS CMK<br/>PAN encryption key]
        AURORA_CDE[(Aurora PostgreSQL<br/>Encrypted cardholder records)]
        NFW_EGR[Network Firewall<br/>FQDN-filtered egress to processors]
        NAT_EGR[NAT Gateway<br/>Stable EIP egress]

        PCI_NODES --- PAY_PODS
        PAY_PODS --> KMS_PAN
        PAY_PODS --> AURORA_CDE
        PAY_PODS --> NFW_EGR --> NAT_EGR
    end

    subgraph Connected["CONNECTED TO CDE"]
        INT_API[Internal API Pods<br/>Enqueues to SQS, reads Aurora]
        REDIS_C[(ElastiCache Redis<br/>Idempotency keys, session cache)]
        SM_C[Secrets Manager<br/>DB creds, processor API keys]
    end

    subgraph OutOfScope["OUT OF SCOPE"]
        WEB_OOS[Web Server Pods]
        EXT_OOS[External API Pods]
        CF_OOS[CloudFront / WAF / ALB]
        OBS_OOS[Observability Stack<br/>No PAN in logs - Macie verified]
    end

    INT_API --> SQS_Q
    INT_API --> AURORA_CDE
    INT_API --> REDIS_C
    SM_C --> PAY_PODS

    classDef cde fill:#fce4ec,stroke:#c62828,stroke-width:3px
    classDef connected fill:#fff3e0,stroke:#e65100,stroke-width:2px
    classDef oos fill:#e8f5e9,stroke:#2e7d32,stroke-dasharray:5 5

    class PCI_NODES,PAY_PODS,SQS_Q,KMS_PAN,AURORA_CDE,NFW_EGR,NAT_EGR cde
    class INT_API,REDIS_C,SM_C connected
    class WEB_OOS,EXT_OOS,CF_OOS,OBS_OOS oos
```

---

## VPC Design & Subnet Layout

### Regional Allocation

| Region | Role | VPC CIDR |
|--------|------|----------|
| us-east-1 (N. Virginia) | Primary / Active | `10.0.0.0/16` |
| eu-west-1 (Ireland) | Passive / DR | `10.1.0.0/16` |

Each `/16` provides 65,536 addresses -- sufficient for aggressive pod scaling with EKS VPC CNI (which assigns a real VPC IP to every pod). Non-overlapping CIDRs are maintained as a hygiene practice, though cross-region replication uses AWS-managed backbone networks: Aurora Global Database replicates via the Aurora storage layer, and ElastiCache Global Datastore replicates over AWS's internal network -- neither requires VPC peering.

### Three-Tier Subnet Layout (per AZ, 3 AZs per region)

| Tier | CIDR (AZ-a) | CIDR (AZ-b) | CIDR (AZ-c) | IPs/AZ | Route Table | Contents |
|------|-------------|-------------|-------------|--------|-------------|----------|
| **Public** | `10.0.0.0/22` | `10.0.4.0/22` | `10.0.8.0/22` | 1,022 | IGW route | ALB, NAT GW, Network Firewall endpoints |
| **Private (App)** | `10.0.16.0/20` | `10.0.32.0/20` | `10.0.48.0/20` | 4,094 | NAT GW route (via Network Firewall) | EKS worker nodes, all application pods |
| **Isolated (Data)** | `10.0.64.0/22` | `10.0.68.0/22` | `10.0.72.0/22` | 1,022 | No IGW, no NAT | Aurora PostgreSQL, ElastiCache Redis |

**Why three tiers instead of two?** PCI-DSS requires the Cardholder Data Environment (CDE) to reside in a fully isolated network segment. The isolated data subnets have zero routes to the internet in either direction -- no IGW, no NAT Gateway. This ensures that even if an attacker gains access to the data tier, they cannot exfiltrate data via the network. Mixing app and data workloads in a single "private" tier would violate PCI-DSS network segmentation requirements (Req 1).

**Why /20 for app subnets?** EKS with VPC CNI assigns a real VPC IP to every pod. With 6 services scaling to 50+ replicas each, plus system pods (CoreDNS, istiod, Fluent Bit, OTel collectors, Karpenter), a single AZ easily needs 500+ IPs during peak. The /20 provides 4,094 IPs per AZ -- ample headroom. Smaller allocations (/23 = 512 IPs) risk IP exhaustion during scale events.

### Core Network Components

- **Internet Gateway**: One per VPC for inbound/outbound internet connectivity
- **NAT Gateway**: One per AZ (3 total) for HA and to avoid cross-AZ data transfer charges
- **AWS Network Firewall**: Stateful FQDN-based egress filtering in the egress path between private subnets and NAT Gateway
- **VPC Endpoints** (Interface + Gateway): ECR, S3, KMS, Secrets Manager, STS, CloudWatch Logs, CloudWatch Metrics, X-Ray, ElastiCache API -- keeps AWS API traffic off the public internet
- **Separate route tables**: Per subnet tier with distinct routing policies

---

## Service-to-AWS Mapping

### a) Web Server

| Component | Choice |
|-----------|--------|
| Compute | EKS pods (managed node groups) |
| Load Balancer | ALB via AWS Load Balancer Controller |
| CDN | Amazon CloudFront |
| WAF | AWS WAF v2 on CloudFront + ALB |
| DDoS | AWS Shield Advanced |

CloudFront provides global edge caching for static assets, TLS termination at the edge, and geographic restrictions for compliance. WAF is attached at both CloudFront (blocks at the edge before traffic reaches the region) and ALB (defense-in-depth). The ALB security group restricts inbound to the CloudFront managed prefix list only, preventing direct internet access that would bypass WAF.

CloudFront origin failover group is configured with the primary ALB (us-east-1) and secondary ALB (eu-west-1), providing CDN-level failover independent of DNS propagation delays.

*Why ALB over NLB?* The web server handles HTTP/HTTPS traffic needing path-based routing, WebSocket support, and WAF integration. ALB provides L7 inspection; NLB operates at L4 only.

### b) External API Service

| Component | Choice |
|-----------|--------|
| Compute | EKS pods in private app subnets |
| Ingress | ALB (internet-facing) with WAF v2 |
| Routing | Istio VirtualService for path routing, rate limiting, circuit breaking |
| Auth | Amazon Cognito for user auth, API keys via Secrets Manager for service auth |

Since Istio is already running, the External API benefits from Istio's circuit breaking, retry policies, timeout management, and mTLS -- all configured declaratively via Kubernetes CRDs. Adding API Gateway would create a second ingress path, an extra network hop (~30ms), and a separate billing dimension.

### c) Internal API Service

| Component | Choice |
|-----------|--------|
| Compute | EKS pods in private app subnets |
| Routing | Istio mesh-only (ClusterIP, no external ingress) |
| Service Discovery | Kubernetes DNS + Istio service registry |
| Auth | Istio mTLS (STRICT mode) for automatic pod-to-pod encryption and identity |
| Protocol | gRPC for high-throughput internal calls (HTTP/2 multiplexing, binary serialization) |

Internal APIs are never internet-reachable. Istio AuthorizationPolicies restrict which services can communicate (e.g., only External API can call Internal API). gRPC provides lower serialization overhead and HTTP/2 multiplexing compared to REST/JSON, improving internal call performance.

### d) Payment Processor Integration Service

| Component | Choice |
|-----------|--------|
| Compute | EKS pods on **dedicated PCI node group** (tainted: `pci=true:NoSchedule`) |
| Egress | **AWS Network Firewall** (FQDN allowlist) -> NAT Gateway -> external processor APIs |
| Queue | **Amazon SQS** between Internal API and Payment Processor for burst absorption and retry |
| Secrets | AWS Secrets Manager (auto-rotation, cross-region replication) |
| Encryption | AWS KMS CMK for cardholder data encryption (envelope encryption) |
| Audit | CloudTrail logging all KMS/Secrets Manager API calls |

**Dedicated PCI node group**: PCI-DSS requires CDE segmentation. The taint `pci=true:NoSchedule` ensures non-payment workloads cannot be co-scheduled on these nodes. Combined with Kubernetes namespace isolation and Istio AuthorizationPolicies, this provides compute-level, network-level, and application-level CDE segmentation.

**AWS Network Firewall for egress**: This is the most critical security control in the architecture. Payment processors change IPs frequently, making IP-based Security Group allowlisting fragile. Network Firewall provides stateful FQDN-based rules (e.g., allow `api.stripe.com`, `api.adyen.com` -- deny everything else) at the VPC network layer. Even if an attacker compromises a pod and bypasses the Istio sidecar (e.g., raw sockets, iptables manipulation), the Network Firewall still blocks egress to non-allowlisted domains. This is defense-in-depth that Istio Egress Gateway alone cannot provide.

**SQS decoupling**: An SQS queue between the Internal API and Payment Processor provides burst absorption during traffic spikes, automatic retry with exponential backoff for transient failures, and a dead-letter queue (DLQ) for persistently failed payments requiring manual investigation. This prevents the payment processor from being overwhelmed and ensures no payment request is lost.

**DLQ remediation workflow**: The main queue's redrive policy sends messages to the DLQ after `maxReceiveCount=3` failed processing attempts. DLQ messages retain the original encrypted envelope (PAN never appears in plaintext in SQS). A CloudWatch alarm fires on `ApproximateNumberOfMessagesVisible > 0` on the DLQ (P1 severity, PagerDuty). The operations team triages via a secure admin tool that can decrypt and inspect individual messages within the CDE. After root-cause resolution, the SQS DLQ redrive API (`StartMessageMoveTask`) replays messages back to the main queue. DLQ retention is set to 14 days (maximum) to prevent message loss during extended incidents.

*Why Secrets Manager over HashiCorp Vault?* Secrets Manager is fully managed with native IAM integration, automatic Lambda-based rotation, and cross-region replication for DR. Vault is more flexible but self-managed, adding operational burden that conflicts with the fully-managed-services constraint.

### e) Redis Cache

| Component | Choice |
|-----------|--------|
| Service | Amazon ElastiCache for Redis (cluster mode enabled) |
| Subnet | Isolated (data) subnets |
| Encryption | In-transit (TLS) + at-rest (KMS CMK) |
| Auth | Redis AUTH token stored in Secrets Manager |
| HA | Multi-AZ with automatic failover, 1 replica per shard |
| DR | ElastiCache Global Datastore for cross-region replication |

Cluster mode enables horizontal sharding for write scaling. The cache stores session data (60s TTL), idempotency keys (300s TTL), rate limit counters (60s TTL), and frequently queried configuration (300s TTL). Redis is purely a caching layer backed by Aurora -- not a primary data store.

*Why ElastiCache over MemoryDB?* MemoryDB adds durable transaction logs for Redis-as-a-database use cases. Since Redis serves purely as a cache here, MemoryDB's durability adds cost and microseconds of write latency for a guarantee I don't need.

### f) Relational Database

| Component | Choice |
|-----------|--------|
| Service | Amazon Aurora PostgreSQL |
| Subnet | Isolated (data) subnets, in DB subnet group |
| Encryption | At-rest (KMS CMK), in-transit (TLS enforced via `rds.force_ssl=1`) |
| HA | Multi-AZ cluster (writer in AZ-a, readers in AZ-b and AZ-c), ~30s failover |
| DR | Aurora Global Database (cross-region read replica in eu-west-1, <1s replication lag) |
| Connection Pooling | PgBouncer deployed as sidecar container per pod (transaction mode) |
| Backup | Automated backups (35-day retention), continuous point-in-time recovery |

*Why Aurora PostgreSQL over standard RDS?* Aurora provides 5x throughput, automatic storage scaling to 128 TiB, faster failover (~30s vs ~60-120s), and Global Database for cross-region replication -- capabilities standard RDS lacks. PostgreSQL's stricter ACID semantics and row-level security make it the preferred engine for financial workloads.

*Why PgBouncer sidecar over RDS Proxy?* PgBouncer in transaction mode adds near-zero latency (same pod network namespace). RDS Proxy adds ~1ms per query and an hourly cost per vCPU. For payment transaction processing where every millisecond of database latency matters, PgBouncer's performance advantage outweighs RDS Proxy's operational convenience. PgBouncer limits per-pod connections to 5, preventing Aurora from being overwhelmed during scaling events.

---

## Traffic Flow

### End-to-End: Internet to Data Layer

```
Internet User
    |
    v
Route 53 (failover routing, Route 53 ARC for coordinated failover)
    |
    v
CloudFront (edge caching, WAF rules, TLS termination, origin failover)
    |
    v
AWS WAF v2 (OWASP top 10, rate limiting, geo-blocking, bot control)
    |
    v
AWS Shield Advanced (L3/L4/L7 DDoS protection)
    |
    v
ALB (public subnet, SG restricted to CloudFront prefix list)
    |
    v
Istio Ingress Gateway (private subnet, mTLS initiation)
    |
    v
Web Server pods --> External API pods --> Internal API pods
    |                                          |
    |                                     SQS Queue
    |                                          |
    |                                          v
    |                                 Payment Processor pods
    |                                    |            |
    |                              (KMS encrypt)      |
    |                                    |            |
    |                            Network Firewall     |
    |                                    |            |
    |                               NAT Gateway       |
    |                                    |            |
    |                            External Processor   |
    v                                                 v
ElastiCache Redis  <---------------------------  Aurora PostgreSQL
(isolated subnet, TLS + AUTH)               (isolated subnet, TLS enforced)
```

### Payment Transaction Flow (Detailed)

1. User submits payment via HTTPS to `pay.example.com`
2. Route 53 resolves to CloudFront distribution (Route 53 ARC validates DR readiness in background)
3. CloudFront terminates TLS at edge, applies WAF rules, forwards cache miss to primary ALB origin
4. ALB verifies CloudFront origin header, routes to healthy Istio Ingress Gateway pods
5. Istio Ingress Gateway applies rate limits, initiates mTLS to Web Server pods
6. Web Server validates session, forwards payment request to External API via mesh (gRPC)
7. External API authenticates request (JWT), validates input schema, routes to Internal API (gRPC)
8. Internal API checks Redis for idempotency key (prevents duplicate charges), encrypts PAN with KMS (envelope encryption), stores encrypted cardholder record in Aurora as PENDING
9. Internal API enqueues payment request to SQS with transaction ID (PAN is already encrypted -- only ciphertext reference in the message)
10. Payment Processor dequeues request, decrypts PAN with KMS, calls external processor (Stripe/Adyen) with plaintext PAN via Network Firewall -> NAT Gateway over TLS 1.2+
11. Payment Processor updates transaction status in Aurora, invalidates Redis cache entry
12. Response flows back through the mesh with distributed tracing headers (W3C TraceContext) at each hop

The External API returns an immediate HTTP 202 Accepted with the transaction ID. The client polls `GET /v1/transactions/{id}` for terminal status (completed/failed). This decouples the user-facing response time from payment processor latency -- the user sees sub-second acknowledgment regardless of how long the external processor takes.

### East-West Traffic

All inter-service communication flows through Istio sidecar proxies (Envoy):
- mTLS enforced via `PeerAuthentication` policy (STRICT mode globally)
- `AuthorizationPolicy` CRDs restrict service-to-service communication (e.g., only Internal API can reach Payment Processor)
- Kubernetes `NetworkPolicy` provides CNI-level enforcement as a backstop

### Egress Traffic

- **Payment processor calls**: Pod -> AWS Network Firewall (FQDN allowlist, primary enforcement) -> NAT Gateway (EIP for stable egress IP) -> external APIs. Network Firewall is the authoritative egress control -- it cannot be bypassed from within a pod. Istio Egress Gateway is intentionally omitted from the egress path to avoid redundancy; Network Firewall provides stronger guarantees at the network layer.
- **AWS API calls**: VPC Interface/Gateway Endpoints (never traverse the internet)
- All other egress: denied by default (Network Firewall default-deny rule)

---

## Security Controls (PCI-DSS v4.0)

### Requirement-Level Mapping

| PCI Req | Requirement | Implementation |
|---------|-------------|----------------|
| 1 | Network security controls | VPC three-tier segmentation, NACLs, Security Groups, Istio NetworkPolicies, AWS Network Firewall |
| 2 | Secure configurations | CIS Benchmarks for EKS, hardened AMIs, OPA/Gatekeeper admission policies, Istio security policies |
| 3 | Protect stored account data | KMS CMK encryption at rest (Aurora, ElastiCache, EBS), application-level PAN encryption via envelope encryption, Amazon Macie scanning for accidental PAN in logs |
| 4 | Protect data in transit | TLS 1.2+ everywhere, Istio STRICT mTLS, Aurora TLS enforced (`rds.force_ssl=1`), ElastiCache TLS |
| 5 | Malicious software protection | ECR image scanning (Inspector), Falco runtime security on EKS, OPA/Gatekeeper admission controls |
| 6 | Secure development | CI/CD with SAST/DAST, ECR vulnerability scanning, Dependabot, signed container images |
| 7 | Restrict access (need-to-know) | IRSA per service, K8s RBAC, Istio AuthorizationPolicy, KMS key policies |
| 8 | Identify and authenticate | IAM Identity Center with MFA, IRSA for service identity, Redis AUTH, Aurora TLS client certs |
| 9 | Physical access | AWS-managed (SOC 2 Type II, PCI-DSS certified data centers) |
| 10 | Log and monitor | CloudTrail (all regions), VPC Flow Logs, Istio access logs, CloudWatch, 7-year retention to S3 |
| 11 | Test security regularly | AWS Inspector, GuardDuty (EKS runtime monitoring), penetration testing, FIM at container/IaC layers |
| 12 | Information security policies | Organizational policies, SCPs for AWS Organizations guardrails, IAM permission boundaries |

### Security Groups

| SG Name | Inbound | Outbound | Attached To |
|---------|---------|----------|-------------|
| `sg-alb-public` | 443/tcp from **CloudFront managed prefix list** | All to `sg-eks-nodes` | Internet-facing ALB |
| `sg-eks-nodes` | All from `sg-alb-public`, All from self | 5432/tcp to `sg-aurora`, 6379/tcp to `sg-redis`, 443/tcp to VPC endpoints, all to `sg-nfw` | EKS general worker nodes |
| `sg-eks-pci-nodes` | All from `sg-eks-nodes` | 5432/tcp to `sg-aurora`, 6379/tcp to `sg-redis`, all to `sg-nfw` | PCI-dedicated EKS nodes |
| `sg-nfw` | All from `sg-eks-nodes`, `sg-eks-pci-nodes` | All to NAT GW | Network Firewall endpoints |
| `sg-aurora` | 5432/tcp from `sg-eks-nodes`, `sg-eks-pci-nodes` | None | Aurora cluster |
| `sg-redis` | 6379/tcp from `sg-eks-nodes`, `sg-eks-pci-nodes` | None | ElastiCache cluster |
| `sg-vpc-endpoints` | 443/tcp from `sg-eks-nodes`, `sg-eks-pci-nodes` | None | VPC Interface Endpoints |

**Residual risk note**: `sg-eks-nodes` (general worker nodes) has outbound rules to `sg-aurora` and `sg-redis`. This means a compromised general pod could theoretically reach data-tier endpoints. Compensating controls that mitigate this risk: (1) Istio AuthorizationPolicies restrict which service identities can connect to Aurora/Redis at the mesh layer, (2) Aurora and Redis require authentication (password-based auth via Secrets Manager with automatic 30-day rotation for Aurora, AUTH token for Redis), (3) Kubernetes NetworkPolicies provide CNI-level enforcement as a backstop, (4) Falco runtime detection flags unexpected outbound connections from general pods. Tightening SGs to per-service granularity is possible but impractical with EKS VPC CNI (pods share node ENIs) -- the compensating controls provide equivalent protection at higher layers.

### NACLs

| NACL | Subnet Tier | Inbound | Outbound |
|------|-------------|---------|----------|
| `nacl-public` | Public | Allow 443 from `0.0.0.0/0`, allow ephemeral (1024-65535) from VPC CIDR | Allow all to VPC CIDR, allow ephemeral to `0.0.0.0/0` |
| `nacl-private-app` | Private (App) | Allow all from VPC CIDR | Allow all to VPC CIDR |
| `nacl-isolated-data` | Isolated (Data) | Allow 5432/6379 from `10.0.16.0/20`, `10.0.32.0/20`, `10.0.48.0/20` only | Allow ephemeral to `10.0.16.0/20`, `10.0.32.0/20`, `10.0.48.0/20` only |

### Istio Authorization Example

```yaml
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: payment-processor-access
  namespace: payment
spec:
  selector:
    matchLabels:
      app: payment-processor
  action: ALLOW
  rules:
  - from:
    - source:
        principals:
        - "cluster.local/ns/payment/sa/internal-api"
```

### Encryption Strategy

| Layer | Mechanism | Key Management |
|-------|-----------|---------------|
| Aurora at rest | AES-256 | KMS CMK `alias/payment-aurora-cmk`, auto-rotation |
| ElastiCache at rest | AES-256 | KMS CMK `alias/payment-redis-cmk`, auto-rotation |
| EBS volumes at rest | AES-256 | KMS CMK `alias/payment-ebs-cmk` |
| External traffic in transit | TLS 1.2+ | ACM certificates, auto-renewal |
| Mesh traffic in transit | mTLS | Istio integrated with AWS Private CA: root CA (RSA 4096, 3-5 year validity, offline), intermediate CA (RSA 2048, annual rotation, used by istiod for workload cert signing). Workload certs auto-rotated every 24h by Istio. Private CA provides FIPS 140-2 Level 3 HSM-backed key storage, eliminating the need to manage istiod's built-in CA keys. |
| Aurora in transit | PostgreSQL TLS | `rds.force_ssl=1` parameter |
| Redis in transit | TLS | ElastiCache in-transit encryption |
| PAN data (application-level) | AES-256 envelope encryption | KMS CMK `alias/payment-pan-cmk` |

### IAM & IRSA

| Service | ServiceAccount | IAM Role | Scoped Permissions |
|---------|---------------|----------|--------------------|
| Web Server | `web-server-sa` | `role-payment-web` | CloudWatch:PutMetricData, X-Ray:PutTraceSegments |
| External API | `external-api-sa` | `role-payment-ext-api` | Cognito:*, CloudWatch:*, Secrets Manager (own secrets only) |
| Internal API | `internal-api-sa` | `role-payment-int-api` | SQS:SendMessage, CloudWatch:*, Secrets Manager (DB creds, Redis AUTH) |
| Payment Processor | `payment-proc-sa` | `role-payment-processor` | KMS:Encrypt/Decrypt (PAN key only), SQS:ReceiveMessage/DeleteMessage, Secrets Manager (processor keys), CloudWatch:* |

### Additional Security Services

| Service | Purpose |
|---------|---------|
| AWS Shield Advanced | DDoS protection with 24/7 DRT, cost protection, L7 DDoS mitigation |
| AWS GuardDuty | Threat detection (EKS Audit Log + Runtime Monitoring) |
| AWS Inspector | Continuous vulnerability scanning of ECR images and EKS nodes |
| AWS Config | PCI-DSS managed conformance pack |
| AWS Security Hub | Aggregates GuardDuty, Inspector, Config findings; PCI-DSS compliance standard |
| Amazon Macie | Scans S3 log archives for accidentally persisted PANs (PCI Req 3) |
| VPC Flow Logs | Network traffic metadata to S3 (90-day hot, 7-year archive for PCI audit) |
| CloudTrail | API audit logging (all regions, management + data events for KMS/S3) |
| OPA/Gatekeeper | Admission control: reject pods missing security contexts, resource limits, required labels |
| Falco | Runtime security: detect anomalous container behavior (shell access, unexpected network connections) |
| FIM | File integrity monitoring at container image layer and IaC pipeline (PCI Req 11.5) |

---

## High Availability & Reliability

### Multi-AZ (Within Region)

| Component | HA Strategy |
|-----------|-------------|
| EKS Control Plane | AWS-managed, spans 3 AZs automatically |
| EKS Worker Nodes | Managed Node Groups across 3 AZs, pod anti-affinity rules |
| ALB | Automatically spans all configured AZ subnets |
| Aurora PostgreSQL | Writer in AZ-a, readers in AZ-b and AZ-c; auto-failover ~30s |
| ElastiCache Redis | Primary in AZ-a, replicas in AZ-b and AZ-c; auto-failover |
| NAT Gateway | One per AZ (3 total) for AZ-independent egress |
| Network Firewall | Endpoints in each AZ for symmetric routing |
| Istio Control Plane | 3 istiod replicas with pod anti-affinity across AZs |

### Multi-Region Active-Passive Failover

**Primary**: us-east-1 handles 100% of production traffic.
**Passive**: eu-west-1 runs a warm standby with minimum replicas.

| Component | DR State | RPO | RTO |
|-----------|----------|-----|-----|
| EKS Cluster | Running, 1 replica per service | N/A | ~5 min (HPA scale-up) |
| Aurora Global Database | Cross-region reader, async replication | <1s typical lag | ~1 min (promote reader to writer) |
| ElastiCache Global Datastore | Cross-region replica, async replication | ~1s lag | ~1 min (promote) |
| Secrets Manager | Cross-region replication | Near-zero | Immediate |
| Route 53 ARC | Readiness checks + routing controls | N/A | ~30-60s (coordinated switch) |
| CloudFront | Origin failover group (primary + secondary ALB) | N/A | ~30s |
| SQS | Dual-write: Internal API publishes to SQS in both regions; idempotency keys prevent double-processing. **Failure mode**: If the DR-region SQS publish fails (network partition), the primary continues unblocked (fire-and-forget to DR). On failover, a reconciliation Lambda compares Aurora transaction records (replicated via Global Database) against DR SQS receipts and re-enqueues any missing messages. This bounds worst-case RPO to Aurora replication lag (<1s). | <1s (dual-write) | ~1 min (DR consumers already have messages) |

### Failover Sequence

1. **Route 53 ARC readiness check** continuously validates eu-west-1 warm standby readiness: EKS cluster passes `/healthz` on all system components (istiod, CoreDNS, Fluent Bit), Aurora Global Database replication lag <100ms (CloudWatch `AuroraGlobalDBReplicationLag`), Network Firewall rule groups synced via Terraform (drift detection in CI), ElastiCache Global Datastore replication lag <1s, synthetic `/healthz` probe from Route 53 health checker hits DR ALB -> Istio Ingress -> canary pod every 30s
2. **Route 53 health check** detects primary ALB unhealthy (3 consecutive failures at 10s intervals = 30s detection)
3. **Route 53 ARC routing control** switches DNS to eu-west-1 (coordinated with CloudFront origin failover)
4. **CloudFront origin failover** routes to secondary ALB simultaneously
5. **Aurora Global Database** promotes eu-west-1 reader to writer (automated via Lambda, ~60s)
6. **ElastiCache Global Datastore** promotes eu-west-1 replica to primary
7. **EKS HPA + Karpenter** scale pods and nodes in eu-west-1 from warm standby to full capacity

**Infrastructure parity**: Terraform modules and ArgoCD GitOps ensure both regions run identical configurations. ArgoCD ApplicationSets deploy the same manifests to both clusters.

### DR Validation

| Activity | Frequency | Scope | Success Criteria |
|----------|-----------|-------|------------------|
| Full failover drill | Monthly | Route 53 ARC switch, Aurora promote, EKS scale-up | End-to-end payment processed in eu-west-1 within 5 min |
| Aurora failover test | Monthly (alternating with full drill) | Promote DR reader to writer, validate write path | Write latency <100ms within 60s of promotion |
| Chaos injection (AWS FIS) | Bi-weekly | Random AZ failure, node termination, network partition | No P1 alerts, SQS messages fully processed |
| Synthetic transaction | Continuous (every 60s) | End-to-end payment through staging environment in each region | <500ms latency, 100% success rate |
| GameDay (team exercise) | Quarterly | Simulated multi-failure scenario (region + processor outage) | Team completes runbook within SLA |
| DR runbook review | Quarterly (after GameDay) | Update runbooks based on GameDay findings | All steps validated, stale references removed |

**AWS Fault Injection Simulator (FIS)** experiments target: EKS pod termination, AZ network disruption, Aurora failover, ElastiCache failover, and NAT Gateway failure. Results feed into the post-mortem process and inform SLA commitments.

### Failure Scenarios

| Failure | Mitigation | Impact |
|---------|------------|--------|
| Single AZ failure | Multi-AZ: traffic shifts to remaining AZs automatically | No user-visible impact |
| EKS node failure | Managed Node Group replaces; pods rescheduled via K8s | Brief pod restart (~30s) |
| Aurora writer failure | Auto-failover to reader in another AZ (~30s) | Brief read-only window |
| Redis primary failure | Auto-failover to replica (seconds) | Brief cache miss spike |
| Entire primary region failure | Route 53 ARC + CloudFront failover to eu-west-1 | <5 min RTO |
| Payment processor outage | Istio circuit breaker + SQS retry with backoff + DLQ | Graceful degradation |
| DNS propagation delay | CloudFront origin failover provides CDN-level fallback independent of DNS | <30s at CDN layer |

### Why Active-Passive Over Active-Active

**The core trade-off**: Active-passive accepts a sub-5-minute RTO during region failure in exchange for guaranteed data consistency and dramatically simpler operations. Active-active would provide near-zero RTO but introduces risks that are unacceptable for payment processing.

**Why active-active is risky for payments**:

1. **Double-charge risk**: If a user submits a payment and retries due to a network timeout, the retry may land in a different region. Without cross-region distributed locking (which adds 50-100ms latency per transaction), both regions may charge the card independently. Application-level idempotency helps but requires a globally consistent idempotency store -- which itself needs cross-region consensus.
2. **Split-brain during network partition**: If the inter-region link degrades, each region continues accepting writes independently. When connectivity restores, conflicting transaction records must be reconciled. For financial data, "last writer wins" is not acceptable -- manual reconciliation is expensive and error-prone.
3. **Distributed transaction complexity**: Payment flows touching Aurora, SQS, and external processor APIs would require saga patterns with compensating transactions. A failed payment in Region A that succeeded at the external processor requires a refund saga -- significantly increasing code complexity and failure modes.
4. **PCI audit scope expansion**: Active-active doubles the CDE surface area and requires proving consistency guarantees to the QSA. Active-passive's single-writer model is straightforward to audit.

**The trade-off is acceptable**: Sub-5-minute RTO means customers experience at most a brief interruption. For a payment platform processing typical e-commerce volumes, 5 minutes of degraded service is far less costly than the engineering complexity, operational risk, and potential double-charges of active-active.

**Evolution path**: If the business outgrows active-passive (e.g., revenue-per-minute makes even 5 minutes unacceptable), the next step is **regional partitioning** -- route EU customers to eu-west-1 and NA customers to us-east-1 permanently, with each region owning a disjoint partition of the data. This provides active-active availability without cross-region write conflicts, because each record has a single owning region. This is a business-driven evolution, not a day-one requirement.

---

## Scalability

### Pod Auto-Scaling

| Service | Min | Max | Scaling Metric | Target |
|---------|-----|-----|----------------|--------|
| Web Server | 3 | 30 | CPU utilization | 60% |
| External API | 3 | 50 | Requests/sec (Prometheus custom metric via KEDA) | 1000 RPS/pod |
| Internal API | 3 | 30 | CPU utilization | 65% |
| Payment Processor | 3 | 20 | SQS queue depth (KEDA) | 10 messages/pod |

HPA handles CPU/memory scaling; KEDA extends to custom metrics (SQS queue depth, Prometheus RPS). The Payment Processor scales based on queue depth rather than CPU -- ensuring throughput-proportional scaling.

### Node Auto-Scaling

Two strategies for two different requirements:

- **General nodes (Karpenter)**: Provisions right-sized nodes in ~60s, dynamically selects optimal instance types from a pool (m6i, m5, c6i), and consolidates underutilized nodes to reduce cost. Karpenter's speed and flexibility are ideal for bursty, heterogeneous workloads.
- **PCI nodes (EKS Managed Node Group)**: Fixed instance type, fixed ASG configuration, predictable and auditable. PCI QSAs prefer stable, well-documented compute for the CDE -- Karpenter's dynamic instance selection makes the CDE harder to audit. Managed Node Groups also integrate with EKS-managed rolling updates for patching.

| Node Group | Scaling | Instance Type | Purpose | Special Config |
|------------|---------|--------------|---------|----------------|
| `general` | Karpenter | m6i.xlarge (4 vCPU, 16 GiB), flexible pool | Web, External API, Internal API, system pods | Spans 3 AZs, consolidation enabled |
| `pci` | EKS Managed Node Group | m6i.xlarge (4 vCPU, 16 GiB), fixed | Payment Processor only | Taint `pci=true:NoSchedule`, spans 3 AZs, min 3 / max 9 nodes |

### Database & Cache Scaling

- **Aurora**: Up to 15 read replicas with auto-scaling based on CPU/connections. Aurora Serverless v2 is used for the reporting/analytics reader instance -- bursty ad-hoc queries (reconciliation reports, QSA audit queries) that run during business hours can scale from 0.5 to 128 ACUs, while the primary writer and real-time readers remain provisioned for predictable payment latency.
- **ElastiCache**: Cluster mode enables horizontal sharding. Add shards for write scaling, add replicas per shard for read scaling.

---

## Performance

### Caching Strategy

| Layer | Technology | TTL | Use Case |
|-------|-----------|-----|----------|
| Edge | CloudFront | 24h (static), 0s (API) | JS, CSS, images, fonts |
| Application | ElastiCache Redis | 60-300s | Session data, idempotency keys, rate limit counters, config |
| Database | Aurora buffer pool | Managed | Hot data pages |

### Connection Pooling

PgBouncer deployed as a sidecar container per pod in transaction mode. Limits per-pod connections to 5, preventing Aurora connection exhaustion during scaling events. Near-zero additional latency since PgBouncer runs in the same pod network namespace.

### CDN Configuration

```
CloudFront Distribution:
  Origins:
    - Primary: ALB us-east-1
    - Failover: ALB eu-west-1 (origin group)
  Cache Behaviors:
    - /static/*: Cache 24h, Brotli/gzip compress, no cookies forwarded
    - /api/*: No cache, forward all headers, TLS only
    - Default: Cache 5min, forward Host header
  Security:
    - TLS 1.2 minimum, TLSv1.3 preferred
    - Custom origin header for ALB verification
    - HSTS headers enforced
```

### Mesh Performance

- **gRPC for internal calls**: Binary serialization + HTTP/2 multiplexing reduces internal call overhead
- **Istio locality-aware load balancing**: Prefers same-AZ targets, saving ~0.5ms cross-AZ latency per hop
- **Sidecar resource limits**: 100m CPU request / 500m limit, 128Mi memory per Envoy sidecar to prevent resource starvation. These are starting-point values -- tune based on observed P99 CPU utilization. Payment Processor sidecars handling TLS termination for external processor responses may need higher limits (e.g., 200m request / 1000m limit) under load.
- **DestinationRule connection pooling**: Circuit breaking thresholds configured per service

---

## Observability

### Metrics

| Tool | Scope | Retention |
|------|-------|-----------|
| Amazon CloudWatch | AWS service metrics (ALB, Aurora, ElastiCache, EKS) | 15 months |
| Amazon Managed Prometheus (AMP) | Application metrics, Istio metrics, business KPIs | 150 days |
| Amazon Managed Grafana (AMG) | Dashboards, visualization, alerting | N/A (visualization layer) |

**Key Dashboards**: Payment transaction success/failure rate, P50/P95/P99 latency per service, Aurora replication lag + connections + deadlocks, Redis hit rate + evictions + memory, EKS node/pod utilization, Istio mesh error rates + circuit breaker trips, SQS queue depth + DLQ size.

### Logging

| Source | Destination | Retention |
|--------|------------|-----------|
| Application logs | CloudWatch Logs (Fluent Bit DaemonSet) | 90 days hot, S3 archive (7 years PCI) |
| Istio access logs | CloudWatch Logs | 90 days |
| VPC Flow Logs | S3 (Parquet format) | 90 days hot, 7-year archive |
| CloudTrail | S3 + CloudWatch Logs | 7 years (PCI Req 10) |
| Aurora audit/slow query | CloudWatch Logs | 90 days |
| WAF logs | S3 via Kinesis Data Firehose | 90 days |
| Network Firewall logs | S3 + CloudWatch Logs | 90 days |

Fluent Bit (not Fluentd) for the DaemonSet: 10x less memory (~15MB vs ~150MB), faster startup, native CRI log parser. Amazon Macie continuously scans the S3 log archive buckets for accidentally persisted PANs.

**Log immutability (PCI-DSS Req 10.3.3)**: All S3 log archive buckets use S3 Object Lock in Compliance mode (WORM -- write-once-read-many), preventing log deletion or modification for the full 7-year retention period. Logs are shipped to a dedicated cross-account log archive (separate AWS account under Organizations) where production administrators have no `s3:DeleteObject` or `s3:PutBucketPolicy` permissions. The archive account's bucket policy includes an explicit `Deny` on `s3:DeleteObject` for all principals except a break-glass role requiring dual approval.

### Distributed Tracing

OpenTelemetry Collector on EKS aggregates traces from Istio sidecars (W3C TraceContext propagation) and application instrumentation, exporting to AWS X-Ray for end-to-end visualization across ALB -> EKS -> Aurora.

### Alerting

| Alert | Condition | Severity | Channel |
|-------|-----------|----------|---------|
| Payment failure rate > 5% | 5-min rolling window | P1 | PagerDuty |
| SQS DLQ messages > 0 | Any | P1 | PagerDuty |
| Aurora replication lag > 5s | Sustained 3 min | P2 | PagerDuty |
| EKS node NotReady | Any node | P2 | PagerDuty + Slack |
| WAF block rate > 10x baseline | 5-min window | P3 | Slack |
| ElastiCache evictions > 0 | Any | P3 | Slack |
| CloudTrail unauthorized API calls | Any | P2 | Security Hub + Slack |
| Route 53 health check failure | Any endpoint | P1 | PagerDuty |
| Certificate expiry < 30 days | Daily check | P3 | Slack |
| Network Firewall denied egress | Any non-allowlisted FQDN | P2 | Security Hub + Slack |

Pipeline: CloudWatch Alarms -> SNS -> Lambda (severity routing) -> PagerDuty / Slack / email.

---

## Cost Estimate

| Component | Monthly Estimate | Notes |
|-----------|-----------------|-------|
| EKS Cluster (2 regions) | ~$150 | $0.10/hr per cluster |
| EC2 Nodes (general + PCI, primary) | ~$3,000-5,000 | 8-15 m6i.xlarge via Savings Plans |
| EC2 Nodes (DR warm standby) | ~$500-800 | 2-3 minimum nodes |
| Aurora PostgreSQL (writer + 2 readers) | ~$2,000-3,500 | db.r6g.xlarge, reserved |
| Aurora Global DB (DR reader) | ~$800 | db.r6g.large in eu-west-1 |
| ElastiCache Redis (primary cluster) | ~$1,200-2,000 | cache.r6g.large, reserved |
| ElastiCache Global Datastore (DR) | ~$600 | Replica in eu-west-1 |
| NAT Gateway (3 per region x 2) | ~$600 | $0.045/hr + data processing |
| AWS Network Firewall (2 regions) | ~$700 | $0.395/hr per endpoint + data |
| ALB (2 regions) | ~$200 | Plus LCU charges |
| CloudFront | ~$500-1,500 | Depends on data transfer |
| Shield Advanced | ~$3,000 | Flat monthly + DRT |
| WAF v2 | ~$200-400 | Rules + requests |
| Secrets Manager | ~$50 | Per secret + API calls |
| CloudWatch / AMP / AMG | ~$500-1,000 | Metrics, logs, dashboards |
| VPC Endpoints (~10 interface) | ~$200 | $0.01/hr each |
| S3 (logs, 7-year retention) | ~$200-500 | Glacier for archive |
| **Total estimate** | **$15,000-22,000/mo** | Mid-scale payment platform |

Savings Plans (EC2 + compute), Reserved Instances (Aurora, ElastiCache), and the CloudFront Security Savings Bundle (includes Shield Advanced + WAF discount) can reduce this by 30-40% with commitment.

---

## VPC Endpoint List

| Endpoint | Service | Justification |
|----------|---------|---------------|
| `com.amazonaws.us-east-1.ecr.api` | ECR API | Image metadata in VPC |
| `com.amazonaws.us-east-1.ecr.dkr` | ECR Docker | Image layer pulls in VPC |
| `com.amazonaws.us-east-1.s3` | S3 (Gateway, free) | ECR layers, log archival |
| `com.amazonaws.us-east-1.kms` | KMS | Encrypt/decrypt in VPC |
| `com.amazonaws.us-east-1.secretsmanager` | Secrets Manager | Secret retrieval in VPC |
| `com.amazonaws.us-east-1.sts` | STS | IRSA token exchange in VPC |
| `com.amazonaws.us-east-1.logs` | CloudWatch Logs | Log shipping in VPC |
| `com.amazonaws.us-east-1.monitoring` | CloudWatch Metrics | Metric publishing in VPC |
| `com.amazonaws.us-east-1.xray` | X-Ray | Trace submission in VPC |
| `com.amazonaws.us-east-1.sqs` | SQS | Payment queue access in VPC |
