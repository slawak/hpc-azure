terraform {
  required_version = ">= 1.11.4, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "5.16.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.7.2"
    }
  }
}

# Don't register subscription-wide providers during a lab deployment.
# Pre-register Microsoft.Compute, Microsoft.Network and Microsoft.Sql.
# https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs
provider "azurerm" {
  # No subscription-level lookups or provider preflight for the lab agent.
  # The separate administrator checks region, SKUs and quota before Grant.
  # https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/guides/5.0-upgrade-guide
  features {
    enhanced_validation {
      locations          = false
      resource_providers = false
      preflight_enabled  = false
    }
  }
  subscription_id                 = var.subscription_id
  resource_provider_registrations = "none"
}

data "azurerm_client_config" "current" {}
