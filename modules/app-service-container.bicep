// Linux container App Service on an existing plan.
//
// Published to `br/<registry alias>:app-service-container:<version>`.
//
// `appSettings` is optional and null-by-default on purpose: passing a map makes this template the
// owner of the whole collection, while leaving it empty leaves an existing site's settings alone.
targetScope = 'resourceGroup'

@description('Site name, unique across Azure.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Resource group of the App Service plan.')
param planResourceGroup string = resourceGroup().name

@description('Name of the App Service plan.')
param planName string

@description('Image repository including the registry, without the tag.')
param containerImage string

@description('Image tag.')
param imageTag string = 'latest'

@description('Container startup command. Empty leaves the image entrypoint in charge.')
param appCommandLine string = ''

@description('Platform health check path. Empty disables it.')
param healthCheckPath string = ''

@description('Keep the site warm instead of unloading it when idle.')
param alwaysOn bool = true

@description('Redirect all HTTP traffic to HTTPS.')
param httpsOnly bool = true

@description('FTP state: Disabled, FtpsOnly or AllAllowed.')
param ftpsState string = 'Disabled'

@description('Minimum inbound TLS version.')
param minimumTlsVersion string = '1.2'

@description('Enable HTTP/2.')
param http20Enabled bool = true

@description('Managed identity type: None, SystemAssigned or SystemAssigned, UserAssigned.')
param identityType string = 'SystemAssigned'

@description('Pull the image with the site managed identity instead of registry credentials.')
param acrUseManagedIdentityCreds bool = false

@description('Application settings. Empty leaves the existing collection untouched.')
param appSettings object = {}

@description('IP access restrictions, in priority order. Empty leaves the site open to all callers.')
param ipSecurityRestrictions array = []

@description('App Service authentication (authsettingsV2) properties. Empty leaves authentication untouched.')
param authSettings object = {}

@description('Resource tags.')
param tags object = {}

var appSettingsArray = [
  for setting in items(appSettings): {
    name: setting.key
    value: string(setting.value)
  }
]

resource plan 'Microsoft.Web/serverfarms@2025-03-01' existing = {
  name: planName
  scope: resourceGroup(planResourceGroup)
}

resource site 'Microsoft.Web/sites@2025-03-01' = {
  name: name
  location: location
  identity: {
    type: identityType
  }
  tags: tags
  properties: {
    serverFarmId: plan.id
    httpsOnly: httpsOnly
    siteConfig: {
      linuxFxVersion: 'DOCKER|${containerImage}:${imageTag}'
      appCommandLine: empty(appCommandLine) ? null : appCommandLine
      healthCheckPath: empty(healthCheckPath) ? null : healthCheckPath
      alwaysOn: alwaysOn
      ftpsState: ftpsState
      minTlsVersion: minimumTlsVersion
      http20Enabled: http20Enabled
      acrUseManagedIdentityCreds: acrUseManagedIdentityCreds
      appSettings: empty(appSettings) ? null : appSettingsArray
      ipSecurityRestrictions: empty(ipSecurityRestrictions) ? null : ipSecurityRestrictions
    }
  }
}

resource authentication 'Microsoft.Web/sites/config@2025-03-01' = if (!empty(authSettings)) {
  parent: site
  name: 'authsettingsV2'
  properties: authSettings
}

output id string = site.id
output defaultHostName string = site.properties.defaultHostName
output principalId string = site.identity.principalId
