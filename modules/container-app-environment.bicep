// Container Apps environment, optionally wired to a Log Analytics workspace.
//
// Published to `br/<registry alias>:container-app-environment:<version>`.
//
// Updating a managed environment is the operation most likely to disrupt every app running on it,
// so keep this module out of a per-release deployment path: deploy it when the environment itself
// has to change, not on every application release.
targetScope = 'resourceGroup'

@description('Environment name.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Log Analytics workspace customer id. Empty disables log forwarding.')
param logAnalyticsCustomerId string = ''

@description('Log Analytics workspace shared key. Never commit this value.')
@secure()
param logAnalyticsSharedKey string = ''

@description('Resource tags.')
param tags object = {}

resource environment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    appLogsConfiguration: empty(logAnalyticsCustomerId)
      ? null
      : {
          destination: 'log-analytics'
          logAnalyticsConfiguration: {
            customerId: logAnalyticsCustomerId
            sharedKey: logAnalyticsSharedKey
          }
        }
  }
}

output id string = environment.id
output staticIp string = environment.properties.staticIp
output defaultDomain string = environment.properties.defaultDomain
