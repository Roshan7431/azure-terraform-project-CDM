# 1. Create a Resource Group
resource "azurerm_resource_group" "rg" {
  name     = "CDM-project-rg"
  location = "Central india" 
}

# 2. Create a Virtual Network
resource "azurerm_virtual_network" "vnet" {
  name                = "octagos-project-vnet"
  address_space       = [var.base_address_space]
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
}

locals {
  function_address_space = cidrsubnet(var.base_address_space, 2, 0) # 10.0.0.0/24
  private_endpoint_address_space = cidrsubnet(var.base_address_space, 2, 1) # 10.0.2.0/24
}


# 3. Create a Subnet for the Azure Function
resource "azurerm_subnet" "function_subnet" {
  name                 = "function-subnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [local.function_address_space]
  service_endpoints    = ["Microsoft.Sql", "Microsoft.Storage"] # Required for VNet integration
}

# 4. Create a Subnet for the Private Endpoints
resource "azurerm_subnet" "private_endpoint_subnet" {
  name                 = "private-endpoint-subnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [local.private_endpoint_address_space]
  # Disable network policies for private endpoints
  private_endpoint_network_policies = "Disabled"

}

# Step 2: Security & Secrets Management 🛡️
# Let's create the Azure Key Vault to store our database password securely.
# We'll use the Azure Key Vault to store the password for our database.

# Get current user/service principal to grant Key Vault access
data "azurerm_client_config" "current" {
}

# Generate a random string for the Key Vault name
resource "random_string" "kv_suffix" {
  length = 6
  special = false
  upper = false
}

# 5. Create an Azure Key Vault
resource "azurerm_key_vault" "kv" {
  name                        = "KDM-project-kv-${random_string.kv_suffix.result}" # Must be globally unique
  location                    = azurerm_resource_group.rg.location
  resource_group_name         = azurerm_resource_group.rg.name
  tenant_id                   = data.azurerm_client_config.current.tenant_id
  sku_name                    = "standard"
  soft_delete_retention_days  = 7
  enable_rbac_authorization   = true # Use modern RBAC
}

# Note: You'll need to grant yourself permissions to this Key Vault
# via the Azure Portal initially to add secrets, or via Azure CLI.

# Step 3: Data Storage Layer 💾
# Now, let's create the Azure SQL Server, the database, and the storage account. We'll disable public access to make them secure.

resource "random_string" "random" {
  length = 6
  special = false
  upper = false
}

# 6. Create a Storage Account for raw data archiving
resource "azurerm_storage_account" "archive_storage" {
  name                     = "cdmprojectstorage${random_string.random.result}" # Must be globally unique
  resource_group_name      = azurerm_resource_group.rg.name
  location                 = azurerm_resource_group.rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  public_network_access_enabled = false # Secure by default!
}

# 7. Create an Azure SQL Server
resource "azurerm_mssql_server" "sql_server" {
  name                         = "cdm-project-sql-server" # Must be globally unique
  resource_group_name          = azurerm_resource_group.rg.name
  location                     = azurerm_resource_group.rg.location
  version                      = "12.0"
  administrator_login          = "sqladmin"
  administrator_login_password = "This-is-a-strong-password123!" # We'll move this to Key Vault later
  public_network_access_enabled = false # Secure by default!
}

# 8. Create the SQL Database
resource "azurerm_mssql_database" "sql_db" {
  name           = "DeviceDataDB"
  server_id      = azurerm_mssql_server.sql_server.id
  sku_name       = "S0" # Choose a basic SKU for cost-effectiveness
}

# Step 4: Ingestion & Processing Layer ⚙️
# Here comes the core logic: the Event Hub to receive data and the Azure Function to process it.


# 9. Create an Event Hub Namespace
resource "azurerm_eventhub_namespace" "eh_namespace" {
  name                = "octagos-project-eh-namespace-${random_string.random.result}" # Must be globally unique
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "Standard"
}

# 10. Create the Event Hub itself

resource "azurerm_eventhub" "eh" {
  name              = "cardiac-device-stream"
  namespace_id      = azurerm_eventhub_namespace.eh_namespace.id
  partition_count   = 2
  message_retention = 1
}
# 11. Create a Storage Account for the Function App
resource "azurerm_storage_account" "function_storage" {
  name                     = "functionstorage${random_string.random.result}" # Must be globally unique
  resource_group_name      = azurerm_resource_group.rg.name
  location                 = azurerm_resource_group.rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
}

# 12. Create a Service Plan for the Function App
resource "azurerm_service_plan" "plan" {
  name                = "cdm-project-plan"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  os_type             = "Linux"
  sku_name            = "P1v2" # Dynamic SKU for serverless consumption

}


# 13. Create the Linux Function App
resource "azurerm_linux_function_app" "function_app" {
  name                = "cdm-project-function-app-${random_string.random.result}" # Must be globally unique
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  storage_account_name = azurerm_storage_account.function_storage.name
  storage_account_access_key = azurerm_storage_account.function_storage.primary_access_key
  service_plan_id     = azurerm_service_plan.plan.id
  
  site_config {
    application_stack {
      python_version = "3.9"
    }
  }

  # Enable Managed Identity
  identity {
    type = "SystemAssigned"
  }
}

# Step 5: Secure Integration with Private Endpoints 🔗
# This is the advanced step that connects everything privately and securely.


# 14. Create a Private DNS Zone for the SQL Database
resource "azurerm_private_dns_zone" "dns_zone_sql" {
  name                = "my-database.net"
  resource_group_name = azurerm_resource_group.rg.name
}

# Link the DNS Zone to our VNet
resource "azurerm_private_dns_zone_virtual_network_link" "link_sql" {
  name                  = "${azurerm_private_dns_zone.dns_zone_sql.name}-link"
  resource_group_name   = azurerm_resource_group.rg.name
  private_dns_zone_name = azurerm_private_dns_zone.dns_zone_sql.name
  virtual_network_id    = azurerm_virtual_network.vnet.id
}

# 15. Create a Private Endpoint for the SQL Server
resource "azurerm_private_endpoint" "sql_pe" {
  name                = "sql-server-pe"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  subnet_id           = azurerm_subnet.private_endpoint_subnet.id

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.dns_zone_sql.id]
  }

  private_service_connection {
    name                           = "sql-psc"
    private_connection_resource_id = azurerm_mssql_server.sql_server.id
    is_manual_connection           = false
    subresource_names              = ["sqlServer"]
  }
}

# 16. Integrate the Function App with the VNet
resource "azurerm_app_service_virtual_network_swift_connection" "function_vnet_integration" {
  app_service_id = azurerm_linux_function_app.function_app.id
  subnet_id      = azurerm_subnet.function_subnet.id
  
}