# Terraform mocks only. No Azure credentials or resources are used.
# https://developer.hashicorp.com/terraform/language/tests/mocking
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "11111111-2222-3333-4444-555555555555"
      client_id       = "cccccccc-cccc-cccc-cccc-cccccccccccc"
      object_id       = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
      tenant_id       = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    }
  }

  mock_resource "azurerm_mssql_server" {
    defaults = {
      id                          = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Sql/servers/sql-hpc8364-1234abcd"
      fully_qualified_domain_name = "sql-hpc8364-1234abcd.database.windows.net"
    }
  }
}

mock_provider "random" {
  # Only the offline mock. AzureRM checks Windows complexity even for a test VM.
  mock_resource "random_password" {
    defaults = { result = "MockOnly-0123456789-abcdefgh-XYZ" }
  }

  mock_resource "random_id" {
    defaults = { hex = "1234abcd" }
  }
}

# AzureRM parses linked IDs even under mocks. Supply valid, isolated fixture paths.
override_resource {
  target = azurerm_virtual_network.lab
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test" }
}
override_resource {
  target = azurerm_subnet.nodes
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/hpc" }
}
override_resource {
  target = azurerm_subnet.sql
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/sql-endpoint" }
}
override_resource {
  target = azurerm_network_security_group.nodes
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/networkSecurityGroups/nsg-nodes" }
}
override_resource {
  target = azurerm_network_security_group.sql
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/networkSecurityGroups/nsg-sql" }
}
override_resource {
  target = azurerm_public_ip.egress
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/publicIPAddresses/pip-test" }
}
override_resource {
  target = azurerm_nat_gateway.egress
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/natGateways/nat-test" }
}
override_resource {
  target = azurerm_private_dns_zone.sql
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/privateDnsZones/privatelink.database.windows.net" }
}
override_resource {
  target = azurerm_network_interface.node["HN01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-hn01" }
}
override_resource {
  target = azurerm_network_interface.node["CN01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cn01" }
}
override_resource {
  target = azurerm_network_interface.node["CN02"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpc8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cn02" }
}

variables {
  subscription_id = "11111111-2222-3333-4444-555555555555"
}

run "lab_contract" {
  command = apply

  assert {
    condition = (
      output.lab.lab_id == "hpc8364-1234abcd" &&
      output.lab.sql_admin == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      output.lab.head_principal_id == azurerm_windows_virtual_machine.node["HN01"].identity[0].principal_id &&
      output.lab.sql_fqdn == "sql-hpc8364-1234abcd.database.windows.net" &&
      toset(keys(output.lab.vm_names)) == toset(["HN01", "CN01", "CN02"]) &&
      toset(keys(output.lab.private_ips)) == toset(keys(output.lab.vm_names))
    )
    error_message = "The PowerShell inventory or the identity contract changed."
  }

  assert {
    condition = alltrue([
      for key, vm in azurerm_windows_virtual_machine.node :
      vm.computer_name == key && vm.secure_boot_enabled && vm.vtpm_enabled &&
      vm.provision_vm_agent && vm.allow_extension_operations &&
      vm.source_image_reference[0].sku == "2025-datacenter-g2" &&
      (key == "HN01" ? vm.identity[0].type == "SystemAssigned" : length(vm.identity) == 0)
    ])
    error_message = "All three nodes need a trusted Windows 2025 image and only the head may get an identity."
  }

  assert {
    condition = alltrue([
      for key, nic in azurerm_network_interface.node :
      length(nic.ip_configuration) == 1 &&
      nic.ip_configuration[0].public_ip_address_id == null &&
      nic.ip_configuration[0].private_ip_address_allocation == "Static" &&
      nic.ip_configuration[0].private_ip_address == output.lab.private_ips[key]
    ])
    error_message = "VM interfaces must carry just the expected static private addresses."
  }

  assert {
    condition = (
      toset(keys(output.credentials)) == toset(["vm_passwords", "pfx_password", "job_password"]) &&
      toset(keys(output.credentials.vm_passwords)) == toset(keys(output.lab.vm_names)) &&
      length(random_password.lab) == 5 &&
      alltrue([for p in random_password.lab : p.length == 32 && p.min_special > 0 && p.override_special == "_!-+"])
    )
    error_message = "Credential outputs or password generation settings changed."
  }

  assert {
    condition = (
      !azurerm_mssql_server.lab.public_network_access_enabled &&
      azurerm_mssql_server.lab.minimum_tls_version == "1.2" &&
      azurerm_mssql_server.lab.connection_policy == "Proxy" &&
      azurerm_mssql_server.lab.azuread_administrator[0].azuread_authentication_only &&
      azurerm_mssql_server.lab.azuread_administrator[0].object_id == output.lab.sql_admin &&
      azurerm_private_dns_zone.sql.name == "privatelink.database.windows.net" &&
      azurerm_private_dns_zone_virtual_network_link.sql.private_dns_zone_id == azurerm_private_dns_zone.sql.id &&
      azurerm_private_dns_zone_virtual_network_link.sql.virtual_network_id == azurerm_virtual_network.lab.id &&
      !azurerm_private_dns_zone_virtual_network_link.sql.registration_enabled &&
      azurerm_private_endpoint.sql.ip_configuration[0].private_ip_address == output.lab.sql_private_ip &&
      azurerm_subnet.sql.private_endpoint_network_policies == "NetworkSecurityGroupEnabled"
    )
    error_message = "SQL must be Entra-only, private, TLS secured and reachable via the expected proxy endpoint."
  }

  assert {
    condition = { for key, db in azurerm_mssql_database.hpc : db.name => db.sku_name } == {
      HPCScheduler   = "S3"
      HPCManagement  = "S1"
      HPCReporting   = "S1"
      HPCMonitoring  = "S1"
      HPCDiagnostics = "S0"
      HPCHAStorage   = "S0"
      HPCHAWitness   = "S0"
    }
    error_message = "A single head requires all seven HPC databases and their expected initial sizes."
  }

  assert {
    condition = (
      !azurerm_subnet.nodes.default_outbound_access_enabled &&
      azurerm_subnet_nat_gateway_association.nodes.nat_gateway_id == azurerm_nat_gateway.egress.id &&
      azurerm_subnet_network_security_group_association.nodes.network_security_group_id == azurerm_network_security_group.nodes.id &&
      azurerm_subnet_network_security_group_association.sql.network_security_group_id == azurerm_network_security_group.sql.id &&
      toset([for r in azurerm_network_security_group.nodes.security_rule : r.direction if r.access == "Deny" && r.priority == 4096]) == toset(["Inbound", "Outbound"]) &&
      alltrue([for r in azurerm_network_security_group.nodes.security_rule :
        r.direction != "Inbound" || r.access != "Allow" ||
        (r.source_address_prefixes == toset(values(output.lab.private_ips)) && r.destination_address_prefixes == toset(values(output.lab.private_ips)))
      ])
    )
    error_message = "The cluster subnet must reject non-cluster inbound traffic and use explicit egress."
  }

  assert {
    condition = (
      length(azurerm_network_security_group.sql.security_rule) == 2 &&
      anytrue([for r in azurerm_network_security_group.sql.security_rule :
        r.direction == "Inbound" && r.access == "Allow" && r.protocol == "Tcp" &&
        r.source_address_prefix == output.lab.private_ips.HN01 && r.destination_port_range == "1433" &&
        r.destination_address_prefix == output.lab.sql_private_ip
      ]) &&
      anytrue([for r in azurerm_network_security_group.sql.security_rule :
        r.direction == "Inbound" && r.access == "Deny" && r.source_address_prefix == "*" && r.destination_port_range == "*"
      ])
    )
    error_message = "The private endpoint must only accept SQL from HN01."
  }
}

run "reject_placeholder" {
  command = plan
  variables {
    subscription_id = "00000000-0000-0000-0000-000000000000"
  }
  expect_failures = [var.subscription_id]
}

run "reject_unsafe_prefix" {
  command = plan
  variables {
    prefix = "A bad label!"
  }
  expect_failures = [var.prefix]
}

run "reject_unpinnable_image" {
  command = plan
  variables {
    image_version = "preview"
  }
  expect_failures = [var.image_version]
}
