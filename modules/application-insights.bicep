// Application Insights component, workspace-based.
//
// Published to `br:<registry alias>:application-insights:<version>`.
//
// Shared by default: one component can receive telemetry from many applications, so deploy it
// once per environment and pass its connection string to every app. The component itself carries
// no fixed charge; you pay for ingestion into the attached Log Analytics workspace.
targetScope = 'resourceGroup'

@description('Component name, unique within the resource group.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Log Analytics workspace resource id. Required for a workspace-based component.')
param workspaceResourceId string

@description('Application type reported to the portal.')
param applicationType string = 'web'

@description('Retention in days.')
param retentionInDays int = 90

@description('Sampling percentage applied by the SDK.')
param samplingPercentage int = 100

@description('Disable IP masking in telemetry.')
param disableIpMasking bool = false

@description('Public network access for ingestion: Enabled or Disabled.')
param publicNetworkAccessForIngestion string = 'Enabled'

@description('Public network access for query: Enabled or Disabled.')
param publicNetworkAccessForQuery string = 'Enabled'

@description('Resource tags.')
param tags object = {}

resource component 'Microsoft.Insights/components@2020-02-02' = {
  name: name
  location: location
  kind: applicationType
  tags: tags
  properties: {
    Application_Type: applicationType
    IngestionMode: 'LogAnalytics'
    WorkspaceResourceId: workspaceResourceId
    RetentionInDays: retentionInDays
    SamplingPercentage: samplingPercentage
    DisableIpMasking: disableIpMasking
    publicNetworkAccessForIngestion: publicNetworkAccessForIngestion
    publicNetworkAccessForQuery: publicNetworkAccessForQuery
  }
}

output id string = component.id
output name string = component.name
output appId string = component.properties.AppId
output instrumentationKey string = component.properties.InstrumentationKey
output connectionString string = component.properties.ConnectionString
