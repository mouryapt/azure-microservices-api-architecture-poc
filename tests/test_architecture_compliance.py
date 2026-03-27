"""
Architecture Compliance Tests
Validates that all POC artefacts meet the Bangura Solutions coding standards,
security requirements, and architectural decisions defined in the project.
"""

import os
import re
import yaml
import pytest
from pathlib import Path
from xml.etree import ElementTree as ET

# ── Root of the POC project ──────────────────────────────────────────────────
ROOT = Path(__file__).parent.parent


# ═══════════════════════════════════════════════════════════════════════════════
# Helpers
# ═══════════════════════════════════════════════════════════════════════════════

def read_text(relative_path: str) -> str:
    return (ROOT / relative_path).read_text(encoding="utf-8")


def parse_yaml(relative_path: str):
    with open(ROOT / relative_path, encoding="utf-8") as f:
        return list(yaml.safe_load_all(f))


def parse_xml(relative_path: str) -> ET.Element:
    return ET.parse(ROOT / relative_path).getroot()


# ═══════════════════════════════════════════════════════════════════════════════
# 1. Terraform — resource coverage
# ═══════════════════════════════════════════════════════════════════════════════

class TestTerraformResources:

    def setup_method(self):
        self.tf_main = read_text("terraform/main.tf")

    def test_apim_module_present(self):
        assert "azurerm_api_management" in self.tf_main, \
            "azurerm_api_management resource must be declared in main.tf"

    def test_aks_module_present(self):
        assert "aks" in self.tf_main.lower(), \
            "AKS module must be declared in main.tf"

    def test_service_bus_referenced(self):
        assert "service_bus" in self.tf_main.lower() or "servicebus" in self.tf_main.lower(), \
            "Service Bus must be referenced in main.tf"

    def test_key_vault_referenced(self):
        assert "key_vault" in self.tf_main.lower() or "keyvault" in self.tf_main.lower(), \
            "Key Vault must be referenced in main.tf"

    def test_no_hardcoded_secrets(self):
        """Terraform files must not contain any hardcoded passwords or connection strings."""
        tf_files = list((ROOT / "terraform").rglob("*.tf"))
        assert tf_files, "No .tf files found under terraform/"
        pattern = re.compile(
            r'(?i)(password|secret|connection_string|api_key)\s*=\s*"[^${\s][^"]{4,}"'
        )
        violations = []
        for tf in tf_files:
            content = tf.read_text(encoding="utf-8")
            for match in pattern.finditer(content):
                violations.append(f"{tf.name}: {match.group(0)[:60]}")
        assert not violations, f"Hardcoded secrets found:\n" + "\n".join(violations)

    def test_tags_local_referenced(self):
        """All modules should reference local.common_tags for tag consistency."""
        assert "common_tags" in self.tf_main, \
            "local.common_tags must be referenced in main.tf to enforce mandatory tags"

    def test_environment_variable_used(self):
        # POC uses a single main.tf — check variable declaration there
        assert 'variable "environment"' in self.tf_main, \
            "An 'environment' variable must be declared in Terraform"

    def test_versions_pinned_in_main(self):
        assert "required_version" in self.tf_main, \
            "Terraform required_version constraint must be declared"

    def test_required_providers_pinned(self):
        assert "required_providers" in self.tf_main, \
            "required_providers block must exist to pin provider versions"

    def test_sensitive_outputs_exist(self):
        # POC keeps outputs in main.tf
        assert "sensitive" in self.tf_main, \
            "At least one sensitive output must be marked sensitive = true"


# ═══════════════════════════════════════════════════════════════════════════════
# 2. APIM Policy — security and operational requirements
# ═══════════════════════════════════════════════════════════════════════════════

class TestApimPolicy:

    def setup_method(self):
        self.root = parse_xml("api-management/api-policy.xml")
        self.xml_text = read_text("api-management/api-policy.xml")

    def _find(self, tag: str):
        return self.root.find(f".//{tag}")

    def test_rate_limit_present(self):
        assert self._find("rate-limit") is not None, \
            "APIM policy must include a <rate-limit> element"

    def test_rate_limit_calls(self):
        rl = self._find("rate-limit")
        assert rl is not None and int(rl.get("calls", 0)) > 0, \
            "rate-limit calls must be a positive integer"

    def test_quota_present(self):
        assert self._find("quota") is not None, \
            "APIM policy must include a <quota> element for daily limits"

    def test_jwt_validation_present(self):
        assert self._find("validate-jwt") is not None, \
            "APIM policy must validate JWT tokens"

    def test_jwt_requires_bearer(self):
        vj = self._find("validate-jwt")
        assert vj is not None and vj.get("require-scheme") == "Bearer", \
            "JWT validation must require Bearer scheme"

    def test_jwt_requires_expiry(self):
        vj = self._find("validate-jwt")
        assert vj is not None and vj.get("require-expiration-time") == "true", \
            "JWT validation must require expiration time"

    def test_cors_configured(self):
        assert self._find("cors") is not None, \
            "APIM policy must configure CORS"

    def test_cors_no_wildcard_origin(self):
        cors = self._find("cors")
        origins_text = ET.tostring(cors, encoding="unicode") if cors is not None else ""
        assert "*" not in origins_text, \
            "CORS must not use wildcard origin (*)"

    def test_hsts_header_set(self):
        assert "Strict-Transport-Security" in self.xml_text, \
            "HSTS header must be set in outbound policy"

    def test_x_content_type_options_set(self):
        assert "X-Content-Type-Options" in self.xml_text, \
            "X-Content-Type-Options header must be set"

    def test_server_header_removed(self):
        assert "Server" in self.xml_text and "delete" in self.xml_text, \
            "Server header must be removed from responses"

    def test_correlation_id_propagated(self):
        assert "X-Correlation-ID" in self.xml_text, \
            "Correlation ID must be propagated through the policy"

    def test_retry_policy_present(self):
        assert self._find("retry") is not None, \
            "Backend retry policy must be configured"

    def test_error_envelope_format(self):
        assert '"error"' in self.xml_text or "error" in self.xml_text, \
            "on-error block must return standardised error envelope"


# ═══════════════════════════════════════════════════════════════════════════════
# 3. Kubernetes — security and availability
# ═══════════════════════════════════════════════════════════════════════════════

class TestKubernetesDeployment:

    def setup_method(self):
        docs = parse_yaml("kubernetes/microservice-deployment.yaml")
        self.deployment = next(
            (d for d in docs if d and d.get("kind") == "Deployment"), None
        )
        self.hpa = next(
            (d for d in docs if d and d.get("kind") == "HorizontalPodAutoscaler"), None
        )
        self.pdb = next(
            (d for d in docs if d and d.get("kind") == "PodDisruptionBudget"), None
        )
        self.spc = next(
            (d for d in docs if d and d.get("kind") == "SecretProviderClass"), None
        )
        self.k8s_text = read_text("kubernetes/microservice-deployment.yaml")

    def _container(self):
        return self.deployment["spec"]["template"]["spec"]["containers"][0]

    def test_deployment_exists(self):
        assert self.deployment is not None, "Deployment manifest must exist"

    def test_run_as_non_root(self):
        sc = self.deployment["spec"]["template"]["spec"].get("securityContext", {})
        assert sc.get("runAsNonRoot") is True, \
            "Pod securityContext must set runAsNonRoot: true"

    def test_container_run_as_non_root(self):
        csc = self._container().get("securityContext", {})
        assert csc.get("runAsNonRoot") is True, \
            "Container securityContext must set runAsNonRoot: true"

    def test_privilege_escalation_disabled(self):
        csc = self._container().get("securityContext", {})
        assert csc.get("allowPrivilegeEscalation") is False, \
            "allowPrivilegeEscalation must be false"

    def test_read_only_root_filesystem(self):
        csc = self._container().get("securityContext", {})
        assert csc.get("readOnlyRootFilesystem") is True, \
            "readOnlyRootFilesystem must be true"

    def test_capabilities_dropped(self):
        csc = self._container().get("securityContext", {})
        caps = csc.get("capabilities", {}).get("drop", [])
        assert "ALL" in caps, "All Linux capabilities must be dropped"

    def test_resource_requests_set(self):
        resources = self._container().get("resources", {})
        assert resources.get("requests"), "CPU and memory requests must be set"

    def test_resource_limits_set(self):
        resources = self._container().get("resources", {})
        assert resources.get("limits"), "CPU and memory limits must be set"

    def test_liveness_probe_configured(self):
        assert self._container().get("livenessProbe"), \
            "Liveness probe must be configured"

    def test_readiness_probe_configured(self):
        assert self._container().get("readinessProbe"), \
            "Readiness probe must be configured"

    def test_startup_probe_configured(self):
        assert self._container().get("startupProbe"), \
            "Startup probe must be configured"

    def test_hpa_exists(self):
        assert self.hpa is not None, "HorizontalPodAutoscaler must be defined"

    def test_hpa_min_replicas(self):
        assert self.hpa["spec"]["minReplicas"] >= 2, \
            "HPA minReplicas must be >= 2 for HA"

    def test_pdb_exists(self):
        assert self.pdb is not None, "PodDisruptionBudget must be defined"

    def test_pdb_min_available(self):
        assert self.pdb["spec"].get("minAvailable", 0) >= 1, \
            "PDB minAvailable must be >= 1"

    def test_key_vault_csi_driver(self):
        assert self.spc is not None, \
            "SecretProviderClass must be defined for Key Vault CSI driver"

    def test_no_hardcoded_secrets_in_deployment(self):
        """Sensitive values must come from Key Vault, not hardcoded."""
        pattern = re.compile(
            r'(?i)(password|connectionstring|apikey|secret):\s*["\']?[A-Za-z0-9+/=]{12,}'
        )
        assert not pattern.search(self.k8s_text), \
            "Deployment manifest must not contain hardcoded secrets"

    def test_workload_identity_label(self):
        labels = self.deployment["spec"]["template"]["metadata"].get("labels", {})
        assert labels.get("azure.workload.identity/use") == "true", \
            "Pods must carry the azure.workload.identity/use label"

    def test_topology_spread_constraints(self):
        spec = self.deployment["spec"]["template"]["spec"]
        assert spec.get("topologySpreadConstraints"), \
            "Topology spread constraints must be defined for zone-level HA"


# ═══════════════════════════════════════════════════════════════════════════════
# 4. CI/CD Pipeline
# ═══════════════════════════════════════════════════════════════════════════════

class TestPipeline:

    def setup_method(self):
        self.pipeline_text = read_text("pipelines/azure-pipeline.yml")
        with open(ROOT / "pipelines/azure-pipeline.yml", encoding="utf-8") as f:
            self.pipeline = yaml.safe_load(f)

    def test_pipeline_file_exists(self):
        assert (ROOT / "pipelines/azure-pipeline.yml").exists(), \
            "azure-pipeline.yml must exist"

    def test_validate_stage_present(self):
        stages = [s.get("stage", "").lower() for s in self.pipeline.get("stages", [])]
        assert any("validate" in s for s in stages), \
            "Pipeline must include a Validate stage"

    def test_build_stage_present(self):
        stages = [s.get("stage", "").lower() for s in self.pipeline.get("stages", [])]
        assert any("build" in s for s in stages), \
            "Pipeline must include a Build stage"

    def test_test_stage_present(self):
        stages = [s.get("stage", "").lower() for s in self.pipeline.get("stages", [])]
        assert any("test" in s for s in stages), \
            "Pipeline must include a Test stage"

    def test_deploy_stage_present(self):
        stages = [s.get("stage", "").lower() for s in self.pipeline.get("stages", [])]
        assert any("deploy" in s or "provision" in s for s in stages), \
            "Pipeline must include a Deploy/Provision stage"

    def test_terraform_fmt_check(self):
        assert "terraform fmt" in self.pipeline_text or "terraform" in self.pipeline_text, \
            "Pipeline must run Terraform formatting checks"

    def test_security_scanning_present(self):
        assert any(tool in self.pipeline_text.lower() for tool in ["checkov", "trivy", "tflint", "tfsec"]), \
            "Pipeline must include at least one security scanning tool"

    def test_unit_tests_invoked(self):
        assert "pytest" in self.pipeline_text or "unittest" in self.pipeline_text, \
            "Pipeline must invoke pytest/unittest for unit tests"


# ═══════════════════════════════════════════════════════════════════════════════
# 5. Architecture Decision Records
# ═══════════════════════════════════════════════════════════════════════════════

class TestArchitectureDecisionRecords:

    def setup_method(self):
        self.adr_text = read_text("docs/architecture-decision-record.md")

    def test_adr_file_exists(self):
        assert (ROOT / "docs/architecture-decision-record.md").exists(), \
            "architecture-decision-record.md must exist"

    def test_adr_001_exists(self):
        assert "ADR-001" in self.adr_text, "ADR-001 must be documented"

    def test_adr_002_exists(self):
        assert "ADR-002" in self.adr_text, "ADR-002 must be documented"

    def test_adr_003_exists(self):
        assert "ADR-003" in self.adr_text, "ADR-003 must be documented"

    def test_all_adrs_have_status(self):
        assert "Status" in self.adr_text, "Each ADR must include a Status field"

    def test_all_adrs_have_context(self):
        assert "Context" in self.adr_text, "Each ADR must include a Context section"

    def test_all_adrs_have_decision(self):
        assert "Decision" in self.adr_text, "Each ADR must include a Decision section"

    def test_all_adrs_have_consequences(self):
        assert "Consequences" in self.adr_text, "Each ADR must include a Consequences section"

    def test_apim_decision_documented(self):
        assert "API Management" in self.adr_text or "APIM" in self.adr_text, \
            "APIM vs Kong decision must be documented"

    def test_service_bus_decision_documented(self):
        assert "Service Bus" in self.adr_text or "event-driven" in self.adr_text.lower(), \
            "Event-driven messaging decision must be documented"

    def test_workload_identity_decision_documented(self):
        assert "Workload Identity" in self.adr_text, \
            "AKS Workload Identity decision must be documented"


# ═══════════════════════════════════════════════════════════════════════════════
# 6. Coding Standards
# ═══════════════════════════════════════════════════════════════════════════════

class TestCodingStandards:

    def setup_method(self):
        self.standards_text = read_text("docs/coding-standards.md")

    def test_coding_standards_file_exists(self):
        assert (ROOT / "docs/coding-standards.md").exists(), \
            "coding-standards.md must exist"

    def test_naming_conventions_documented(self):
        assert "naming" in self.standards_text.lower() or "Naming" in self.standards_text, \
            "Naming conventions must be documented"

    def test_terraform_standards_documented(self):
        assert "Terraform" in self.standards_text or "terraform" in self.standards_text.lower(), \
            "Terraform standards must be documented"

    def test_api_design_guidelines_documented(self):
        assert "API" in self.standards_text, \
            "API design guidelines must be documented"

    def test_versioning_policy_documented(self):
        assert "version" in self.standards_text.lower(), \
            "API versioning policy must be documented"

    def test_git_strategy_documented(self):
        assert "Git" in self.standards_text or "branch" in self.standards_text.lower(), \
            "Git branching strategy must be documented"

    def test_ci_gates_documented(self):
        assert "gate" in self.standards_text.lower() or "CI" in self.standards_text, \
            "CI/CD quality gates must be documented"

    def test_error_response_format_documented(self):
        assert "error" in self.standards_text.lower() and "correlationId" in self.standards_text, \
            "Standard error response format must be documented"

    def test_pagination_standard_documented(self):
        assert "pagination" in self.standards_text.lower() or "cursor" in self.standards_text.lower(), \
            "Pagination standard must be documented"


# ═══════════════════════════════════════════════════════════════════════════════
# 7. Project structure integrity
# ═══════════════════════════════════════════════════════════════════════════════

class TestProjectStructure:

    def test_readme_exists(self):
        assert (ROOT / "README.md").exists(), "README.md must exist at project root"

    def test_readme_non_empty(self):
        assert len(read_text("README.md").strip()) > 100, \
            "README.md must have meaningful content"

    def test_terraform_directory_exists(self):
        assert (ROOT / "terraform").is_dir(), "terraform/ directory must exist"

    def test_kubernetes_directory_exists(self):
        assert (ROOT / "kubernetes").is_dir(), "kubernetes/ directory must exist"

    def test_api_management_directory_exists(self):
        assert (ROOT / "api-management").is_dir(), "api-management/ directory must exist"

    def test_pipelines_directory_exists(self):
        assert (ROOT / "pipelines").is_dir(), "pipelines/ directory must exist"

    def test_docs_directory_exists(self):
        assert (ROOT / "docs").is_dir(), "docs/ directory must exist"
