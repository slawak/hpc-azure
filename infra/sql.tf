locals {
  # Guide minima in DTU: Scheduler 100, Diagnostics 10, other three 20.
  # Both HA catalogs also exist in Single Head mode. S0 for these two is a lab choice.
  # https://learn.microsoft.com/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps
  # https://learn.microsoft.com/powershell/high-performance-computing/database-capacity-planning-and-tuning-for-microsoft-hpc-pack?view=hpc19-ps
  sql_databases = {
    HPCScheduler   = "S3"
    HPCManagement  = "S1"
    HPCReporting   = "S1"
    HPCMonitoring  = "S1"
    HPCDiagnostics = "S0"
    HPCHAStorage   = "S0"
    HPCHAWitness   = "S0"
  }
}

# The same operator must authenticate for both Terraform and the guest bootstrap.
# No password login. Terraform creates no Entra application or directory role.
# https://learn.microsoft.com/azure/azure-sql/database/authentication-aad-overview
resource "azurerm_mssql_server" "lab" {
  name                          = "sql-${local.lab_id}"
  resource_group_name           = azurerm_resource_group.lab.name
  location                      = azurerm_resource_group.lab.location
  version                       = "12.0"
  public_network_access_enabled = false
  minimum_tls_version           = "1.2"
  connection_policy             = "Proxy"
  tags                          = local.tags

  azuread_administrator {
    login_username              = var.sql_admin_name
    object_id                   = data.azurerm_client_config.current.object_id
    tenant_id                   = data.azurerm_client_config.current.tenant_id
    azuread_authentication_only = true
  }
}

resource "azurerm_mssql_database" "hpc" {
  for_each = local.sql_databases

  name                                = each.key
  server_id                           = azurerm_mssql_server.lab.id
  sku_name                            = each.value
  collation                           = "SQL_Latin1_General_CP1_CI_AS"
  storage_account_type                = "Local"
  transparent_data_encryption_enabled = true
  tags                                = local.tags
}

# Clients must connect to <name>.database.windows.net, never to the private
# IP or the privatelink alias. Proxy keeps this experiment on TCP 1433.
# https://learn.microsoft.com/azure/azure-sql/database/private-endpoint-overview
resource "azurerm_private_dns_zone" "sql" {
  name                = "privatelink.database.windows.net"
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags
}

# https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/private_dns_zone_virtual_network_link
resource "azurerm_private_dns_zone_virtual_network_link" "sql" {
  name                 = "link-${local.lab_id}"
  private_dns_zone_id  = azurerm_private_dns_zone.sql.id
  virtual_network_id   = azurerm_virtual_network.lab.id
  registration_enabled = false
  tags                 = local.tags
}

resource "azurerm_private_endpoint" "sql" {
  name = "pe-${local.lab_id}-sql"
  # The Run 09 sandbox allows only explicitly named network interfaces.
  custom_network_interface_name = var.client_enabled ? "nic-${local.lab_id}-sql" : null
  resource_group_name           = azurerm_resource_group.lab.name
  location                      = azurerm_resource_group.lab.location
  subnet_id                     = azurerm_subnet.sql.id
  tags                          = local.tags

  private_service_connection {
    name                           = "sql"
    is_manual_connection           = false
    private_connection_resource_id = azurerm_mssql_server.lab.id
    subresource_names              = ["sqlServer"]
  }

  ip_configuration {
    name               = "sql"
    private_ip_address = local.sql_private_ip
    subresource_name   = "sqlServer"
    member_name        = "sqlServer"
  }

  private_dns_zone_group {
    name                 = "sql"
    private_dns_zone_ids = [azurerm_private_dns_zone.sql.id]
  }

  depends_on = [azurerm_subnet_network_security_group_association.sql]
}
