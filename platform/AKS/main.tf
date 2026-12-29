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

# Saves the private key (.pem) to your local directory
resource "local_sensitive_file" "aks_private_key" {
  content         = tls_private_key.aks.private_key_pem
  filename        = "${path.module}/aks-node-key.pem"
  file_permission = "0600"
}

# Azure metadata object for public key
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

# Grants the cluster identity permission to attach NICs to your subnet
resource "azurerm_role_assignment" "aks_network_contributor" {
  scope                = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-isc-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-isc-01"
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



resource "azurerm_kubernetes_cluster" "aks" {
  name                = "aks-dev-cluster-isc-01"
  location            = "indiasouthcentral"
  resource_group_name = "rg-app-dev-isc-01"
  dns_prefix          = "aks"

  # Explicit Node Resource Group (must NOT exist prior to deployment)
  node_resource_group = "rg-aks_node-dev-isc-01"

  # Identity configuration
  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks.id]
  }

  # Node pool configuration
  default_node_pool {
    name           = "system"
    node_count     = 2
    vm_size        = "Standard_B2ms"
    vnet_subnet_id = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-isc-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-isc-01/subnets/subnet-app-dev-isc-02"
    type           = "VirtualMachineScaleSets"
  }

  # Modern Azure CNI Overlay networking
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    load_balancer_sku   = "standard"

    # Non-overlapping CIDRs for Overlay and K8s Cluster Services
    pod_cidr       = "10.244.0.0/16"
    service_cidr   = "172.20.0.0/16"
    dns_service_ip = "172.20.0.10"
  }

  # Linux OS credentials injected into all nodes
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
# PRIVATE CONTAINER REGISTRY (ACR)
# Premium SKU is required for private endpoints.
# ============================================================

resource "azurerm_container_registry" "acr" {
  name                = "acrappdevisc01" # globally unique, letters and numbers only
  resource_group_name = "rg-app-dev-isc-01"
  location            = "indiasouthcentral"
  sku                 = "Premium"

  admin_enabled                 = false
  public_network_access_enabled = true

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

# AKS nodes (kubelet identity) can pull images from the ACR
resource "azurerm_role_assignment" "aks_acr_pull" {
  scope                            = azurerm_container_registry.acr.id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

# ------------------------------------------------------------
# Private endpoint 1: AKS VNet (India South Central) - image pulls
# ------------------------------------------------------------

resource "azurerm_private_dns_zone" "acr_aks" {
  name                = "privatelink.azurecr.io"
  resource_group_name = "rg-app-dev-isc-01"

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

resource "azurerm_private_dns_zone_virtual_network_link" "acr_aks" {
  name                  = "link-acr-aks-vnet"
  resource_group_name   = "rg-app-dev-isc-01"
  private_dns_zone_name = azurerm_private_dns_zone.acr_aks.name
  virtual_network_id    = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-isc-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-isc-01"
  registration_enabled  = false
}

resource "azurerm_private_endpoint" "acr_aks" {
  name                = "pe-acr-dev-isc-01"
  location            = "indiasouthcentral"
  resource_group_name = "rg-app-dev-isc-01"
  subnet_id           = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-isc-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-isc-01/subnets/subnet-app-dev-isc-02"

  private_service_connection {
    name                           = "psc-acr-dev-isc-01"
    private_connection_resource_id = azurerm_container_registry.acr.id
    subresource_names              = ["registry"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "acr-dns"
    private_dns_zone_ids = [azurerm_private_dns_zone.acr_aks.id]
  }

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------
# Private endpoint 2: GitHub runner VM VNet (East Asia) - image pushes
# Separate DNS zone in the runner's RG (same zone name can't share an RG).
# ------------------------------------------------------------

resource "azurerm_private_dns_zone" "acr_runner" {
  name                = "privatelink.azurecr.io"
  resource_group_name = "rg-app-dev-ea-01"

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

resource "azurerm_private_dns_zone_virtual_network_link" "acr_runner" {
  name                  = "link-acr-runner-vnet"
  resource_group_name   = "rg-app-dev-ea-01"
  private_dns_zone_name = azurerm_private_dns_zone.acr_runner.name
  virtual_network_id    = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-ea-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-ea-01"
  registration_enabled  = false
}

resource "azurerm_private_endpoint" "acr_runner" {
  name                = "pe-acr-dev-ea-01"
  location            = "eastasia"
  resource_group_name = "rg-app-dev-ea-01"
  subnet_id           = "/subscriptions/3aee3430-ef4c-4171-b904-ec2dd5416a82/resourceGroups/rg-appnet-dev-ea-01/providers/Microsoft.Network/virtualNetworks/vnet-app-dev-ea-01/subnets/subnet-app-dev-ea-01"

  private_service_connection {
    name                           = "psc-acr-dev-ea-01"
    private_connection_resource_id = azurerm_container_registry.acr.id
    subresource_names              = ["registry"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "acr-dns"
    private_dns_zone_ids = [azurerm_private_dns_zone.acr_runner.id]
  }

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

# ============================================================
# OUTPUTS
# ============================================================

output "acr_login_server" {
  value = azurerm_container_registry.acr.login_server
}

output "aks_get_credentials" {
  value = "az aks get-credentials --resource-group rg-app-dev-isc-01 --name ${azurerm_kubernetes_cluster.aks.name}"
}