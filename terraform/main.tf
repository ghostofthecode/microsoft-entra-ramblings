terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.57.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.7.0"
    }
  }
}

provider "azurerm" {
  resource_provider_registrations = "none"
  resource_providers_to_register = [
    "Microsoft.ManagedIdentity",
    "Microsoft.Network",
    "Microsoft.Compute"
  ]

  features {}
}
provider "azuread" {
}

// MANAGED IDENTITY

resource "azurerm_resource_group" "example" {
  name     = "example"
  location = "West Europe"
}
resource "azurerm_user_assigned_identity" "example" {
  location            = azurerm_resource_group.example.location
  name                = "test-identity-for-permissions"
  resource_group_name = azurerm_resource_group.example.name
}
resource "azurerm_virtual_network" "example" {
  name                = "example-network"
  address_space       = ["10.0.0.0/16"]
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
}
resource "azurerm_subnet" "example" {
  name                 = "internal"
  resource_group_name  = azurerm_resource_group.example.name
  virtual_network_name = azurerm_virtual_network.example.name
  address_prefixes     = ["10.0.2.0/24"]
}
resource "azurerm_public_ip" "example" {
  name                = "public-access-ip"
  resource_group_name = azurerm_resource_group.example.name
  location            = azurerm_resource_group.example.location
  allocation_method   = "Static"
}
resource "azurerm_network_interface" "example" {
  name                = "example-nic"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.example.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.example.id
  }
}
resource "azurerm_network_security_group" "example" {
  name                = "allow-inbound"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name

  security_rule {
    name                       = "allow-ssh"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}
resource "azurerm_subnet_network_security_group_association" "example" {
  subnet_id                 = azurerm_subnet.example.id
  network_security_group_id = azurerm_network_security_group.example.id
}
resource "azurerm_linux_virtual_machine" "example" {
  name                = "example-machine"
  resource_group_name = azurerm_resource_group.example.name
  location            = azurerm_resource_group.example.location
  size                = "Standard_B2ts_v2"
  admin_username      = "adminuser"
  network_interface_ids = [
    azurerm_network_interface.example.id,
  ]
  admin_ssh_key {
    username   = "adminuser"
    public_key = file("${path.module}/id_rsa.pub")
  }
  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }
  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }
  identity {
    type         = "UserAssigned"
    identity_ids = [local.active_managed_identity.id]
  }
}


// APPLICATION REGISTRATION

// Application.ReadWrite.OwnedBy
resource "azuread_application_registration" "example" {
  display_name     = "test-app-permission"
  description      = "test app for permission check"
  sign_in_audience = "AzureADMyOrg"
  group_membership_claims = [
    "SecurityGroup"
  ]
}
resource "azuread_application_identifier_uri" "example" {
  application_id = azuread_application_registration.example.id
  identifier_uri = "api://${azuread_application_registration.example.client_id}"
}
resource "random_uuid" "example_administrator" {}
resource "azuread_application_app_role" "example_administer" {
  application_id = azuread_application_registration.example.id
  role_id        = random_uuid.example_administrator.id

  allowed_member_types = ["User", "Application"]
  description          = "Test Administrator Role"
  display_name         = "Administrator"
  value                = "admin"
}

// ENTRA GROUP

data "azuread_client_config" "current" {}
// Group.Create + GroupMember.Read.All
resource "azuread_group" "example" {
  display_name     = "group-for-permissions"
  owners           = [data.azuread_client_config.current.object_id]
  security_enabled = true
}
// User.Read.All
data "azuread_user" "example_member" {
  user_principal_name = "misha.nesterenko_gmail.com#EXT#@mishanesterenkogmail.onmicrosoft.com"
}
// allowed by group owner setting
resource "azuread_group_member" "example_members" {
  for_each = tomap({
    service_principal = data.azuread_client_config.current.object_id,
    managed_identity  = local.active_managed_identity.principal_id,
    user              = data.azuread_user.example_member.object_id,
  })
  group_object_id  = azuread_group.example.object_id
  member_object_id = each.value
}


// APP ROLE ASSIGNMENTS

// Application.ReadWrite.OwnedBy
resource "azuread_service_principal" "example" {
  client_id                    = azuread_application_registration.example.client_id
  app_role_assignment_required = false
  owners                       = [data.azuread_client_config.current.object_id]
}

resource "azuread_app_role_assignment" "permission_test_role_assignment" {
  for_each = tomap({
    group = azuread_group.example.object_id,
    # service_principal = data.azuread_client_config.current.object_id,
    # managed_identity  = local.active_managed_identity.principal_id
  })
  app_role_id         = azuread_service_principal.example.app_role_ids["admin"]
  principal_object_id = each.value
  resource_object_id  = azuread_service_principal.example.object_id
}

locals {
  active_managed_identity = azurerm_user_assigned_identity.example
}