// Key Vault with RBAC, soft delete and purge protection.
//
// Published to `br:<registry alias>:key-vault:<version>`.
//
// Shared by default: one vault per environment/domain is easier to govern than one per app. RBAC
// authorization is on, so access is granted with role assignments on the vault's scope — this
// module intentionally creates no secrets and no access policies unless RBAC is disabled.
targetScope = 'resourceGroup'

@description('Vault name, 3-24 characters, globally unique.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('SKU: standard or premium. Premium adds HSM-protected keys.')
@allowed([
  'standard'
  'premium'
])
param sku string = 'standard'

@description('Use Azure RBAC for data-plane authorization. Disable only for access-policy based access.')
param enableRbacAuthorization bool = true

@description('Access policies, used only when RBAC authorization is disabled.')
param accessPolicies array = []

@description('Retain a deleted vault for this many days (7-90).')
param softDeleteRetentionInDays int = 90

@description('Keep a deleted vault recoverable and block permanent deletion. Cannot be turned off later.')
param enablePurgeProtection bool = true

@description('Public network access: Enabled or Disabled.')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string = 'Enabled'

@description('Default network action: Allow or Deny.')
@allowed([
  'Allow'
  'Deny'
])
param networkDefaultAction string = 'Allow'

@description('Network rules bypass: AzureServices or None.')
@allowed([
  'AzureServices'
  'None'
])
param networkBypass string = 'AzureServices'

@description('Allowed IP rules, as { value } with a CIDR or single address.')
param ipRules array = []

@description('Allowed virtual network subnet rules, as { id }.')
param virtualNetworkRules array = []

@description('Resource tags.')
param tags object = {}

resource vault 'Microsoft.KeyVault/vaults@2025-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: sku
    }
    enableRbacAuthorization: enableRbacAuthorization
    accessPolicies: enableRbacAuthorization ? null : accessPolicies
    enableSoftDelete: true
    softDeleteRetentionInDays: softDeleteRetentionInDays
    enablePurgeProtection: enablePurgeProtection
    publicNetworkAccess: publicNetworkAccess
    networkAcls: {
      bypass: networkBypass
      defaultAction: networkDefaultAction
      ipRules: ipRules
      virtualNetworkRules: virtualNetworkRules
    }
  }
}

output id string = vault.id
output name string = vault.name
output uri string = vault.properties.vaultUri
