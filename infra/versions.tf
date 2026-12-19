terraform {
  required_version = ">= 1.11.4, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "4.50.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.7.2"
    }
  }
}

# Don't register subscription-wide providers during a lab deployment.
# Pre-register Microsoft.Compute, Microsoft.Network and Microsoft.Sql.
# https://registry.terraform.io/providers/hashicorp/azurerm/4.50.0/docs
provider "azurerm" {
  features {}
  subscription_id                 = var.subscription_id
  resource_provider_registrations = "none"
}

data "azurerm_client_config" "current" {}
