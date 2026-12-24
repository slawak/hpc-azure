locals {
  lab_id         = trimprefix(var.resource_group_name, "rg-")
  admin_user     = "hpclabadmin"
  domain_fqdn    = "hpc.test"
  domain_netbios = "HPCLAB"
  tags = {
    purpose = "McmStandard24"
    lab_id  = local.lab_id
    build   = "6.3.8364"
  }

  # These computer names are also the PowerShell inventory keys.
  hpc_nodes = {
    HN01 = "10.77.0.10"
    CN01 = "10.77.0.11"
    CN02 = "10.77.0.12"
  }
  nodes = merge(local.hpc_nodes, {
    DC01  = "10.77.0.4"
    CA01  = "10.77.0.5"
    CM01  = "10.77.0.6"
    SQL01 = "10.77.0.7"
  }, var.run10 ? { CL01 = "10.77.0.8", OPS01 = "10.77.0.9" } : {})
  roles = merge({
    DC01  = "domain-controller"
    CA01  = var.run10 ? "enterprise-ca" : "workgroup-ca"
    CM01  = "primary-site"
    SQL01 = "hpc-sql"
    HN01  = "head"
    CN01  = "compute"
    CN02  = "compute"
  }, var.run10 ? { CL01 = "job-client", OPS01 = "management" } : {})
  sizes = merge({
    DC01  = "Standard_D2s_v5"
    CA01  = "Standard_D2s_v5"
    CM01  = "Standard_D4s_v5"
    SQL01 = "Standard_D4s_v5"
    HN01  = "Standard_D4as_v7"
    CN01  = "Standard_D4as_v7"
    CN02  = "Standard_D4as_v7"
  }, var.run10 ? { CL01 = "Standard_D2s_v5", OPS01 = "Standard_D2s_v5" } : {})
  clients = concat(values(local.hpc_nodes), [local.nodes.SQL01], var.run10 ? [local.nodes.CL01, local.nodes.OPS01] : [])
  members = concat(local.clients, [local.nodes.CM01], var.run10 ? [local.nodes.CA01] : [])
}

# The expiry workflow runs outside this state and outside the lab resource group.
# Perform Test-McmCapacity.ps1 immediately before planning. A tag alone does not
# prove that the watchdog is currently enabled and has the correct role.
data "azurerm_resource_group" "lab" {
  name = var.resource_group_name

  lifecycle {
    postcondition {
      condition = try(
        try(self.tags["hpcRun"], "") == (var.run10 ? "10" : "") &&
        (!var.run10 || (!var.enable_bastion && can(self.tags["hpcGrant"]) && !can(self.tags["hpcCleanup"]))) &&
        self.location == "swedencentral" &&
        self.tags["purpose"] == "McmStandard24" &&
        self.tags["hpcLab"] == local.lab_id &&
        can(regex("^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$", self.tags["hpcLease"])) &&
        endswith(local.lab_id, substr(self.tags["hpcLease"], 0, 8)) &&
        can(regex("^[0-9]{10}$", self.tags["hpcExpiry"])) &&
        timecmp(timeadd("1970-01-01T00:00:00Z", "${self.tags["hpcExpiry"]}s"), timeadd(plantimestamp(), "30m")) > 0,
        false
      )
      error_message = "Expected a marked McmStandard24 lease in Sweden Central with more than 30 minutes remaining."
    }
  }
}

# Sensitive output masking does not encrypt Terraform state.
# https://developer.hashicorp.com/terraform/language/manage-sensitive-data
resource "random_password" "lab" {
  for_each = toset(concat(keys(local.nodes), ["pfx", "job", "dsrm", "join", "setup", "mcm_admin", "mcm_join"], var.run10 ? ["hpcsubmit", "hpcdenied"] : []))

  length           = 32
  min_lower        = 4
  min_upper        = 4
  min_numeric      = 4
  min_special      = 2
  override_special = "_!-+"
}
