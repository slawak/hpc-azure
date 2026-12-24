# Stable interface for the deployment controller. Keep lab safe to print.
output "lab" {
  description = "McmStandard24 guest inventory. The site and HPC use separate SQL Server instances."
  value = {
    lab_id          = local.lab_id
    subscription_id = var.subscription_id
    resource_group  = data.azurerm_resource_group.lab.name
    location        = data.azurerm_resource_group.lab.location
    vm_names        = { for node, vm in azurerm_windows_virtual_machine.node : node => vm.name }
    # Compute instance UUID changes on VM replacement, even if its ARM path is reused.
    vm_ids         = { for node, vm in azurerm_windows_virtual_machine.node : node => vm.virtual_machine_id }
    private_ips    = local.nodes
    admin_user     = local.admin_user
    domain_fqdn    = local.domain_fqdn
    domain_netbios = local.domain_netbios
    profile        = local.tags.purpose
    vm_sizes       = local.sizes
    sql_fqdn       = "SQL01.${local.domain_fqdn}"
    sql_private_ip = local.nodes.SQL01
  }
  depends_on = [azurerm_virtual_machine_data_disk_attachment.directory]
}

output "credentials" {
  description = "Read only in memory. Treat state and all unredacted JSON output as secrets."
  sensitive   = true
  value = merge({
    vm_passwords       = { for node in keys(local.nodes) : node => random_password.lab[node].result }
    pfx_password       = random_password.lab["pfx"].result
    job_password       = random_password.lab["job"].result
    dsrm_password      = random_password.lab["dsrm"].result
    join_password      = random_password.lab["join"].result
    setup_password     = random_password.lab["setup"].result
    mcm_admin_password = random_password.lab["mcm_admin"].result
    mcm_join_password  = random_password.lab["mcm_join"].result
    }, var.run10 ? {
    hpcsubmit_password = random_password.lab["hpcsubmit"].result
    hpcdenied_password = random_password.lab["hpcdenied"].result
  } : {})
}
