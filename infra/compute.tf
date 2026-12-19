# Azure-only topology without AD, following the single-head Windows sample.
# https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-no-ad.bicep
resource "azurerm_network_interface" "node" {
  for_each = local.nodes

  name                = "nic-${local.lab_id}-${lower(each.key)}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags

  ip_configuration {
    name                          = "private"
    subnet_id                     = azurerm_subnet.nodes.id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value
  }
}

# https://learn.microsoft.com/azure/virtual-machines/trusted-launch
# https://registry.terraform.io/providers/hashicorp/azurerm/4.50.0/docs/resources/windows_virtual_machine
resource "azurerm_windows_virtual_machine" "node" {
  for_each = local.nodes

  name                  = "${local.lab_id}-${lower(each.key)}"
  computer_name         = each.key
  location              = azurerm_resource_group.lab.location
  resource_group_name   = azurerm_resource_group.lab.name
  size                  = var.vm_size
  network_interface_ids = [azurerm_network_interface.node[each.key].id]
  admin_username        = local.admin_user
  admin_password        = random_password.lab[each.key].result
  tags                  = merge(local.tags, { role = each.key == "HN01" ? "head" : "compute" })

  provision_vm_agent         = true
  allow_extension_operations = true
  secure_boot_enabled        = true
  vtpm_enabled               = true
  automatic_updates_enabled  = true

  # Only the head authenticates to Azure SQL. No subscription RBAC grant.
  dynamic "identity" {
    for_each = each.key == "HN01" ? [true] : []
    content {
      type = "SystemAssigned"
    }
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2025-datacenter-g2"
    version   = var.image_version
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  # Ensure the network policy and outbound path exist before booting Windows.
  depends_on = [
    azurerm_subnet_network_security_group_association.nodes,
    azurerm_subnet_nat_gateway_association.nodes,
    azurerm_nat_gateway_public_ip_association.egress
  ]
}
