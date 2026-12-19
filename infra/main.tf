locals {
  lab_id         = "${var.prefix}-${random_id.lab.hex}"
  admin_user     = "hpclabadmin"
  domain_fqdn    = "hpc.test"
  domain_netbios = "HPCLAB"
  tags = {
    purpose = "HPC Pack 2019 disposable AD DS lab"
    lab_id  = local.lab_id
    build   = "6.3.8364"
  }

  # These computer names are also the PowerShell inventory keys.
  hpc_nodes = {
    HN01 = "10.77.0.10"
    CN01 = "10.77.0.11"
    CN02 = "10.77.0.12"
  }
  nodes          = merge(local.hpc_nodes, { DC01 = "10.77.0.4" }, var.workgroup_ca ? { CA01 = "10.77.0.5" } : {})
  roles          = { HN01 = "head", CN01 = "compute", CN02 = "compute", DC01 = "domain-controller", CA01 = "workgroup-ca" }
  sql_private_ip = "10.77.1.10"
}

resource "random_id" "lab" {
  byte_length = 4
}

resource "azurerm_resource_group" "lab" {
  name     = "rg-${local.lab_id}"
  location = var.location
  tags     = local.tags
}

# Sensitive output masking does not encrypt Terraform state.
# https://developer.hashicorp.com/terraform/language/manage-sensitive-data
resource "random_password" "lab" {
  for_each = toset(concat(keys(local.nodes), ["pfx", "job", "dsrm", "join", "setup"]))

  length           = 32
  min_lower        = 4
  min_upper        = 4
  min_numeric      = 4
  min_special      = 2
  override_special = "_!-+"
}
