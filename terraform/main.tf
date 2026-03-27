###############################################################################
# Azure Microservices Architecture — Terraform Infrastructure
# Author : Mourya Padmanabhuni
# Purpose: Provision APIM, AKS, Service Bus, Key Vault, VNet, Monitoring
###############################################################################

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.90"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 2.47"
    }
  }

  backend "azurerm" {
    # Configured via -backend-config flags at `terraform init`
    # resource_group_name  = var.tfstate_resource_group
    # storage_account_name = var.tfstate_storage_account
    # container_name       = "tfstate"
    # key                  = "microservices-poc.tfstate"
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy               = false
      recover_soft_deleted_key_vaults            = true
      purge_soft_deleted_secrets_on_destroy      = false
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

provider "azuread" {}

###############################################################################
# Variables
###############################################################################

variable "environment" {
  description = "Deployment environment (dev / staging / prod)"
  type        = string
  default     = "dev"
  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "location" {
  description = "Primary Azure region"
  type        = string
  default     = "uksouth"
}

variable "project" {
  description = "Short project identifier used in resource names"
  type        = string
  default     = "microsvcs"
}

variable "aks_node_count" {
  description = "Initial user node pool node count"
  type        = number
  default     = 2
}

variable "aks_vm_size" {
  description = "VM size for the AKS user node pool"
  type        = string
  default     = "Standard_D4s_v5"
}

variable "apim_sku" {
  description = "APIM SKU name (Developer | Standard | Premium)"
  type        = string
  default     = "Developer"
}

variable "apim_sku_capacity" {
  description = "APIM SKU capacity units"
  type        = number
  default     = 1
}

variable "apim_publisher_name" {
  description = "Publisher display name for the APIM developer portal"
  type        = string
  default     = "Mourya Padmanabhuni"
}

variable "apim_publisher_email" {
  description = "Publisher email for APIM notifications"
  type        = string
  default     = "mourya@example.com"
}

variable "tags" {
  description = "Common tags applied to all resources"
  type        = map(string)
  default     = {}
}

###############################################################################
# Locals — naming convention: <type>-<project>-<env>-<region-short>
###############################################################################

locals {
  region_short = "uks"   # uksouth abbreviation

  name_prefix = "${var.project}-${var.environment}-${local.region_short}"

  common_tags = merge(
    {
      Environment = var.environment
      Project     = var.project
      ManagedBy   = "Terraform"
      Owner       = "Mourya Padmanabhuni"
    },
    var.tags
  )
}

###############################################################################
# Resource Group
###############################################################################

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name_prefix}"
  location = var.location
  tags     = local.common_tags
}

###############################################################################
# Virtual Network and Subnets
###############################################################################

resource "azurerm_virtual_network" "main" {
  name                = "vnet-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  address_space       = ["10.1.0.0/16"]
  tags                = local.common_tags
}

resource "azurerm_subnet" "aks" {
  name                 = "snet-aks-${local.name_prefix}"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.1.0.0/22"]
}

resource "azurerm_subnet" "apim" {
  name                 = "snet-apim-${local.name_prefix}"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.1.4.0/28"]
}

resource "azurerm_subnet" "private_endpoints" {
  name                 = "snet-pe-${local.name_prefix}"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.1.5.0/24"]

  private_endpoint_network_policies_enabled = false
}

###############################################################################
# Network Security Groups
###############################################################################

resource "azurerm_network_security_group" "aks" {
  name                = "nsg-aks-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.common_tags

  security_rule {
    name                       = "AllowApimInbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "10.1.4.0/28"
    destination_address_prefix = "10.1.0.0/22"
  }

  security_rule {
    name                       = "DenyAllInbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_security_group" "apim" {
  name                = "nsg-apim-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.common_tags

  security_rule {
    name                       = "AllowAPIMManagement"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3443"
    source_address_prefix      = "ApiManagement"
    destination_address_prefix = "VirtualNetwork"
  }

  security_rule {
    name                       = "AllowHTTPS"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "Internet"
    destination_address_prefix = "VirtualNetwork"
  }
}

resource "azurerm_subnet_network_security_group_association" "aks" {
  subnet_id                 = azurerm_subnet.aks.id
  network_security_group_id = azurerm_network_security_group.aks.id
}

resource "azurerm_subnet_network_security_group_association" "apim" {
  subnet_id                 = azurerm_subnet.apim.id
  network_security_group_id = azurerm_network_security_group.apim.id
}

###############################################################################
# Log Analytics Workspace + Application Insights
###############################################################################

resource "azurerm_log_analytics_workspace" "main" {
  name                = "law-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 90
  tags                = local.common_tags
}

resource "azurerm_application_insights" "main" {
  name                = "appi-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  tags                = local.common_tags
}

###############################################################################
# Azure Container Registry
###############################################################################

resource "azurerm_container_registry" "main" {
  name                = "acr${replace(local.name_prefix, "-", "")}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Premium"
  admin_enabled       = false

  network_rule_policy_based_deletion_enabled = false

  tags = local.common_tags
}

###############################################################################
# AKS Cluster
###############################################################################

resource "azurerm_kubernetes_cluster" "main" {
  name                      = "aks-${local.name_prefix}"
  location                  = azurerm_resource_group.main.location
  resource_group_name       = azurerm_resource_group.main.name
  dns_prefix                = "aks-${local.name_prefix}"
  kubernetes_version        = "1.29"
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  default_node_pool {
    name                = "system"
    node_count          = 1
    vm_size             = "Standard_D2s_v5"
    vnet_subnet_id      = azurerm_subnet.aks.id
    os_disk_size_gb     = 128
    type                = "VirtualMachineScaleSets"
    only_critical_addons_enabled = true

    upgrade_settings {
      max_surge = "33%"
    }
  }

  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin    = "azure"
    network_policy    = "calico"
    load_balancer_sku = "standard"
    service_cidr      = "10.2.0.0/16"
    dns_service_ip    = "10.2.0.10"
  }

  oms_agent {
    log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id
  }

  key_vault_secrets_provider {
    secret_rotation_enabled  = true
    secret_rotation_interval = "2m"
  }

  auto_scaler_profile {
    balance_similar_node_groups  = true
    scale_down_delay_after_add   = "10m"
    scale_down_unneeded          = "10m"
  }

  tags = local.common_tags
}

resource "azurerm_kubernetes_cluster_node_pool" "user" {
  name                  = "user"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.main.id
  vm_size               = var.aks_vm_size
  node_count            = var.aks_node_count
  vnet_subnet_id        = azurerm_subnet.aks.id
  os_disk_size_gb       = 128

  enable_auto_scaling = true
  min_count           = var.aks_node_count
  max_count           = var.aks_node_count * 3

  node_labels = {
    "workload-type" = "application"
  }

  upgrade_settings {
    max_surge = "33%"
  }

  tags = local.common_tags
}

# Grant AKS kubelet identity AcrPull on ACR
resource "azurerm_role_assignment" "aks_acr_pull" {
  principal_id                     = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
  role_definition_name             = "AcrPull"
  scope                            = azurerm_container_registry.main.id
  skip_service_principal_aad_check = true
}

###############################################################################
# Key Vault
###############################################################################

data "azurerm_client_config" "current" {}

resource "azurerm_key_vault" "main" {
  name                        = "kv-${local.name_prefix}"
  location                    = azurerm_resource_group.main.location
  resource_group_name         = azurerm_resource_group.main.name
  tenant_id                   = data.azurerm_client_config.current.tenant_id
  sku_name                    = "standard"
  purge_protection_enabled    = true
  soft_delete_retention_days  = 90
  enable_rbac_authorization   = true

  network_acls {
    bypass                     = "AzureServices"
    default_action             = "Deny"
    virtual_network_subnet_ids = [azurerm_subnet.aks.id]
  }

  tags = local.common_tags
}

# Grant AKS pods (via workload identity) Key Vault Secrets User
resource "azurerm_role_assignment" "aks_kv_secrets_user" {
  principal_id         = azurerm_kubernetes_cluster.main.identity[0].principal_id
  role_definition_name = "Key Vault Secrets User"
  scope                = azurerm_key_vault.main.id
}

# Grant APIM managed identity Key Vault Secrets User
resource "azurerm_role_assignment" "apim_kv_secrets_user" {
  principal_id         = azurerm_api_management.main.identity[0].principal_id
  role_definition_name = "Key Vault Secrets User"
  scope                = azurerm_key_vault.main.id
}

# Key Vault private endpoint
resource "azurerm_private_endpoint" "key_vault" {
  name                = "pe-kv-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  subnet_id           = azurerm_subnet.private_endpoints.id

  private_service_connection {
    name                           = "psc-kv-${local.name_prefix}"
    private_connection_resource_id = azurerm_key_vault.main.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  tags = local.common_tags
}

###############################################################################
# Service Bus
###############################################################################

resource "azurerm_servicebus_namespace" "main" {
  name                = "sb-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Premium"
  capacity            = 1
  zone_redundant      = true

  tags = local.common_tags
}

resource "azurerm_servicebus_topic" "orders_created" {
  name                      = "orders.created"
  namespace_id              = azurerm_servicebus_namespace.main.id
  enable_partitioning       = false
  max_size_in_megabytes     = 5120
  default_message_ttl       = "P14D"
  duplicate_detection_history_time_window = "PT10M"
  requires_duplicate_detection = true
}

resource "azurerm_servicebus_topic" "inventory_updated" {
  name                  = "inventory.updated"
  namespace_id          = azurerm_servicebus_namespace.main.id
  enable_partitioning   = false
  max_size_in_megabytes = 5120
  default_message_ttl   = "P14D"
}

resource "azurerm_servicebus_topic" "payment_processed" {
  name                  = "payment.processed"
  namespace_id          = azurerm_servicebus_namespace.main.id
  enable_partitioning   = false
  max_size_in_megabytes = 5120
  default_message_ttl   = "P14D"
}

resource "azurerm_servicebus_subscription" "inventory_orders" {
  name                = "sub-inventory-orders"
  topic_id            = azurerm_servicebus_topic.orders_created.id
  max_delivery_count  = 10
  lock_duration       = "PT5M"
  dead_lettering_on_message_expiration = true
}

resource "azurerm_servicebus_subscription" "payment_orders" {
  name                = "sub-payment-orders"
  topic_id            = azurerm_servicebus_topic.orders_created.id
  max_delivery_count  = 10
  lock_duration       = "PT5M"
  dead_lettering_on_message_expiration = true
}

# Service Bus private endpoint
resource "azurerm_private_endpoint" "service_bus" {
  name                = "pe-sb-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  subnet_id           = azurerm_subnet.private_endpoints.id

  private_service_connection {
    name                           = "psc-sb-${local.name_prefix}"
    private_connection_resource_id = azurerm_servicebus_namespace.main.id
    subresource_names              = ["namespace"]
    is_manual_connection           = false
  }

  tags = local.common_tags
}

###############################################################################
# Azure API Management
###############################################################################

resource "azurerm_api_management" "main" {
  name                = "apim-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  publisher_name      = var.apim_publisher_name
  publisher_email     = var.apim_publisher_email
  sku_name            = "${var.apim_sku}_${var.apim_sku_capacity}"

  identity {
    type = "SystemAssigned"
  }

  virtual_network_type = "External"
  virtual_network_configuration {
    subnet_id = azurerm_subnet.apim.id
  }

  sign_in {
    enabled = true
  }

  sign_up {
    enabled = false
    terms_of_service {
      consent_required = true
      enabled          = true
      text             = "By using this API you agree to the terms of service."
    }
  }

  tags = local.common_tags
}

# Application Insights integration for APIM
resource "azurerm_api_management_logger" "main" {
  name                = "apim-logger-${local.name_prefix}"
  api_management_name = azurerm_api_management.main.name
  resource_group_name = azurerm_resource_group.main.name

  application_insights {
    instrumentation_key = azurerm_application_insights.main.instrumentation_key
  }
}

###############################################################################
# Azure Monitor Alerts
###############################################################################

resource "azurerm_monitor_action_group" "main" {
  name                = "ag-${local.name_prefix}"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "microsvcs"
  tags                = local.common_tags
}

resource "azurerm_monitor_metric_alert" "sb_dead_letter" {
  name                = "alert-sb-deadletter-${local.name_prefix}"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_servicebus_namespace.main.id]
  description         = "Fires when dead-lettered messages exceed threshold"
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT15M"

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "DeadletteredMessages"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 50
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }

  tags = local.common_tags
}

###############################################################################
# Outputs
###############################################################################

output "resource_group_name" {
  description = "Name of the primary resource group"
  value       = azurerm_resource_group.main.name
}

output "aks_cluster_name" {
  description = "AKS cluster name"
  value       = azurerm_kubernetes_cluster.main.name
}

output "aks_oidc_issuer_url" {
  description = "AKS OIDC issuer URL (used for Workload Identity federation)"
  value       = azurerm_kubernetes_cluster.main.oidc_issuer_url
}

output "apim_gateway_url" {
  description = "APIM gateway URL"
  value       = azurerm_api_management.main.gateway_url
}

output "apim_developer_portal_url" {
  description = "APIM developer portal URL"
  value       = azurerm_api_management.main.developer_portal_url
}

output "key_vault_uri" {
  description = "Key Vault URI"
  value       = azurerm_key_vault.main.vault_uri
}

output "acr_login_server" {
  description = "Azure Container Registry login server"
  value       = azurerm_container_registry.main.login_server
}

output "service_bus_namespace_fqdn" {
  description = "Service Bus namespace FQDN"
  value       = "${azurerm_servicebus_namespace.main.name}.servicebus.windows.net"
}

output "application_insights_connection_string" {
  description = "Application Insights connection string"
  value       = azurerm_application_insights.main.connection_string
  sensitive   = true
}

output "log_analytics_workspace_id" {
  description = "Log Analytics Workspace ID"
  value       = azurerm_log_analytics_workspace.main.id
}
