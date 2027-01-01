output "function_name" {
    value = azurerm_function_app_flex_consumption.func.name
}
output "function_hostname" {
    value = azurerm_function_app_flex_consumption.func.default_hostname
}
output "resource_group" {
    value = azurerm_resource_group.rg.name
}