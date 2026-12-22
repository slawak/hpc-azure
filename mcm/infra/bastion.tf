# Optional paid access via Azure portal. No public IP goes on a VM.
# https://learn.microsoft.com/azure/bastion/bastion-nsg
# https://learn.microsoft.com/azure/bastion/configuration-settings
resource "azurerm_subnet" "bastion" {
  count                = var.enable_bastion ? 1 : 0
  name                 = "AzureBastionSubnet"
  resource_group_name  = data.azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.lab.name
  address_prefixes     = ["10.77.1.0/26"]
}

resource "azurerm_public_ip" "bastion" {
  count               = var.enable_bastion ? 1 : 0
  name                = "pip-${local.lab_id}-bastion"
  location            = data.azurerm_resource_group.lab.location
  resource_group_name = data.azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_bastion_host" "admin" {
  count               = var.enable_bastion ? 1 : 0
  name                = "bas-${local.lab_id}"
  location            = data.azurerm_resource_group.lab.location
  resource_group_name = data.azurerm_resource_group.lab.name
  sku                 = "Standard"
  tunneling_enabled   = true
  file_copy_enabled   = true
  tags                = local.tags
  ip_configuration {
    name                 = "admin"
    subnet_id            = azurerm_subnet.bastion[0].id
    public_ip_address_id = azurerm_public_ip.bastion[0].id
  }
}
