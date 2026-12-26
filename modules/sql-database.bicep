// One database on an existing SQL server.
//
// Published to `br:<registry alias>:sql-database:<version>`.
//
// The server is referenced, never declared, so this module needs no administrator password and
// cannot reset server-level settings. That is what makes it safe to deploy on every release.
//
// Deploy this module at the resource group that holds the server: Azure does not allow a child
// resource to be deployed into a scope other than the deployment's own.
targetScope = 'resourceGroup'

@description('Database name.')
param name string

@description('Name of the existing SQL server in this resource group.')
param serverName string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Service tier, e.g. Basic, S0, S1, GP_S_Gen5_2.')
param sku string = 'Basic'

@description('Collation.')
param collation string = 'SQL_Latin1_General_CP1_CI_AS'

@description('Maximum size in bytes. Defaults to 2 GiB.')
param maxSizeBytes int = 2147483648

@description('Resource id of a user-assigned identity for the database. Empty assigns none.')
param userAssignedIdentityId string = ''

@description('Resource tags.')
param tags object = {}

resource server 'Microsoft.Sql/servers@2025-01-01' existing = {
  name: serverName
}

resource database 'Microsoft.Sql/servers/databases@2025-01-01' = {
  parent: server
  name: name
  location: location
  sku: {
    name: sku
    tier: sku
  }
  identity: {
    type: empty(userAssignedIdentityId) ? 'None' : 'UserAssigned'
    userAssignedIdentities: empty(userAssignedIdentityId)
      ? null
      : {
          '${userAssignedIdentityId}': {}
        }
  }
  tags: tags
  properties: {
    collation: collation
    maxSizeBytes: maxSizeBytes
    zoneRedundant: false
    readScale: 'Disabled'
  }
}

output id string = database.id
output name string = database.name
