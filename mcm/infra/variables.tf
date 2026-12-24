variable "subscription_id" {
  description = "Explicit Azure public cloud subscription for this disposable lab."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$", var.subscription_id)) && var.subscription_id != "00000000-0000-0000-0000-000000000000"
    error_message = "Use the non-zero GUID of the intended test subscription."
  }
}

variable "image_version" {
  type        = string
  description = "Pin an available version from the selected region for reproducible lab runs."
  default     = "latest"
  nullable    = false

  validation {
    condition     = var.image_version == "latest" || can(regex("^[0-9]+[.][0-9]+[.][0-9]+$", var.image_version))
    error_message = "Enter latest or a Marketplace image version in x.y.z format."
  }
}

variable "resource_group_name" {
  description = "Fresh group created by the operator for the selected lease profile."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^rg-hpcmcm08-[0-9a-f]{8}$", var.resource_group_name))
    error_message = "Use the dedicated group from New-McmLease.ps1."
  }
}

variable "enable_bastion" {
  description = "Optional paid Azure Bastion Standard for interactive administration of the five domain members only."
  type        = bool
  default     = false
  nullable    = false
}

variable "run10" {
  description = "Use only for a nine-machine Run 10 lease with supervised agent cleanup."
  type        = bool
  default     = false
  nullable    = false
}
