// App Service plan for a Linux container workload.
//
// Published to `br/<registry alias>:app-service-plan:<version>` by scripts/publish-modules.ps1.
// Deliberately small: a plan is region, SKU and kind, and every extra property here would become
// a default that an existing plan has to be reconciled against.
targetScope = 'resourceGroup'

@description('Plan name, unique within the resource group.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('SKU, e.g. P1v3, S1, B1.')
param sku string = 'P1v3'

@description('SKU tier matching the SKU, e.g. PremiumV3, Standard, Basic.')
param tier string = 'PremiumV3'

@description('Number of workers.')
param workerCount int = 1

@description('Resource tags.')
param tags object = {}

resource plan 'Microsoft.Web/serverfarms@2025-03-01' = {
  name: name
  location: location
  sku: {
    name: sku
    tier: tier
    capacity: workerCount
  }
  kind: 'linux'
  tags: tags
  properties: {
    // Linux plans must be reserved; without it the plan is created as Windows.
    reserved: true
  }
}

output id string = plan.id
output name string = plan.name
