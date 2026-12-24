# Broad inter-node access is confined to the three HPC addresses, excluding DC01.
# HPC Pack manages Windows Firewall rules. The NSG deliberately avoids copying
# the historical HPC port matrix. Do not peer this test network with production.
# https://learn.microsoft.com/powershell/high-performance-computing/understanding-firewall-configuration-for-hpc-networks?view=hpc19-ps
resource "azurerm_network_security_group" "nodes" {
  name                = "nsg-${local.lab_id}-nodes"
  location            = data.azurerm_resource_group.lab.location
  resource_group_name = data.azurerm_resource_group.lab.name
  tags                = local.tags

  dynamic "security_rule" {
    for_each = var.enable_bastion ? [true] : []
    content {
      name                         = "AllowMemberAdministration"
      priority                     = 100
      direction                    = "Inbound"
      access                       = "Allow"
      protocol                     = "Tcp"
      source_port_range            = "*"
      destination_port_range       = "3389"
      source_address_prefix        = azurerm_subnet.bastion[0].address_prefixes[0]
      destination_address_prefixes = local.members
    }
  }

  security_rule {
    name                       = "DenyRemoteDesktopAndWinRM"
    priority                   = 101
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_ranges    = ["3389", "5985", "5986"]
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                         = "AllowCluster${security_rule.value}"
      priority                     = 110
      direction                    = security_rule.value
      access                       = "Allow"
      protocol                     = "*"
      source_port_range            = "*"
      destination_port_range       = "*"
      source_address_prefixes      = values(local.hpc_nodes)
      destination_address_prefixes = values(local.hpc_nodes)
    }
  }

  # Client-to-DC flows must pass the same subnet NSG at both ends. Responses
  # are stateful. This single-DC lab requires no cross-DC replication rules.
  # https://learn.microsoft.com/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts
  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "AllowAdTcp${security_rule.value}"
      priority                   = 111
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_ranges    = ["53", "88", "135", "389", "445", "464", "3268", "49152-65535"]
      source_address_prefixes    = local.members
      destination_address_prefix = local.nodes.DC01
    }
  }

  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "AllowAdUdp${security_rule.value}"
      priority                   = 112
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Udp"
      source_port_range          = "*"
      destination_port_ranges    = ["53", "88", "123", "389", "464"]
      source_address_prefixes    = local.members
      destination_address_prefix = local.nodes.DC01
    }
  }

  # Windows LDAP and the redirector can check DC liveness via ICMP.
  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "AllowAdIcmp${security_rule.value}"
      priority                   = 113
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Icmp"
      source_port_range          = "*"
      destination_port_range     = "*"
      source_address_prefixes    = local.members
      destination_address_prefix = local.nodes.DC01
    }
  }

  # Only the workstation reaches the scheduler through the Run 09 ports.
  dynamic "security_rule" {
    for_each = var.run10 ? toset(["Inbound", "Outbound"]) : toset([])
    content {
      name                       = "AllowClientScheduler${security_rule.value}"
      priority                   = 114
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_ranges    = ["443", "5800", "5801", "5802", "5969", "5999"]
      source_address_prefix      = local.nodes.CL01
      destination_address_prefix = local.nodes.HN01
    }
  }

  # DCOM from the management station only. SMB to CM01 also carries the
  # authenticated command exchange. No RDP, WinRM or new SQL access.
  dynamic "security_rule" {
    for_each = var.run10 ? toset(["Inbound", "Outbound"]) : toset([])
    content {
      name                         = "AllowOperationsRpc${security_rule.value}"
      priority                     = 115
      direction                    = security_rule.value
      access                       = "Allow"
      protocol                     = "Tcp"
      source_port_range            = "*"
      destination_port_ranges      = ["135", "445", "49152-65535"]
      source_address_prefix        = local.nodes.OPS01
      destination_address_prefixes = [local.nodes.CM01, local.nodes.CA01]
    }
  }

  dynamic "security_rule" {
    for_each = var.run10 ? toset(["Inbound", "Outbound"]) : toset([])
    content {
      name                       = "AllowCrl${security_rule.value}"
      priority                   = 116
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "80"
      source_address_prefixes    = concat(local.clients, [local.nodes.CM01, local.nodes.DC01])
      destination_address_prefix = local.nodes.CA01
    }
  }

  # Client polling and file transfer only. No PXE, remote push or WSUS.
  # https://learn.microsoft.com/intune/configmgr/core/plan-design/hierarchy/ports
  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "AllowClientsToSite${security_rule.value}"
      priority                   = 120
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_ranges    = ["80", "443", "445", "10123"]
      source_address_prefixes    = local.clients
      destination_address_prefix = local.nodes.CM01
    }
  }

  # This is the only inbound path to SQL01. The SQL and guest scripts enforce TLS.
  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "AllowHeadToHpcSql${security_rule.value}"
      priority                   = 121
      direction                  = security_rule.value
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "1433"
      source_address_prefix      = local.nodes.HN01
      destination_address_prefix = local.nodes.SQL01
    }
  }

  # Includes Microsoft downloads, certificate status checks and agent traffic.
  # NSGs can filter hosts by IP, not by FQDN. Any public web origin is reachable.
  # https://learn.microsoft.com/azure/virtual-machines/windows/run-command
  security_rule {
    name                       = "AllowWebEgress"
    priority                   = 130
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["80", "443"]
    source_address_prefixes    = values(local.nodes)
    destination_address_prefix = "Internet"
  }

  # https://learn.microsoft.com/azure/virtual-network/service-tags-overview
  security_rule {
    # AzurePlatformLKM is valid for deny rules only. Keep activation scoped to
    # the Azure public-cloud KMS endpoints documented by Microsoft.
    # https://learn.microsoft.com/troubleshoot/azure/virtual-machines/windows/windows-vm-activation-error-0xc004f074
    name                         = "AllowActivation"
    priority                     = 140
    direction                    = "Outbound"
    access                       = "Allow"
    protocol                     = "Tcp"
    source_port_range            = "*"
    destination_port_range       = "1688"
    source_address_prefixes      = values(local.nodes)
    destination_address_prefixes = ["20.118.99.224", "40.83.235.53"]
  }

  # Azure's platform endpoints (agent, default DNS and IMDS) have separate
  # semantics. No VM has an assigned identity.
  # https://learn.microsoft.com/azure/virtual-network/what-is-ip-address-168-63-129-16
  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "DenyOther${security_rule.value}"
      priority                   = 4096
      direction                  = security_rule.value
      access                     = "Deny"
      protocol                   = "*"
      source_port_range          = "*"
      destination_port_range     = "*"
      source_address_prefix      = "*"
      destination_address_prefix = "*"
    }
  }
}

resource "azurerm_subnet_network_security_group_association" "nodes" {
  subnet_id                 = azurerm_subnet.nodes.id
  network_security_group_id = azurerm_network_security_group.nodes.id
}
