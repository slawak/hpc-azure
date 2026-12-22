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
      id                          = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Sql/servers/sql-hpcad8364-1234abcd"
      fully_qualified_domain_name = "sql-hpcad8364-1234abcd.database.windows.net"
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
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test" }
}
override_resource {
  target = azurerm_subnet.nodes
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/hpc" }
}
override_resource {
  target = azurerm_subnet.sql
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/sql-endpoint" }
}
override_resource {
  target = azurerm_network_security_group.nodes
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkSecurityGroups/nsg-nodes" }
}
override_resource {
  target = azurerm_network_security_group.sql
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkSecurityGroups/nsg-sql" }
}
override_resource {
  target = azurerm_public_ip.egress
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/publicIPAddresses/pip-test" }
}
override_resource {
  target = azurerm_nat_gateway.egress
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/natGateways/nat-test" }
}
override_resource {
  target = azurerm_private_dns_zone.sql
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/privateDnsZones/privatelink.database.windows.net" }
}
override_resource {
  target = azurerm_managed_disk.directory
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Compute/disks/disk-test" }
}
override_resource {
  target = azurerm_windows_virtual_machine.node["DC01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Compute/virtualMachines/dc01" }
}
override_resource {
  target = azurerm_network_interface.node["HN01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-hn01" }
}
override_resource {
  target = azurerm_network_interface.node["DC01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-dc01" }
}
override_resource {
  target = azurerm_network_interface.node["CN01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cn01" }
}
override_resource {
  target = azurerm_network_interface.node["CN02"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cn02" }
}
override_resource {
  target = azurerm_network_interface.node["CA01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-ca01" }
}
override_resource {
  target = azurerm_network_interface.node["CL01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cl01" }
}

variables {
  subscription_id = "11111111-2222-3333-4444-555555555555"
}

run "lab_contract" {
  command = apply

  assert {
    condition = (
      output.lab.location == var.location &&
      azurerm_mssql_server.lab.location == output.lab.location &&
      alltrue([for vm in azurerm_windows_virtual_machine.node : vm.location == output.lab.location])
    )
    error_message = "The lab, SQL server and all four VMs must use the configured region."
  }

  assert {
    condition = (
      output.lab.lab_id == "hpcad8364-1234abcd" &&
      output.lab.sql_admin == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      output.lab.head_principal_id == azurerm_windows_virtual_machine.node["HN01"].identity[0].principal_id &&
      output.lab.sql_fqdn == "sql-hpcad8364-1234abcd.database.windows.net" &&
      output.lab.domain_fqdn == "hpc.test" && output.lab.domain_netbios == "HPCLAB" &&
      output.lab.admin_user == "hpclabadmin" &&
      output.lab.private_ips.DC01 == "10.77.0.4" &&
      toset(keys(output.lab.vm_names)) == toset(["DC01", "HN01", "CN01", "CN02"]) &&
      toset(keys(output.lab.vm_ids)) == toset(keys(output.lab.vm_names)) &&
      alltrue([for k, id in output.lab.vm_ids : id == azurerm_windows_virtual_machine.node[k].virtual_machine_id]) &&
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
    error_message = "All four VMs need a trusted Windows 2025 image and only the head may get an identity."
  }

  assert {
    condition = alltrue([
      for key, nic in azurerm_network_interface.node :
      length(nic.ip_configuration) == 1 &&
      nic.ip_configuration[0].public_ip_address_id == null &&
      nic.ip_configuration[0].private_ip_address_allocation == "Static" &&
      nic.ip_configuration[0].private_ip_address == output.lab.private_ips[key] &&
      (key == "DC01" ? length(nic.dns_servers) == 0 : nic.dns_servers == tolist([output.lab.private_ips.DC01]))
    ])
    error_message = "VMs need fixed private addresses. Only DC01 boots with Azure DNS."
  }

  assert {
    condition = (
      azurerm_managed_disk.directory.name == "disk-${output.lab.lab_id}-adds" &&
      azurerm_managed_disk.directory.disk_size_gb == 32 &&
      azurerm_managed_disk.directory.create_option == "Empty" &&
      azurerm_virtual_machine_data_disk_attachment.directory.managed_disk_id == azurerm_managed_disk.directory.id &&
      azurerm_virtual_machine_data_disk_attachment.directory.virtual_machine_id == azurerm_windows_virtual_machine.node["DC01"].id &&
      azurerm_virtual_machine_data_disk_attachment.directory.lun == 0 &&
      azurerm_virtual_machine_data_disk_attachment.directory.caching == "None"
    )
    error_message = "The AD DS data disk must be attached only to DC01 at LUN 0 without host caching."
  }

  assert {
    condition = (
      toset(keys(output.credentials)) == toset(["vm_passwords", "pfx_password", "job_password", "dsrm_password", "join_password", "setup_password"]) &&
      toset(keys(output.credentials.vm_passwords)) == toset(keys(output.lab.vm_names)) &&
      length(random_password.lab) == 9 &&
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
      anytrue([for r in azurerm_network_security_group.nodes.security_rule :
        r.direction == "Inbound" && r.access == "Deny" && r.priority == 100 &&
        r.destination_port_ranges == toset(["3389", "5985", "5986"])
      ]) &&
      length([for r in azurerm_network_security_group.nodes.security_rule : r if r.direction == "Inbound" && r.access == "Allow"]) == 4 &&
      alltrue([for direction in ["Inbound", "Outbound"] :
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.direction == direction && r.access == "Allow" &&
          r.source_address_prefixes == toset(values(local.hpc_nodes)) &&
          r.destination_address_prefixes == toset(values(local.hpc_nodes))
        ])
      ])
    )
    error_message = "The cluster subnet must reject non-cluster inbound traffic and use explicit egress."
  }

  assert {
    condition = anytrue([for r in azurerm_network_security_group.nodes.security_rule :
      r.name == "AllowActivation" && r.direction == "Outbound" && r.access == "Allow" &&
      r.protocol == "Tcp" && r.destination_port_range == "1688" &&
      r.source_address_prefixes == toset(values(local.nodes)) &&
      r.destination_address_prefixes == toset(["20.118.99.224", "40.83.235.53"])
    ])
    error_message = "Windows activation must target the two Azure KMS addresses over TCP 1688."
  }

  assert {
    condition = (
      !contains(values(local.hpc_nodes), output.lab.private_ips.DC01) &&
      alltrue([for direction in ["Inbound", "Outbound"] :
        alltrue([for protocol in ["Tcp", "Udp", "Icmp"] :
          anytrue([for r in azurerm_network_security_group.nodes.security_rule :
            r.direction == direction && r.access == "Allow" && r.protocol == protocol &&
            r.source_address_prefixes == toset(values(local.hpc_nodes)) &&
            r.destination_address_prefix == output.lab.private_ips.DC01 &&
            (protocol == "Tcp" ? r.destination_port_ranges == toset(["53", "88", "135", "389", "445", "464", "3268", "49152-65535"]) :
              protocol == "Udp" ? r.destination_port_ranges == toset(["53", "88", "123", "389", "464"]) :
            r.destination_port_range == "*")
          ])
        ])
      ])
    )
    error_message = "Only the HPC clients may initiate the allowed domain traffic to DC01."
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

run "workgroup_ca" {
  command = apply
  variables {
    workgroup_ca = true
  }
  assert {
    condition     = output.lab.location == "swedencentral"
    error_message = "The default lab region must be Sweden Central."
  }
  assert {
    condition = (
      length(output.lab.vm_names) == 5 &&
      output.lab.private_ips.CA01 == "10.77.0.5" &&
      length(azurerm_network_interface.node["CA01"].dns_servers) == 0 &&
      azurerm_network_interface.node["CA01"].ip_configuration[0].public_ip_address_id == null &&
      length(azurerm_windows_virtual_machine.node["CA01"].identity) == 0 &&
      !contains(values(local.hpc_nodes), output.lab.private_ips.CA01) &&
      length(random_password.lab) == 10 &&
      length(keys(output.credentials)) == 6 &&
      length(azurerm_network_security_group.nodes.security_rule) == 14 &&
      alltrue([for nic in azurerm_network_interface.node : !nic.accelerated_networking_enabled])
    )
    error_message = "CA01 needs a separate private address, Azure DNS and no HPC membership or managed identity."
  }
}

run "client_09" {
  command = apply
  variables {
    workgroup_ca   = true
    client_enabled = true
  }

  assert {
    condition = (
      toset(keys(output.lab.vm_names)) == toset(["DC01", "CA01", "HN01", "CN01", "CN02", "CL01"]) &&
      toset(keys(output.lab.vm_ids)) == toset(keys(output.lab.vm_names)) &&
      output.lab.private_ips.CL01 == "10.77.0.20" &&
      length(toset(values(output.lab.private_ips))) == 6 &&
      azurerm_network_interface.node["CL01"].dns_servers == tolist([output.lab.private_ips.DC01]) &&
      azurerm_network_interface.node["CL01"].ip_configuration[0].private_ip_address == output.lab.private_ips.CL01 &&
      azurerm_network_interface.node["CL01"].ip_configuration[0].public_ip_address_id == null &&
      alltrue([for nic in azurerm_network_interface.node : nic.accelerated_networking_enabled]) &&
      alltrue([for k, vm in azurerm_windows_virtual_machine.node :
        vm.os_disk[0].name == "os-${output.lab.lab_id}-${lower(k)}" &&
        vm.secure_boot_enabled && vm.vtpm_enabled &&
        (k == "HN01" ? vm.identity[0].type == "SystemAssigned" : length(vm.identity) == 0)
      ]) &&
      azurerm_private_endpoint.sql.custom_network_interface_name == "nic-${output.lab.lab_id}-sql" &&
      azurerm_windows_virtual_machine.node["CL01"].tags.role == "client" &&
      azurerm_windows_virtual_machine.node["CL01"].size == "Standard_D2as_v7" &&
      azurerm_windows_virtual_machine.node["CL01"].disk_controller_type == "NVMe"
    )
    error_message = "CL01 needs a distinct private IP, AD DNS, no managed identity and a v7-compatible disk."
  }

  assert {
    condition = (
      length(random_password.lab) == 14 && issensitive(output.credentials) &&
      toset(keys(output.credentials.vm_passwords)) == toset(keys(output.lab.vm_names)) &&
      alltrue([for key in ["submit", "deny", "client_join"] :
        output.credentials["${key}_password"] == random_password.lab[key].result
      ])
    )
    error_message = "CL01 needs separate local, submitter, denied-user and join credentials."
  }

  assert {
    condition = (
      toset(keys(local.hpc_nodes)) == toset(["HN01", "CN01", "CN02"]) &&
      toset(keys(local.ad_members)) == toset(["HN01", "CN01", "CN02", "CL01"]) &&
      length(azurerm_network_security_group.nodes.security_rule) == 16 &&
      alltrue([for dir in ["Inbound", "Outbound"] :
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.name == "AllowClientScheduler${dir}" && r.access == "Allow" && r.direction == dir &&
          r.protocol == "Tcp" && r.priority == 114 &&
          r.source_address_prefix == output.lab.private_ips.CL01 &&
          r.destination_address_prefix == output.lab.private_ips.HN01 &&
          r.destination_port_ranges == toset(["443", "5800", "5801", "5802", "5969", "5999"])
        ]) &&
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.name == "AllowCluster${dir}" && r.access == "Allow" && r.direction == dir &&
          r.source_address_prefixes == toset(values(local.hpc_nodes)) &&
          r.destination_address_prefixes == toset(values(local.hpc_nodes))
        ]) &&
        alltrue([for proto in ["Tcp", "Udp", "Icmp"] :
          anytrue([for r in azurerm_network_security_group.nodes.security_rule :
            r.name == "AllowAd${proto}${dir}" && r.access == "Allow" && r.direction == dir &&
            r.protocol == proto && r.source_address_prefixes == toset(values(local.ad_members)) &&
            r.destination_address_prefix == output.lab.private_ips.DC01
          ])
        ]) &&
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.direction == dir && r.access == "Deny" && r.priority == 4096 &&
          r.source_address_prefix == "*" && r.destination_address_prefix == "*"
        ])
      ]) &&
      alltrue([for r in azurerm_network_security_group.sql.security_rule :
        r.access == "Deny" || r.source_address_prefix == output.lab.private_ips.HN01
      ])
    )
    error_message = "Allow only domain traffic and the scoped job-client ports inside the VNet. SQL is head-only."
  }
}

run "client_v5" {
  command = apply
  variables {
    workgroup_ca   = true
    client_enabled = true
    client_vm_size = "Standard_D2s_v5"
  }
  assert {
    condition = (
      azurerm_windows_virtual_machine.node["CL01"].disk_controller_type == "SCSI" &&
      alltrue([for k, vm in azurerm_windows_virtual_machine.node :
        vm.size == (k == "CL01" ? "Standard_D2s_v5" : "Standard_D4s_v5")
      ])
    )
    error_message = "The v5 fallback changes only the client SKU and must use SCSI."
  }
}

run "reject_client_without_ca" {
  command = plan
  variables {
    client_enabled = true
  }
  expect_failures = [var.client_enabled]
}

run "reject_client_size" {
  command = plan
  variables {
    workgroup_ca   = true
    client_enabled = true
    client_vm_size = "Standard_D64s_v5"
  }
  expect_failures = [var.client_vm_size]
}
