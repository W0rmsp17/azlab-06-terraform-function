terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.0"
    }
  }
}
provider "azurerm" {
  features {}
  subscription_id = "fa0d80da-6dd0-4123-bf37-aed63abeb0ea"
}