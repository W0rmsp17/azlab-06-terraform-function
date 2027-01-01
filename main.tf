resource "azurerm_resource_group" "rg" {
  name     = "azlab-05-terraform"
  location = "australiasoutheast"
}
resource "azurerm_virtual_network" "vnet" {
    name     = "azlab-05-vnet"
    location = azurerm_resource_group.rg.location
    resource_group_name = azurerm_resource_group.rg.name
    address_space = ["10.0.0.0/16"]
}
resource "azurerm_subnet" "func" {
    name = "azlab-05-snet-func"
    resource_group_name = azurerm_resource_group.rg.name
    virtual_network_name = azurerm_virtual_network.vnet.name
    address_prefixes = ["10.0.0.0/24"]
} 
resource "azurerm_subnet" "pe" {
    name = "azlab-05-snet-pe"
    resource_group_name = azurerm_resource_group.rg.name
    virtual_network_name = azurerm_virtual_network.vnet.name
    address_prefixes = ["10.0.1.0/27"]
} 
resource "azurerm_storage_account" "sa" {
    name = "azlab05storage"
    location = azurerm_resource_group.rg.location
    resource_group_name = azurerm_resource_group.rg.name
    account_tier = "Standard"
    account_replication_type = "LRS"
    public_network_access = "Disabled"
    shared_access_key_enabled = false
}

resource "azurerm_private_dns_zone" "dns" {
    name = "privatelink.blob.core.windows.net"
    resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "plink" {
    name = "azlab-05-vnet-link"
    # The link connects a DNS zone to a VNet, so it 
    # needs to know exactly which zone and which VNet. 
    #IDs are how Terraform names them precisely
    private_dns_zone_id = azurerm_private_dns_zone.dns.id
    virtual_network_id = azurerm_virtual_network.vnet.id
}

resource "azurerm_private_endpoint" "blob" {
    name = "azlab-05-pe-blob"
    location = azurerm_resource_group.rg.location
    resource_group_name = azurerm_resource_group.rg.name
    subnet_id = azurerm_subnet.pe.id 
    private_service_connection { 
        name = "azlab-05-blob-conn" 
        is_manual_connection = false
        private_connection_resource_id =  azurerm_storage_account.sa.id 
        subresource_names = ["blob"]
    }
    private_dns_zone_group {
        name = "default"
        private_dns_zone_ids = [azurerm_private_dns_zone.dns.id]
    }    
}
