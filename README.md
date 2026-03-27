# Azure Microservices API Architecture — Reference POC

> **Role:** Technical Architect | **Author:** Mourya Padmanabhuni | **Stack:** Azure API Management · AKS · Service Bus · Key Vault · Azure AD

---

## Overview

This repository is a production-grade reference implementation of an Azure-native microservices architecture. It demonstrates the full lifecycle of designing, deploying, securing, and operating a cloud-native platform on Microsoft Azure — covering API gateway patterns, event-driven inter-service communication, workload identity, infrastructure-as-code, and multi-stage CI/CD pipelines.

The architecture is intended for Technical Architect review and reflects real-world decisions that arise when transitioning monolithic platforms to distributed microservices at enterprise scale.

---

## Architecture Diagram

```
                          ┌─────────────────────────────────────────────┐
                          │              Azure Active Directory          │
                          │   (Managed Identity · RBAC · JWT Tokens)    │
                          └────────────────────┬────────────────────────┘
                                               │
                          ┌────────────────────▼────────────────────────┐
                          │          Azure API Management (APIM)         │
                          │   Rate Limiting · JWT Auth · CORS · Transform│
                          │   Developer Portal · Analytics · Caching     │
                          └────┬────────────────────────────────────────┘
                               │  Inbound Policy   │  Outbound Policy
               ┌───────────────▼───────────────────▼──────────────────┐
               │                  Azure Virtual Network                 │
               │                                                        │
               │  ┌─────────────────────────────────────────────────┐  │
               │  │           AKS Cluster (System + User Pools)      │  │
               │  │                                                   │  │
               │  │   ┌──────────────┐  ┌──────────────┐            │  │
               │  │   │  Orders API  │  │ Inventory API │            │  │
               │  │   │  (Pod + SVC) │  │  (Pod + SVC)  │            │  │
               │  │   └──────┬───────┘  └───────┬───────┘            │  │
               │  │          │                  │                     │  │
               │  │   ┌──────▼──────────────────▼──────────┐         │  │
               │  │   │        Azure Service Bus             │         │  │
               │  │   │  Topics: orders.created,            │         │  │
               │  │   │          inventory.updated           │         │  │
               │  │   │  Saga Orchestration via Correlation  │         │  │
               │  │   └─────────────────────────────────────┘         │  │
               │  └─────────────────────────────────────────────────┘  │
               │                                                        │
               │  ┌─────────────────┐   ┌──────────────────────────┐  │
               │  │   Azure Key Vault│   │  Application Insights +  │  │
               │  │  Secrets · Certs │   │    Log Analytics         │  │
               │  │  CSI Driver      │   │  Distributed Tracing     │  │
               │  └─────────────────┘   └──────────────────────────┘  │
               └────────────────────────────────────────────────────────┘
```

---

## Core Components

### Azure API Management (APIM)
- Acts as the single entry point for all external consumers
- Enforces JWT token validation against Azure AD B2C / Entra ID
- Rate limiting (429 responses) per subscription key and per IP
- Request/response header transformation for downstream services
- CORS policy for approved origins only
- Backend URL rewriting to decouple public API paths from internal service topology

### Azure Kubernetes Service (AKS)
- System node pool: `Standard_D2s_v5` — reserved for platform workloads (CoreDNS, metrics-server)
- User node pool: `Standard_D4s_v5` — application microservices
- Workload Identity (OIDC + Federated Credentials) replaces pod-level managed identity
- Key Vault CSI Driver mounts secrets as volumes — no secrets in environment variables
- Horizontal Pod Autoscaler and Pod Disruption Budget ensure zero-downtime scaling

### Azure Service Bus
- Namespace tier: **Premium** (required for VNet integration and geo-redundancy)
- Topics: `orders.created`, `inventory.updated`, `payment.processed`
- Saga pattern: correlation ID tracked across topic subscriptions for distributed transaction management
- Dead-letter queue monitoring via Azure Monitor alerts

### Azure Key Vault
- Stores: connection strings, API keys, TLS certificates, client secrets
- Access model: RBAC (not legacy access policies)
- Purge protection and soft-delete always enabled
- All AKS pods access secrets via Workload Identity + CSI Driver (no SDK calls at runtime)

### Azure Active Directory / Entra ID
- APIM validates JWT tokens issued by Entra ID
- Each microservice has its own App Registration with least-privilege API permissions
- Managed identities used for all service-to-service Azure resource access

### Observability
- Application Insights SDK in each microservice for distributed tracing
- Log Analytics Workspace as the central sink
- Azure Monitor alerts: high error rate, Service Bus dead-letter threshold, AKS node pressure

---

## Integration Patterns

### API Gateway Pattern
All client traffic enters through APIM. Internal services are never exposed directly to the internet. APIM policy enforces authentication, rate limiting, and protocol normalization before forwarding to AKS-hosted services via private VNet integration.

### Event-Driven Messaging
Services communicate asynchronously via Azure Service Bus topics. Producers publish domain events (e.g., `OrderCreated`); consumers subscribe to relevant topics. This decouples services and enables independent scaling.

### Saga Pattern (Choreography-based)
Distributed transactions (e.g., Place Order → Reserve Inventory → Process Payment) are coordinated through correlated Service Bus messages. Each service publishes a success or compensating event. Correlation IDs are set at APIM ingress and propagated through all hops.

### Circuit Breaker
APIM backend policy implements a circuit breaker via retry and timeout policies. If the downstream AKS service fails beyond the threshold, APIM returns a cached fallback response or a structured 503.

---

## Security Architecture

### Network Segmentation
- AKS subnet: `10.1.0.0/22`
- APIM subnet: `10.1.4.0/28`
- Key Vault private endpoint: `10.1.5.0/28`
- Service Bus private endpoint: `10.1.5.16/28`
- NSGs restrict inbound to APIM subnet only; AKS cannot be reached directly from the internet

### RBAC Model
| Identity | Resource | Role |
|---|---|---|
| AKS Kubelet MI | ACR | AcrPull |
| AKS Pod (Orders) | Key Vault | Key Vault Secrets User |
| AKS Pod (Inventory) | Service Bus | Azure Service Bus Data Sender |
| APIM MI | Key Vault | Key Vault Secrets User |
| Pipeline SP | ACR | AcrPush |
| Pipeline SP | AKS | Azure Kubernetes Service Cluster User Role |

### Workload Identity Flow
1. Pod annotated with `azure.workload.identity/client-id`
2. AKS OIDC issuer issues a service account token
3. Azure AD validates the federated credential
4. Pod receives an Azure AD token scoped to Key Vault
5. CSI driver uses this token to fetch secrets at pod start

### Zero Secrets in Code
No connection strings, API keys, or credentials exist in source code, Docker images, or Kubernetes manifests. All secrets flow through Key Vault CSI Driver or environment variables sourced from `SecretProviderClass`.

---

## CI/CD Pipeline Overview

The Azure DevOps pipeline (`pipelines/azure-pipeline.yml`) is structured as five stages:

| Stage | Purpose | Gate |
|---|---|---|
| `validate` | `terraform validate`, `tfsec`, YAML lint | Must pass — no manual approval |
| `build` | Docker build, push to ACR, Helm lint | Must pass — no manual approval |
| `test` | Unit tests, pytest compliance checks, SAST | Must pass — auto-cancelled on fail |
| `deploy-staging` | Terraform plan + apply, Helm deploy to staging | Auto — requires test pass |
| `deploy-prod` | Helm deploy to prod, APIM policy update | Manual approval required |

---

## How to Deploy with Terraform

### Prerequisites
- Azure CLI authenticated (`az login`)
- Terraform >= 1.6.0
- `kubectl` and `helm` installed
- An Azure subscription with Owner role (for RBAC assignments)

### Steps

```bash
# 1. Clone and navigate
git clone https://github.com/mouryapt/azure-microservices-api-architecture-poc
cd azure-microservices-api-architecture-poc/terraform

# 2. Initialise Terraform (remote state in Azure Storage)
terraform init \
  -backend-config="resource_group_name=rg-tfstate" \
  -backend-config="storage_account_name=sttfstatemourya" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=microservices-poc.tfstate"

# 3. Review the plan
terraform plan -var-file="environments/dev.tfvars" -out=tfplan

# 4. Apply
terraform apply tfplan

# 5. Configure kubectl
az aks get-credentials \
  --resource-group $(terraform output -raw resource_group_name) \
  --name $(terraform output -raw aks_cluster_name)

# 6. Deploy Kubernetes manifests
kubectl apply -f kubernetes/

# 7. Verify
kubectl get pods -n microservices
kubectl get ingress -n microservices
```

### Variable File Example (`environments/dev.tfvars`)
```hcl
environment         = "dev"
location            = "uksouth"
project             = "microsvcs"
aks_node_count      = 2
aks_vm_size         = "Standard_D2s_v5"
apim_sku            = "Developer"
apim_sku_capacity   = 1
```

---

## Repository Structure

```
azure-microservices-api-architecture-poc/
├── README.md
├── terraform/
│   └── main.tf                         # Full Azure infrastructure
├── pipelines/
│   └── azure-pipeline.yml              # Multi-stage Azure DevOps pipeline
├── api-management/
│   └── api-policy.xml                  # APIM inbound/outbound policies
├── kubernetes/
│   └── microservice-deployment.yaml    # Deployment, Service, Ingress, HPA, PDB
├── docs/
│   ├── architecture-decision-record.md # ADRs 001–003
│   └── coding-standards.md             # Naming, Terraform, API, Git standards
└── tests/
    └── test_architecture_compliance.py # 30+ pytest compliance checks
```

---

## Key Design Decisions

- **APIM over Kong** — Native Azure AD integration, no additional identity bridge required (see ADR-001)
- **Event-driven over synchronous calls** — Resilience and decoupling at the cost of eventual consistency (see ADR-002)
- **AKS Workload Identity over pod MI** — Federated credentials are more auditable and align with zero-trust (see ADR-003)

---

## Author

**Mourya Padmanabhuni** — DevOps / Cloud Engineer
GitHub: [mouryapt](https://github.com/mouryapt) | LinkedIn: [mourya-padmanabhuni](https://www.linkedin.com/in/mourya-padmanabhuni/)
