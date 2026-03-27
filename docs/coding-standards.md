# Coding and Configuration Standards

## 1. Azure Resource Naming Conventions

All Azure resources follow this pattern: `{env}-{workload}-{resource-type}-{region-short}`

| Environment | Prefix |
|---|---|
| Production | `prod` |
| Staging | `stg` |
| Development | `dev` |

**Examples:**
```
prod-transformation-apim-uks       # API Management, UK South
prod-transformation-aks-uks        # AKS cluster
prod-transformation-kv-uks         # Key Vault
prod-transformation-sb-uks         # Service Bus namespace
stg-transformation-acr-uks         # Container Registry (staging)
```

**Rules:**
- All lowercase, hyphens only (no underscores in Azure resource names)
- Maximum 24 characters for storage accounts (use abbreviated form: `prodtransfsauks`)
- Tags are mandatory on all resources: `environment`, `workload`, `owner`, `cost-centre`

---

## 2. Terraform Module Structure

All infrastructure is managed in Terraform. The standard module layout:

```
terraform/
├── main.tf          # Root module: calls child modules
├── variables.tf     # Input variable declarations
├── outputs.tf       # Output value declarations
├── versions.tf      # Required providers and version constraints
├── locals.tf        # Local value calculations
└── modules/
    ├── aks/         # AKS cluster module
    ├── apim/        # API Management module
    ├── networking/  # VNet, subnets, NSGs
    └── keyvault/    # Key Vault + access policies
```

**Standards:**
- Every module must have a `README.md` documenting inputs, outputs, and usage example
- All resources must include a `tags` argument referencing the shared `local.common_tags` map
- Remote state stored in Azure Blob Storage with state locking via lease
- `terraform fmt` and `terraform validate` are enforced as CI pipeline gates — PRs fail if either fails
- Sensitive outputs must be marked `sensitive = true`
- No hardcoded values; all environment-specific config via `.tfvars` files

---

## 3. API Design Guidelines

### 3.1 Versioning

All APIs are versioned via URL path prefix:
```
/api/v1/transformations
/api/v2/transformations
```
- Major version increments for breaking changes only
- Minor/patch changes must be backwards-compatible
- Deprecated versions remain available for minimum 6 months after new version release
- OpenAPI 3.0 spec published in APIM developer portal for all versions

### 3.2 HTTP Methods and Status Codes

| Operation | Method | Success Code |
|---|---|---|
| List resources | GET | 200 |
| Get single resource | GET | 200 |
| Create resource | POST | 201 (sync) / 202 (async) |
| Replace resource | PUT | 200 |
| Partial update | PATCH | 200 |
| Delete resource | DELETE | 204 |

**Error responses** always use this envelope:
```json
{
  "error": {
    "code": 400,
    "message": "Human-readable description",
    "details": [{"field": "source_system", "issue": "required"}],
    "correlationId": "uuid-here"
  }
}
```

### 3.3 Pagination

All list endpoints support cursor-based pagination:
```
GET /api/v1/transformations?limit=20&cursor=<opaque-token>
```
Response includes `nextCursor` if more pages exist. Never use offset pagination for large datasets.

### 3.4 Naming

- Resource names: plural nouns (`/transformations`, `/orders`)
- Query parameters: `camelCase`
- JSON body fields: `snake_case`
- No verbs in resource paths (`/transformations/{id}/cancel` not `/cancelTransformation`)

---

## 4. Git Branching Strategy

This project uses **trunk-based development** with short-lived feature branches.

```
main  ←── feature/JIRA-123-add-retry-logic  (max 2 days lifetime)
      ←── fix/JIRA-456-rate-limit-headers
      ←── chore/update-terraform-provider
```

**Rules:**
- `main` is always deployable; no long-running branches
- Feature branches named `{type}/{ticket}-{short-description}` where type is `feature|fix|chore|docs`
- PRs require: at least 1 approver, all CI checks green, no unresolved comments
- Squash merges only into `main` — keep history clean
- Commits follow Conventional Commits: `feat:`, `fix:`, `chore:`, `docs:`, `refactor:`
- Tags follow SemVer: `v1.2.3` — created automatically by CD pipeline on `main` merge

---

## 5. CI/CD Quality Gates

All pipelines enforce these gates before any deployment proceeds:

### Gate 1: Code Quality
- `terraform fmt -check` — fails on unformatted HCL
- `terraform validate` — fails on invalid Terraform syntax
- `tflint` — fails on Terraform best-practice violations
- Checkov — fails on critical/high IaC security findings

### Gate 2: Unit Tests
- All unit tests must pass
- Minimum code coverage: **80%** (enforced by pytest-cov + threshold check)

### Gate 3: Security Scanning
- Trivy — no CRITICAL vulnerabilities in container images
- `pip-audit` / `npm audit` — no CRITICAL dependency vulnerabilities
- Checkov — no HIGH or CRITICAL IaC security findings
- Secret scanning (gitleaks) — zero secrets committed

### Gate 4: Integration Tests (Staging only)
- API contract tests (Pact) against staging environment
- Smoke test suite: all critical paths return expected status codes

**Any gate failure blocks merge and deployment. There are no bypass mechanisms.**
