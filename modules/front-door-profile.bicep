// Front Door profile, shared by every endpoint on it.
//
// Published to `br/<registry alias>:front-door-profile:<version>`.
//
// The profile carries the fixed monthly charge, so create one per environment and add endpoints
// (per application) to it. Endpoints themselves have no separate base fee.
targetScope = 'resourceGroup'

@description('Profile name, unique within the resource group.')
param name string

@description('SKU: Standard_AzureFrontDoor or Premium_AzureFrontDoor.')
@allowed([
  'Standard_AzureFrontDoor'
  'Premium_AzureFrontDoor'
])
param sku string = 'Standard_AzureFrontDoor'

@description('Managed identity type of the profile.')
@allowed([
  'None'
  'SystemAssigned'
])
param identityType string = 'SystemAssigned'

@description('Resource tags.')
param tags object = {}

resource profile 'Microsoft.Cdn/profiles@2025-04-15' = {
  name: name
  location: 'global'
  sku: {
    name: sku
  }
  identity: {
    type: identityType
  }
  tags: tags
}

output id string = profile.id
output name string = profile.name
