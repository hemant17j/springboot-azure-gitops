terraform {
  required_version = ">= 1.5.0"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {
    resource_group_name  = "rg-app-dev-isc-01"
    storage_account_name = "sttfstatehemant01"
    container_name       = "tfstate"
    key                  = "pip.tfstate"
  }
}

provider "azurerm" {
  features {}
  subscription_id                 = "3aee3430-ef4c-4171-b904-ec2dd5416a82"
  resource_provider_registrations = "none"
}


resource "azurerm_public_ip" "gateway" {
  name                = "pip-gateway-dev-isc-01"
  location            = "indiasouthcentral"
  resource_group_name = "rg-app-dev-isc-01"

  allocation_method = "Static"
  sku               = "Standard"

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
    Workload    = "Gateway"
  }

}

output "gateway_public_ip" {
  value = azurerm_public_ip.gateway.ip_address
}