moved {
  from = azurerm_storage_account.func
  to   = azurerm_storage_account.blob
}

data "azurerm_client_config" "me" {}

resource "azurerm_role_assignment" "me" {
    role_definition_name = "Storage Blob Data Contributor"
    scope = azurerm_storage_account.sa.id
    principal_id = data.azurerm_client_config.me.object_id
}

resource "azurerm_resource_group" "rg" {
  name     = "${var.prefix}-terraform"
  location = var.location
}
resource "azurerm_virtual_network" "vnet" {
    name     = "${var.prefix}-vnet"
    location = var.location
    resource_group_name = azurerm_resource_group.rg.name
    address_space = ["10.0.0.0/16"]
}
resource "azurerm_subnet" "func" {
    name = "${var.prefix}-snet-func"
    resource_group_name = azurerm_resource_group.rg.name
    virtual_network_name = azurerm_virtual_network.vnet.name
    address_prefixes = ["10.0.0.0/24"]
      delegation {
    name = "flex"

    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
} 
resource "azurerm_subnet" "pe" {
    name = "${var.prefix}-snet-pe"
    resource_group_name = azurerm_resource_group.rg.name
    virtual_network_name = azurerm_virtual_network.vnet.name
    address_prefixes = ["10.0.1.0/27"]
} 
resource "azurerm_storage_account" "sa" {
    name = "azlab06storage"
    location = var.location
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
    name = "${var.prefix}-vnet-link"
    # The link connects a DNS zone to a VNet, so it 
    # needs to know exactly which zone and which VNet. 
    #IDs are how Terraform names them precisely
    private_dns_zone_id = azurerm_private_dns_zone.dns.id
    virtual_network_id = azurerm_virtual_network.vnet.id
}

resource "azurerm_private_endpoint" "blob" {
    name = "${var.prefix}-pe-blob"
    location = var.location
    resource_group_name = azurerm_resource_group.rg.name
    subnet_id = azurerm_subnet.pe.id 
    private_service_connection { 
        name = "${var.prefix}-blob-conn" 
        is_manual_connection = false
        private_connection_resource_id =  azurerm_storage_account.sa.id 
        subresource_names = ["blob"]
    }
    private_dns_zone_group {
        name = "default"
        private_dns_zone_ids = [azurerm_private_dns_zone.dns.id]
    }    
}

resource "azurerm_user_assigned_identity" "func" {
    name = "${var.prefix}-func-uami"
    location = var.location
    resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_role_assignment" "delegator" {
    role_definition_name = "Storage Blob Delegator"
    scope = azurerm_storage_account.sa.id
    principal_id = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_role_assignment" "reader" {
    role_definition_name = "Storage Blob Data Reader"
    scope = azurerm_storage_account.sa.id
    principal_id = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_service_plan" "plan" {
    name = "${var.prefix}-plan"
    location = var.location
    resource_group_name = azurerm_resource_group.rg.name
    os_type = "Linux"
    sku_name = "FC1"
}

resource "azurerm_storage_account" "blob" {
    name = "azlab06funcstorage"
    location = var.location
    resource_group_name = azurerm_resource_group.rg.name
    account_tier = "Standard"
    account_replication_type = "LRS"
    public_network_access = "Enabled"
    shared_access_key_enabled = true
}

resource "azurerm_storage_container" "func" {
    name = "deploy"
    storage_account_id = azurerm_storage_account.blob.id
}

resource "azurerm_role_assignment" "deploy" {
    principal_id = azurerm_user_assigned_identity.func.principal_id
    scope = azurerm_storage_account.blob.id
    role_definition_name = "Storage Blob Data Owner"
}

resource "azurerm_function_app_flex_consumption" "func" {
  name                              = "${var.prefix}-func"
  location                          = var.location
  resource_group_name               = azurerm_resource_group.rg.name
  service_plan_id                   = azurerm_service_plan.plan.id
  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.blob.primary_blob_endpoint}${azurerm_storage_container.func.name}"
  storage_authentication_type       = "StorageAccountConnectionString"
  #storage_user_assigned_identity_id = azurerm_user_assigned_identity.func.id
  storage_access_key                = azurerm_storage_account.blob.primary_access_key
  runtime_name                      = "python"
  runtime_version                   = "3.14"
  virtual_network_subnet_id         = azurerm_subnet.func.id
  
  site_config {
  application_insights_connection_string = azurerm_application_insights.ai.connection_string
}
  app_settings = {
    FILES_ACCOUNT_URL = trimsuffix(azurerm_storage_account.sa.primary_blob_endpoint, "/")
    FILES_CONTAINER = "files"
    AZURE_CLIENT_ID = azurerm_user_assigned_identity.func.client_id
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.func.id]
  }
}

 resource azurerm_storage_container "sa" {
    name = "files"
    storage_account_id = azurerm_storage_account.sa.id
}

resource azurerm_log_analytics_workspace "log" {
    name = "${var.prefix}-log"
    location = var.location
    resource_group_name = azurerm_resource_group.rg.name
    sku = "PerGB2018"
    retention_in_days = 30
}

resource azurerm_application_insights "ai" {
    name                = "${var.prefix}-ai"
    location            = var.location
    resource_group_name = azurerm_resource_group.rg.name
    application_type = "web"
    workspace_id = azurerm_log_analytics_workspace.log.id
}