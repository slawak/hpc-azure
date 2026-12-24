# Stable interface for the deployment controller. Keep lab safe to print.
output "lab" {
  description = "Lab inventory and Entra object IDs. sql_admin is the deploying principal."
  value = {
    lab_id          = local.lab_id
    subscription_id = var.subscription_id
    resource_group  = azurerm_resource_group.lab.name
    location        = azurerm_resource_group.lab.location
    vm_names        = { for node, vm in azurerm_windows_virtual_machine.node : node => vm.name }
    # Compute instance UUID changes on VM replacement, even if its ARM path is reused.
    vm_ids            = { for node, vm in azurerm_windows_virtual_machine.node : node => vm.virtual_machine_id }
    private_ips       = local.nodes
    admin_user        = local.admin_user
    domain_fqdn       = local.domain_fqdn
    domain_netbios    = local.domain_netbios
    head_principal_id = azurerm_windows_virtual_machine.node["HN01"].identity[0].principal_id
    sql_fqdn          = azurerm_mssql_server.lab.fully_qualified_domain_name
    sql_private_ip    = local.sql_private_ip
    sql_admin         = data.azurerm_client_config.current.object_id
  }

  depends_on = [
    azurerm_virtual_machine_data_disk_attachment.directory,
    azurerm_mssql_database.hpc,
    azurerm_private_dns_zone_virtual_network_link.sql,
    azurerm_private_endpoint.sql
  ]
}

output "credentials" {
  description = "Read only in memory. Treat state and all unredacted JSON output as secrets."
  sensitive   = true
  value = merge(
    {
      vm_passwords   = { for node in keys(local.nodes) : node => random_password.lab[node].result }
      pfx_password   = random_password.lab["pfx"].result
      job_password   = random_password.lab["job"].result
      dsrm_password  = random_password.lab["dsrm"].result
      join_password  = random_password.lab["join"].result
      setup_password = random_password.lab["setup"].result
    },
    var.client_enabled ? {
      submit_password      = random_password.lab["submit"].result
      deny_password        = random_password.lab["deny"].result
      client_join_password = random_password.lab["client_join"].result
    } : {}
  )
}
