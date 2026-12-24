# Dedicated single DC for a disposable AD DS forest. Never peer this lab.
# https://learn.microsoft.com/azure/virtual-network/virtual-networks-name-resolution-for-vms-and-role-instances
resource "azurerm_network_interface" "node" {
  for_each = local.nodes

  name                = "nic-${local.lab_id}-${lower(each.key)}"
  location            = data.azurerm_resource_group.lab.location
  resource_group_name = data.azurerm_resource_group.lab.name
  tags                = local.tags

  # Start DC01 with the VNet default (Azure DNS). PowerShell sets the DC's
  # local DNS client and forwarder. Do not mix public DNS into domain members.
  dns_servers = (each.key == "DC01" || (!var.run10 && each.key == "CA01")) ? [] : [local.nodes.DC01]

  accelerated_networking_enabled = true

  ip_configuration {
    name                          = "private"
    subnet_id                     = azurerm_subnet.nodes.id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value
  }
}

# https://learn.microsoft.com/azure/virtual-machines/trusted-launch
# https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/windows_virtual_machine
resource "azurerm_windows_virtual_machine" "node" {
  for_each = local.nodes

  name                = "${local.lab_id}-${lower(each.key)}"
  computer_name       = each.key
  location            = data.azurerm_resource_group.lab.location
  resource_group_name = data.azurerm_resource_group.lab.name
  size                = local.sizes[each.key]
  # DC01 must retain the SCSI LUN 0 contract in src/guest/Forest.ps1.
  # https://learn.microsoft.com/azure/virtual-machines/sizes/lifecycle/sizes-v6-v7-modernization-plan
  disk_controller_type  = contains(keys(local.hpc_nodes), each.key) ? "NVMe" : "SCSI"
  network_interface_ids = [azurerm_network_interface.node[each.key].id]
  admin_username        = local.admin_user
  admin_password        = random_password.lab[each.key].result
  tags                  = merge(local.tags, { role = local.roles[each.key] })

  provision_vm_agent         = true
  allow_extension_operations = true
  secure_boot_enabled        = true
  vtpm_enabled               = true
  automatic_updates_enabled  = true

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2025-datacenter-g2"
    version   = var.image_version
  }

  os_disk {
    name                 = "os-${local.lab_id}-${lower(each.key)}"
    disk_size_gb         = each.key == "CM01" ? 256 : 128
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

# NTDS, logs and SYSVOL belong on persistent storage with host caching off.
# https://learn.microsoft.com/en-us/azure/architecture/example-scenario/identity/adds-extend-domain
resource "azurerm_managed_disk" "directory" {
  name                          = "disk-${local.lab_id}-adds"
  location                      = data.azurerm_resource_group.lab.location
  resource_group_name           = data.azurerm_resource_group.lab.name
  storage_account_type          = "StandardSSD_LRS"
  create_option                 = "Empty"
  disk_size_gb                  = 32
  network_access_policy         = "DenyAll"
  public_network_access_enabled = false
  tags                          = local.tags
}

resource "azurerm_virtual_machine_data_disk_attachment" "directory" {
  managed_disk_id    = azurerm_managed_disk.directory.id
  virtual_machine_id = azurerm_windows_virtual_machine.node["DC01"].id
  lun                = 0
  caching            = "None"
}
