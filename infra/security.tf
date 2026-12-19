# The lab trusts only these three private VM addresses for inter-node traffic.
# HPC Pack manages Windows Firewall rules. The NSG deliberately avoids copying
# the historical HPC port matrix. Do not peer this test network with production.
# https://learn.microsoft.com/powershell/high-performance-computing/understanding-firewall-configuration-for-hpc-networks?view=hpc19-ps
resource "azurerm_network_security_group" "nodes" {
  name                = "nsg-${local.lab_id}-nodes"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags

  security_rule {
    name                       = "DenyRemoteDesktopAndWinRM"
    priority                   = 100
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
      source_address_prefixes      = values(local.nodes)
      destination_address_prefixes = values(local.nodes)
    }
  }

  security_rule {
    name                       = "AllowHeadToPrivateSql"
    priority                   = 120
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "1433"
    source_address_prefix      = local.nodes.HN01
    destination_address_prefix = local.sql_private_ip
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
    name                       = "AllowActivation"
    priority                   = 140
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "1688"
    source_address_prefixes    = values(local.nodes)
    destination_address_prefix = "AzurePlatformLKM"
  }

  # Azure's platform endpoints (agent, default DNS and IMDS) have separate
  # semantics. Only the head has an assigned identity.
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

# Enforce the source restriction at the private endpoint as well as the VMs.
# https://learn.microsoft.com/azure/private-link/disable-private-endpoint-network-policy
resource "azurerm_network_security_group" "sql" {
  name                = "nsg-${local.lab_id}-sql"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags

  security_rule {
    name                       = "AllowHeadOnly"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "1433"
    source_address_prefix      = local.nodes.HN01
    destination_address_prefix = local.sql_private_ip
  }

  security_rule {
    name                       = "DenyOtherInbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "sql" {
  subnet_id                 = azurerm_subnet.sql.id
  network_security_group_id = azurerm_network_security_group.sql.id
}
