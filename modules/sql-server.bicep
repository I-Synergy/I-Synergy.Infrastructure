// SQL server with optional databases.
//
// Published to `br:<registry alias>:sql-server:<version>`.
//
// For projects that own their server. When the server already exists and only a database has to be
// managed, use `sql-database` instead: it never asks for the administrator password.
targetScope = 'resourceGroup'

@description('SQL server name, unique across Azure.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Administrator login.')
param administratorLogin string

@description('Administrator password. Never commit this value.')
@secure()
param administratorLoginPassword string

@description('Minimum inbound TLS version.')
param minimumTlsVersion string = '1.2'

@description('Public network access: Enabled or Disabled.')
param publicNetworkAccess string = 'Enabled'

@description('Databases to create on the server.')
param databases array = []

@description('Firewall rules as { name, startIpAddress, endIpAddress }.')
param firewallRules array = []

@description('Managed identity type of the server.')
@allowed([
  'None'
  'SystemAssigned'
])
param identityType string = 'SystemAssigned'

@description('Resource id of a user-assigned identity for each database. Empty assigns none.')
param databaseUserAssignedIdentityId string = ''

@description('Resource tags.')
param tags object = {}

resource server 'Microsoft.Sql/servers@2025-01-01' = {
  name: name
  location: location
  identity: {
    type: identityType
  }
  tags: tags
  properties: {
    administratorLogin: administratorLogin
    administratorLoginPassword: administratorLoginPassword
    minimalTlsVersion: minimumTlsVersion
    publicNetworkAccess: publicNetworkAccess
    version: '12.0'
  }
}

resource database 'Microsoft.Sql/servers/databases@2025-01-01' = [
  for databaseConfig in databases: {
    parent: server
    name: databaseConfig.name
    location: location
    sku: {
      name: databaseConfig.sku
      tier: databaseConfig.sku
    }
    identity: {
      type: empty(databaseUserAssignedIdentityId) ? 'None' : 'UserAssigned'
      userAssignedIdentities: empty(databaseUserAssignedIdentityId)
        ? null
        : {
            '${databaseUserAssignedIdentityId}': {}
          }
    }
    tags: tags
    properties: {
      collation: databaseConfig.collation
      maxSizeBytes: databaseConfig.maxSizeBytes
      zoneRedundant: false
      readScale: 'Disabled'
    }
  }
]

resource firewall 'Microsoft.Sql/servers/firewallRules@2025-01-01' = [
  for rule in firewallRules: {
    parent: server
    name: rule.name
    properties: {
      startIpAddress: rule.startIpAddress
      endIpAddress: rule.endIpAddress
    }
  }
]

output id string = server.id
output fullyQualifiedDomainName string = server.properties.fullyQualifiedDomainName
output databaseIds array = [for (databaseConfig, i) in databases: database[i].id]
