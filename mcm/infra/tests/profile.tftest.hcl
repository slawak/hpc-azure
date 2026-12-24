# Synthetic provider responses only. Never connect to ARM here.
mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = {
      location = "swedencentral"
      tags = {
        hpcLab    = "hpcmcm08-1234abcd"
        purpose   = "McmStandard24"
        hpcLease  = "1234abcd-1111-2222-3333-444444444444"
        hpcExpiry = "2208988800" # Jan 2040, future fixture
      }
    }
  }
}

mock_provider "random" {
  mock_resource "random_password" {
    defaults = { result = "MockOnly-0123456789-abcdefgh-XYZ" }
  }
}

# ARM fixture IDs are syntax-checked even when the providers are mocked.
override_resource {
  target = azurerm_virtual_network.lab
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test" }
}
override_resource {
  target = azurerm_subnet.nodes
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/hpc" }
}
override_resource {
  target = azurerm_network_security_group.nodes
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkSecurityGroups/nsg-nodes" }
}
override_resource {
  target = azurerm_public_ip.egress
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/publicIPAddresses/pip-test" }
}
override_resource {
  target = azurerm_nat_gateway.egress
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/natGateways/nat-test" }
}
override_resource {
  target = azurerm_managed_disk.directory
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Compute/disks/disk-test" }
}
override_resource {
  target = azurerm_windows_virtual_machine.node["DC01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Compute/virtualMachines/dc01" }
}
override_resource {
  target = azurerm_network_interface.node["HN01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-hn01" }
}
override_resource {
  target = azurerm_network_interface.node["DC01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-dc01" }
}
override_resource {
  target = azurerm_network_interface.node["CN01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cn01" }
}
override_resource {
  target = azurerm_network_interface.node["CN02"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cn02" }
}
override_resource {
  target = azurerm_network_interface.node["CA01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-ca01" }
}
override_resource {
  target = azurerm_network_interface.node["SQL01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-sql01" }
}
override_resource {
  target = azurerm_network_interface.node["CM01"]
  values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cm01" }
}

variables {
  subscription_id     = "11111111-2222-3333-4444-555555555555"
  resource_group_name = "rg-hpcmcm08-1234abcd"
}

run "standard24" {
  command = apply
  assert {
    condition = (
      output.lab.profile == "McmStandard24" && output.lab.location == "swedencentral" &&
      length(output.lab.vm_names) == 7 &&
      length(distinct(values(output.lab.private_ips))) == 7 &&
      length(random_password.lab) == 14 &&
      output.lab.sql_fqdn == "SQL01.hpc.test" &&
      output.lab.sql_private_ip == "10.77.0.7" &&
      alltrue([for k, v in azurerm_windows_virtual_machine.node : (
        v.size == (contains(["CA01", "DC01"], k) ? "Standard_D2s_v5" : contains(["SQL01", "CM01"], k) ? "Standard_D4s_v5" : "Standard_D4as_v7") &&
        v.os_disk[0].name == "os-${local.lab_id}-${lower(k)}" &&
        v.os_disk[0].disk_size_gb == (k == "CM01" ? 256 : 128) &&
        v.disk_controller_type == (contains(["HN01", "CN01", "CN02"], k) ? "NVMe" : "SCSI") &&
        v.secure_boot_enabled && v.vtpm_enabled && length(v.identity) == 0 &&
        v.source_image_reference[0].sku == "2025-datacenter-g2"
      )])
    )
    error_message = "Require all seven roles, 12 DSv5 + 12 Dasv7 vCPUs, two SQL instances and no VM identities."
  }
  assert {
    condition = (
      azurerm_virtual_machine_data_disk_attachment.directory.lun == 0 &&
      azurerm_virtual_machine_data_disk_attachment.directory.caching == "None" &&
      azurerm_virtual_machine_data_disk_attachment.directory.virtual_machine_id == azurerm_windows_virtual_machine.node["DC01"].id &&
      azurerm_managed_disk.directory.disk_size_gb == 32 &&
      azurerm_managed_disk.directory.network_access_policy == "DenyAll" &&
      !azurerm_managed_disk.directory.public_network_access_enabled &&
      length(azurerm_bastion_host.admin) == 0 &&
      !azurerm_subnet.nodes.default_outbound_access_enabled &&
      alltrue([for k, nic in azurerm_network_interface.node : (
        nic.ip_configuration[0].public_ip_address_id == null &&
        nic.ip_configuration[0].private_ip_address == local.nodes[k] &&
        nic.accelerated_networking_enabled &&
        (contains(["CA01", "DC01"], k) ? length(nic.dns_servers) == 0 : one(nic.dns_servers) == "10.77.0.4")
      )])
    )
    error_message = "Check SCSI-0, DNS, Bastion opt-in and private addressing."
  }
  assert {
    condition = (
      length(azurerm_network_security_group.nodes.security_rule) == 17 &&
      alltrue([for direction in ["Inbound", "Outbound"] : (
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.direction == direction && r.access == "Allow" && r.protocol == "Tcp" &&
          r.source_address_prefix == "10.77.0.10" && r.destination_address_prefix == "10.77.0.7" &&
          r.destination_port_range == "1433"
        ]) &&
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.direction == direction && r.access == "Allow" && r.protocol == "Tcp" &&
          toset(r.source_address_prefixes) == toset(["10.77.0.10", "10.77.0.11", "10.77.0.12", "10.77.0.7"]) &&
          r.destination_address_prefix == "10.77.0.6" &&
          toset(r.destination_port_ranges) == toset(["80", "443", "445", "10123"])
        ]) &&
        anytrue([for r in azurerm_network_security_group.nodes.security_rule :
          r.direction == direction && r.access == "Deny" && r.priority == 4096 &&
          r.source_address_prefix == "*" && r.destination_address_prefix == "*"
        ])
      )])
    )
    error_message = "Require paired NSG rules for HN-only SQL, MCM clients and explicit deny defaults."
  }
}

run "operator_bastion" {
  command = apply
  variables { enable_bastion = true }
  override_resource {
    target = azurerm_subnet.bastion[0]
    values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/AzureBastionSubnet" }
  }
  override_resource {
    target = azurerm_public_ip.bastion[0]
    values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/publicIPAddresses/pip-bastion" }
  }
  assert {
    condition = (
      azurerm_bastion_host.admin[0].sku == "Standard" &&
      azurerm_bastion_host.admin[0].tunneling_enabled &&
      azurerm_bastion_host.admin[0].file_copy_enabled &&
      anytrue([for r in azurerm_network_security_group.nodes.security_rule :
        r.access == "Allow" && r.direction == "Inbound" && r.protocol == "Tcp" &&
        r.destination_port_range == "3389" && r.source_address_prefix == "10.77.1.0/26" &&
        toset(r.destination_address_prefixes) == toset(["10.77.0.6", "10.77.0.7", "10.77.0.10", "10.77.0.11", "10.77.0.12"])
      ])
    )
    error_message = "Only Bastion may reach the five domain members via RDP."
  }
}

run "reject_other_group" {
  command = plan
  variables { resource_group_name = "rg-prod" }
  expect_failures = [var.resource_group_name]
}

run "reject_unmarked_group" {
  command = plan
  override_data {
    target = data.azurerm_resource_group.lab
    values = { tags = { purpose = "unrelated" } }
  }
  expect_failures = [data.azurerm_resource_group.lab]
}

run "reject_expired" {
  command = plan
  override_data {
    target = data.azurerm_resource_group.lab
    values = {
      tags = {
        hpcLab    = "hpcmcm08-1234abcd"
        purpose   = "McmStandard24"
        hpcLease  = "1234abcd-1111-2222-3333-444444444444"
        hpcExpiry = "1609459200"
      }
    }
  }
  expect_failures = [data.azurerm_resource_group.lab]
}

run "run10" {
  command = apply
  variables {
    run10         = true
    image_version = "26100.1234.250101"
  }
  override_data {
    target = data.azurerm_resource_group.lab
    values = {
      location = "swedencentral"
      tags = {
        hpcLab          = "hpcmcm08-1234abcd"
        purpose         = "McmStandard24"
        hpcLease        = "1234abcd-1111-2222-3333-444444444444"
        hpcCleanup      = "Agent"
        hpcImageVersion = "26100.1234.250101"
        hpcRun          = "10"
        hpcExpiry       = "2208988800"
      }
    }
  }
  override_resource {
    target = azurerm_network_interface.node["OPS01"]
    values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-ops01" }
  }
  override_resource {
    target = azurerm_network_interface.node["CL01"]
    values = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcmcm08-1234abcd/providers/Microsoft.Network/networkInterfaces/nic-cl01" }
  }
  assert {
    condition = (
      alltrue([for vm in azurerm_windows_virtual_machine.node : vm.source_image_reference[0].version == "26100.1234.250101"]) &&
      length(output.lab.vm_names) == 9 && length(random_password.lab) == 18 &&
      output.lab.private_ips.CL01 == "10.77.0.8" && output.lab.private_ips.OPS01 == "10.77.0.9" &&
      length(azurerm_network_interface.node["CA01"].dns_servers) == 0 &&
      local.roles.CA01 == "workgroup-ca" && !contains(local.members, local.nodes.CA01) &&
      alltrue([for r in azurerm_network_security_group.nodes.security_rule :
        !startswith(r.name, "AllowOperationsRpc") || r.destination_address_prefix == local.nodes.CM01
      ]) &&
      length(azurerm_network_security_group.nodes.security_rule) == 23 &&
      alltrue([for r in azurerm_network_security_group.nodes.security_rule :
        r.destination_port_range != "1433" || r.source_address_prefix == "10.77.0.10"
      ])
    )
    error_message = "Check the nine-node inventory, workgroup CA, SQL isolation and Run 10 rules."
  }
}

run "reject_run10_on_standard_lease" {
  command = plan
  variables { run10 = true }
  expect_failures = [data.azurerm_resource_group.lab]
}
