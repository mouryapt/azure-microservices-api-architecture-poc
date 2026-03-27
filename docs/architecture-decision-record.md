# Architecture Decision Records

## ADR-001: Azure API Management over Kong / self-hosted gateway

**Status:** Accepted
**Date:** 2026-03-27
**Deciders:** Technical Architect, Platform Lead

### Context

The microservices platform requires a consistent API gateway layer for: authentication, rate limiting, routing, request/response transformation, and developer portal access. Two options were evaluated: Azure API Management (managed PaaS) and Kong Gateway (self-hosted on AKS).

### Decision

Use **Azure API Management (APIM)** as the API gateway.

### Rationale

| Criterion | APIM | Kong |
|---|---|---|
| Operational overhead | Low — fully managed PaaS | High — self-managed, patching, HA config |
| Azure AD integration | Native — built-in JWT policy | Plugin required, extra config |
| Developer portal | Included | Requires separate deployment |
| Cost predictability | Consumption or fixed tier | Infrastructure + licence |
| Policy language | XML + C# expressions | Lua plugins |

APIM's native Azure AD JWT validation policy eliminates a custom auth layer. The built-in developer portal satisfies the API documentation requirement without additional tooling. Kong's self-hosted model adds operational complexity that is not justified at this scale.

### Consequences

- All API consumers authenticate via Azure AD (OAuth2/OIDC)
- Rate limiting, CORS, and header policies are managed in APIM policy XML
- Backend services receive pre-validated calls; they do not need to re-validate JWT
- APIM tier must be chosen carefully: Developer tier is not SLA-backed; Standard/Premium required for production

---

## ADR-002: Event-driven async communication over synchronous REST

**Status:** Accepted
**Date:** 2026-03-27
**Deciders:** Technical Architect, Engineering Lead

### Context

Inter-service communication between the Transformation Service, Notification Service, and Audit Service requires a design decision: synchronous REST calls versus asynchronous event-driven messaging via Azure Service Bus.

### Decision

Use **asynchronous event-driven messaging** via Azure Service Bus topics for all non-query inter-service communication.

### Rationale

Synchronous REST coupling creates cascading failure risk: if the Notification Service is down, the Transformation Service call chain fails. Event-driven messaging via Service Bus decouples producers from consumers:

- Producers publish events and return immediately (lower latency for callers)
- Consumers process at their own pace; Service Bus provides durable message storage
- Dead-letter queue captures failed messages for investigation without data loss
- New consumers can subscribe to topics without producer changes (open/closed principle)
- Service Bus supports competing consumers for horizontal scale

**Saga Pattern:** For distributed transactions spanning multiple services, the Choreography Saga pattern is used — each service publishes a domain event when its step completes, and subscribes to compensating events if a downstream step fails. No central orchestrator is needed.

### Consequences

- All inter-service events must have a defined schema (JSON Schema validated in the event processor)
- Services must be idempotent — duplicate message delivery is possible, consumers must handle it
- Debugging distributed flows requires correlation ID propagation across all messages
- Developers must understand asynchronous patterns; onboarding documentation is mandatory

---

## ADR-003: AKS Workload Identity over Pod Managed Identity (AAD Pod Identity)

**Status:** Accepted
**Date:** 2026-03-27
**Deciders:** Technical Architect, Security Lead

### Context

AKS workloads need to access Azure resources (Key Vault, Service Bus, Storage) without storing credentials. Two Azure-native options exist: the deprecated AAD Pod Identity (v1) and the current AKS Workload Identity (federated credentials, OIDC).

### Decision

Use **AKS Workload Identity** (azure.workload.identity) with OIDC federation.

### Rationale

| Criterion | Workload Identity | AAD Pod Identity (v1) |
|---|---|---|
| Support status | GA, actively developed | Deprecated (2022) |
| Mechanism | OIDC federated token exchange | DaemonSet intercepting IMDS |
| Security surface | Token scoped to pod SA | Node-level IMDS proxy, wider blast radius |
| Performance | No IMDS proxy hop | IMDS proxy adds latency |
| Kubernetes version support | 1.22+ | Legacy |

Workload Identity scopes credentials to a Kubernetes ServiceAccount. The pod's projected service account token is exchanged for an Azure AD token via OIDC federation. No long-lived credentials are stored; no daemon intercepts IMDS traffic.

### Consequences

- Each microservice requires a dedicated Kubernetes ServiceAccount annotated with the Azure AD client ID
- A federated credential must be created in Azure AD for each ServiceAccount/namespace pair
- AKS cluster must have OIDC issuer URL enabled and Workload Identity add-on installed
- Terraform provisions the federated credential bindings as code; no manual AAD portal steps
