variable "subscription_id" {
  description = "Explicit Azure public cloud subscription for this disposable lab."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$", var.subscription_id)) && var.subscription_id != "00000000-0000-0000-0000-000000000000"
    error_message = "Use the non-zero GUID of the intended test subscription."
  }
}

variable "prefix" {
  type        = string
  description = "Short label. Terraform appends a random suffix for each state."
  default     = "hpcad8364"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,14}$", var.prefix))
    error_message = "Use 2 to 15 lowercase letters or digits, starting with a letter."
  }
}

variable "location" {
  type        = string
  description = "Public Azure region name as returned by az account list-locations."
  default     = "swedencentral"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "Use a region identifier such as swedencentral."
  }
}

variable "workgroup_ca" {
  description = "Add an isolated CA01 VM outside the AD domain."
  type        = bool
  default     = false
  nullable    = false
}

variable "client_enabled" {
  description = "Run 09 only. Add a private HPC submitter in the separate client OU."
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition     = !var.client_enabled || var.workgroup_ca
    error_message = "The Run 09 client requires the separate CA01 VM (workgroup_ca = true)."
  }
}

variable "client_vm_size" {
  description = "Independent size for CL01. Check both family quotas and v7 image compatibility."
  type        = string
  default     = "Standard_D2as_v7"
  nullable    = false

  validation {
    condition     = contains(["Standard_D2as_v7", "Standard_D2s_v5", "Standard_D4s_v5"], var.client_vm_size)
    error_message = "CL01 supports Standard_D2as_v7, Standard_D2s_v5 or Standard_D4s_v5."
  }
}

variable "vm_size" {
  type        = string
  description = "Check Trusted Launch support, regional quota and availability before deployment."
  default     = "Standard_D4s_v5"
  nullable    = false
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

variable "sql_admin_name" {
  description = "Display label of the SQL Entra admin. Set to the operator UPN or display name if required by tenant policy. Authorization uses the operator object ID."
  type        = string
  default     = "HpcLabOperator"
  nullable    = false

  validation {
    condition     = length(trimspace(var.sql_admin_name)) > 0 && length(var.sql_admin_name) <= 128
    error_message = "Use a nonempty label of up to 128 characters."
  }
}
