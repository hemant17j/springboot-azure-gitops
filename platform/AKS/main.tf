
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }

  backend "azurerm" {
    resource_group_name  = "rg-app-dev-isc-01"
    storage_account_name = "sttfstatehemant01"
    container_name       = "tfstate"
    key                  = "aks.tfstate"
  }
}

provider "azurerm" {
  features {}

  subscription_id                 = "3aee3430-ef4c-4171-b904-ec2dd5416a82"
  resource_provider_registrations = "none"
}

# ============================================================
# SSH KEY GENERATION & LOCAL STORAGE
# ============================================================

resource "tls_private_key" "aks" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "local_sensitive_file" "aks_private_key" {
  content         = tls_private_key.aks.private_key_pem
  filename        = "${path.module}/aks-node-key.pem"
  file_permission = "0600"
}

resource "azurerm_ssh_public_key" "aks" {
  name                = "sshkey-aks-private-01"
  resource_group_name = "rg-app-dev-isc-01"
  location            = "indiasouthcentral"

  public_key = tls_private_key.aks.public_key_openssh

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

# ============================================================
# MANAGED IDENTITY & NETWORK RBAC
# ============================================================

resource "azurerm_user_assigned_identity" "aks" {
  name                = "id-aks-dev-isc-01"
  resource_group_name = "rg-app-dev-isc-01"
  location            = "indiasouthcentral"

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

data "azurerm_public_ip" "aks" {
  name                = "pip-gateway-dev-isc-01"
  resource_group_name = "rg-app-dev-isc-01"
}

resource "azurerm_role_assignment" "aks_network_contributor" {
  scope = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-isc-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-isc-01"

  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.aks.principal_id
  principal_type       = "ServicePrincipal"

  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "aks_pip_network_contributor" {
  scope                = data.azurerm_public_ip.aks.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.aks.principal_id
  principal_type       = "ServicePrincipal"

  skip_service_principal_aad_check = true
}

# ============================================================
# AKS CLUSTER
# ============================================================

resource "azurerm_kubernetes_cluster" "aks" {
  name                = "aks-dev-cluster-isc-01"
  location            = "indiasouthcentral"
  resource_group_name = "rg-app-dev-isc-01"
  dns_prefix          = "aks"

  node_resource_group = "rg-aks_node-dev-isc-01"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks.id]
  }

  default_node_pool {
    name           = "system"
    node_count     = 2
    vm_size        = "Standard_B2ms"
    vnet_subnet_id = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-isc-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-isc-01/subnets/subnet-app-dev-isc-02"
    type           = "VirtualMachineScaleSets"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    load_balancer_sku   = "standard"

    pod_cidr       = "10.244.0.0/16"
    service_cidr   = "172.20.0.0/16"
    dns_service_ip = "172.20.0.10"
  }

  linux_profile {
    admin_username = "hemant"

    ssh_key {
      key_data = tls_private_key.aks.public_key_openssh
    }
  }

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }

  depends_on = [
    azurerm_role_assignment.aks_network_contributor,
    azurerm_role_assignment.aks_pip_network_contributor
  ]
}

# ============================================================
# AZURE CONTAINER REGISTRY
# Standard SKU - Public access
# No Private Endpoint
# ============================================================

resource "azurerm_container_registry" "acr" {
  name                = "acrappdevisc01"
  resource_group_name = "rg-app-dev-isc-01"
  location            = "indiasouthcentral"

  sku = "Premium"

  admin_enabled                 = false
  public_network_access_enabled = true

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

# ============================================================
# AKS ACR PULL PERMISSION
# ============================================================

resource "azurerm_role_assignment" "aks_acr_pull" {
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPull"

  principal_id   = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
  principal_type = "ServicePrincipal"

  skip_service_principal_aad_check = true
}

# ============================================================
# OUTPUTS
# ============================================================

output "acr_login_server" {
  value = azurerm_container_registry.acr.login_server
}

output "acr_sku" {
  value = azurerm_container_registry.acr.sku
}

output "acr_public_network_access" {
  value = azurerm_container_registry.acr.public_network_access_enabled
}

output "aks_get_credentials" {
  value = "az aks get-credentials --resource-group rg-app-dev-isc-01 --name ${azurerm_kubernetes_cluster.aks.name}"
}
