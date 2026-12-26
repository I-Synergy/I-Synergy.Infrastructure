// Storage account with optional blob containers.
//
// Published to `br/<registry alias>:storage-account:<version>`.
//
// Secure-by-default: shared key access and public blob access are both off unless a caller asks
// for them, so a new project has to opt in to the weaker setting rather than inherit it.
targetScope = 'resourceGroup'

@description('Storage account name, 3-24 lowercase alphanumeric characters, globally unique.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('SKU, e.g. Standard_LRS, Standard_GRS, Standard_RAGRS, Premium_LRS.')
param sku string = 'Standard_LRS'

@description('Account kind.')
param kind string = 'StorageV2'

@description('Access tier: Hot, Cool or Cold.')
param accessTier string = 'Hot'

@description('Allow anonymous blob access. Off by default.')
param allowBlobPublicAccess bool = false

@description('Allow shared key (connection string) authentication. Off by default; prefer managed identity.')
param allowSharedKeyAccess bool = false

@description('Minimum inbound TLS version.')
param minimumTlsVersion string = 'TLS1_2'

@description('Add a second encryption layer. Can only be chosen when the account is created. For an existing account, pass what it has: Azure refuses a deployment that differs, also when one leaves the setting out and the other says false. Without a value it is left out.')
param requireInfrastructureEncryption bool?

@description('Blob containers to create, as { name, publicAccess }.')
param containers array = []

@description('Managed identity type of the storage account.')
@allowed([
  'None'
  'SystemAssigned'
])
param identityType string = 'SystemAssigned'

@description('Resource tags.')
param tags object = {}

resource storageAccount 'Microsoft.Storage/storageAccounts@2025-08-01' = {
  name: name
  location: location
  sku: {
    name: sku
  }
  kind: kind
  identity: {
    type: identityType
  }
  tags: tags
  properties: {
    accessTier: accessTier
    allowBlobPublicAccess: allowBlobPublicAccess
    allowSharedKeyAccess: allowSharedKeyAccess
    minimumTlsVersion: minimumTlsVersion
    encryption: {
      keySource: 'Microsoft.Storage'
      requireInfrastructureEncryption: requireInfrastructureEncryption
      services: {
        blob: {
          enabled: true
        }
        file: {
          enabled: true
        }
      }
    }
  }
}

// Full child path, so `blobServices/default` itself is never part of the deployment.
resource container 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-08-01' = [
  for blobContainer in containers: {
    name: '${name}/default/${blobContainer.name}'
    properties: {
      publicAccess: blobContainer.publicAccess
      defaultEncryptionScope: '$account-encryption-key'
      denyEncryptionScopeOverride: false
    }
  }
]

output id string = storageAccount.id
output name string = storageAccount.name
output primaryEndpoints object = storageAccount.properties.primaryEndpoints
