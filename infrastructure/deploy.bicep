/*
  ============================================================================
   Azure Bicep — Infrastructure as Code
   
   Purpose:  Deploy the complete Azure environment for the Job Market
             Data Warehouse in a single command.
             
   Resources:
     - Azure SQL Server (source, simulating PostgreSQL on Azure)
     - Azure Synapse Analytics Workspace + Dedicated SQL Pool
     - Azure Data Factory
     - Azure Key Vault (secrets management)
     - Azure Storage Account (backup + staging)
     
   Usage:
     az deployment group create \
       --resource-group rg-jobmarket-dev \
       --template-file deploy.bicep \
       --parameters environment=dev sqlAdminPassword=<secret>
       
   Author:   Bret Seabolt
   Created:  2026-03-18
  ============================================================================
*/

// ──────────────────────────────────────────────
//  Parameters
// ──────────────────────────────────────────────

@description('Environment name (dev, staging, prod)')
@allowed(['dev', 'staging', 'prod'])
param environment string = 'dev'

@description('Azure region for all resources')
param location string = resourceGroup().location

@description('SQL Server administrator login')
param sqlAdminLogin string = 'sqladmin'

@description('SQL Server administrator password')
@secure()
param sqlAdminPassword string

@description('Synapse DWU performance level')
@allowed(['DW100c', 'DW200c', 'DW500c', 'DW1000c'])
param synapseDWU string = 'DW100c'

// ──────────────────────────────────────────────
//  Variables
// ──────────────────────────────────────────────

var prefix = 'jobmarket'
var suffix = environment
var uniqueSuffix = uniqueString(resourceGroup().id)

var names = {
  sqlServer:      '${prefix}-sql-${suffix}'
  sqlDatabase:    '${prefix}-source-${suffix}'
  synapse:        '${prefix}-syn-${suffix}'
  synapsePool:    '${prefix}_dw'
  dataFactory:    'adf-${prefix}-${suffix}'
  keyVault:       'kv-${prefix}-${take(uniqueSuffix, 4)}'
  storageAccount: 'st${prefix}${take(uniqueSuffix, 6)}'
}

// ──────────────────────────────────────────────
//  Storage Account (backups + ADF staging)
// ──────────────────────────────────────────────

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-01-01' = {
  name: names.storageAccount
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    accessTier: 'Hot'
  }

  resource blobServices 'blobServices' = {
    name: 'default'

    resource backupContainer 'containers' = {
      name: 'sql-backups'
      properties: { publicAccess: 'None' }
    }

    resource stagingContainer 'containers' = {
      name: 'adf-staging'
      properties: { publicAccess: 'None' }
    }
  }
}

// ──────────────────────────────────────────────
//  Key Vault (secrets management)
// ──────────────────────────────────────────────

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: names.keyVault
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
  }
}

// Store SQL admin password in Key Vault
resource sqlPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'sql-admin-password'
  properties: {
    value: sqlAdminPassword
  }
}

// ──────────────────────────────────────────────
//  Azure SQL Server (source database)
// ──────────────────────────────────────────────

resource sqlServer 'Microsoft.Sql/servers@2023-05-01-preview' = {
  name: names.sqlServer
  location: location
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    version: '12.0'
    minimalTlsVersion: '1.2'
  }
}

resource sqlDatabase 'Microsoft.Sql/servers/databases@2023-05-01-preview' = {
  parent: sqlServer
  name: names.sqlDatabase
  location: location
  sku: {
    name: 'Basic'
    tier: 'Basic'
    capacity: 5
  }
  properties: {
    collation: 'SQL_Latin1_General_CP1_CI_AS'
    maxSizeBytes: 2147483648  // 2 GB
  }
}

// Allow Azure services to access SQL Server
resource sqlFirewall 'Microsoft.Sql/servers/firewallRules@2023-05-01-preview' = {
  parent: sqlServer
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

// ──────────────────────────────────────────────
//  Synapse Analytics Workspace + Dedicated Pool
// ──────────────────────────────────────────────

resource synapseWorkspace 'Microsoft.Synapse/workspaces@2021-06-01' = {
  name: names.synapse
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {
    defaultDataLakeStorage: {
      accountUrl: 'https://${storageAccount.name}.dfs.core.windows.net'
      filesystem: 'adf-staging'
    }
    sqlAdministratorLogin: sqlAdminLogin
    sqlAdministratorLoginPassword: sqlAdminPassword
  }
}

resource synapseDedicatedPool 'Microsoft.Synapse/workspaces/sqlPools@2021-06-01' = {
  parent: synapseWorkspace
  name: names.synapsePool
  location: location
  sku: { name: synapseDWU }
  properties: {
    collation: 'SQL_Latin1_General_CP1_CI_AS'
    createMode: 'Default'
  }
}

// Synapse firewall — allow Azure services
resource synapseFirewall 'Microsoft.Synapse/workspaces/firewallRules@2021-06-01' = {
  parent: synapseWorkspace
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

// ──────────────────────────────────────────────
//  Azure Data Factory
// ──────────────────────────────────────────────

resource dataFactory 'Microsoft.DataFactory/factories@2018-06-01' = {
  name: names.dataFactory
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {}
}

// ──────────────────────────────────────────────
//  Outputs
// ──────────────────────────────────────────────

output sqlServerFqdn string = sqlServer.properties.fullyQualifiedDomainName
output synapseFqdn string = '${synapseWorkspace.name}.sql.azuresynapse.net'
output dataFactoryName string = dataFactory.name
output keyVaultUri string = keyVault.properties.vaultUri
output storageAccountName string = storageAccount.name
