// ONE ENTRY FILE.
//
// Deploy every resource this application needs with a single command, configured from a single
// settings file:
//
//   az deployment sub create -l westeurope -f infra/main.bicep -p infra/main.bicepparam
//   az deployment sub what-if -l westeurope -f infra/main.bicep -p infra/main.bicepparam
//
// Subscription scope is what lets one file reach resources in several resource groups (the app's
// own group, a shared plan group, the database group). Each module runs as a resource-group
// deployment nested inside this one, so `what-if` previews the whole graph in one pass.
//
// The `./modules/*` references below are the in-repo form, so this file always builds and can be
// converged here. To consume the library from another project, publish it
// (scripts/publish-modules.ps1) and reference the registry form instead:
//   module api 'br/<registry alias>:app-service-container:<version>' = { ... }
targetScope = 'subscription'

@description('Everything this application needs.')
param app appConfig

@description('Administrator password for a newly created SQL server. Ignored when the server already exists.')
@secure()
param administratorLoginPassword string = ''

@description('Log Analytics shared key. Only read when a Container Apps environment with logging is created.')
@secure()
param logAnalyticsSharedKey string = ''

type jobConfig = {
  @description('Job name, unique within the resource group.')
  name: string

  @description('Image repository including the registry, without the tag.')
  containerImage: string

  @description('Image tag.')
  imageTag: string

  @description('Trigger type: Manual or Schedule.')
  triggerType: 'Manual' | 'Schedule'

  @description('Cron expression for a Schedule trigger, in UTC.')
  cronExpression: string

  @description('Number of parallel replicas per execution.')
  parallelism: int

  @description('Successful replicas required before an execution completes.')
  replicaCompletionCount: int

  @description('CPU cores, e.g. 0.25.')
  cpu: string

  @description('Memory allocation, e.g. 0.5Gi.')
  memory: string

  @description('Container entrypoint override.')
  command: array

  @description('Arguments passed to the entrypoint.')
  args: array

  @description('Environment variables.')
  environmentVariables: object
}

type appConfig = {
  @description('Application name, used for naming and tagging.')
  name: string

  @description('Primary Azure region.')
  location: string

  @description('Resource group that holds the application resources.')
  resourceGroup: string

  @description('Resource tags applied to every resource that supports them.')
  tags: object

  plan: {
    @description('Create the App Service plan. False references an existing shared plan.')
    create: bool
    name: string
    resourceGroup: string
    sku: string
    tier: string
  }

  api: {
    deploy: bool
    name: string
    @description('Repository with registry, without the tag.')
    containerImage: string
    imageTag: string
    appCommandLine: string
    healthCheckPath: string
    acrUseManagedIdentityCreds: bool
    ipSecurityRestrictions: array
    @description('Application settings. Merged with the Application Insights connection string when insights are deployed.')
    appSettings: object
  }

  environment: {
    @description('Create the Container Apps environment. Keep false for a per-release deployment.')
    deploy: bool
    name: string
    @description('Log Analytics customer id. Empty disables log forwarding.')
    logAnalyticsCustomerId: string
  }

  web: {
    deploy: bool
    name: string
    containerImage: string
    imageTag: string
    minReplicas: int
    maxReplicas: int
    @description('As { name, certificateName } — certificateName is the managed certificate on the environment.')
    customDomains: array
    @description('Environment variables. Merged with the Application Insights connection string when insights are deployed.')
    environmentVariables: object
  }

  storage: {
    deploy: bool
    name: string
    sku: string
    @description('As { name, publicAccess }.')
    containers: array
  }

  database: {
    deploy: bool
    serverName: string
    @description('Resource group that holds the SQL server.')
    serverResourceGroup: string
    @description('Create the server. False manages only the database on an existing server.')
    createServer: bool
    administratorLogin: string
    name: string
    sku: string
    maxSizeBytes: int
  }

  insights: {
    @description('Create a workspace-based Application Insights component.')
    deploy: bool
    name: string
    @description('Existing connection string, used when deploy is false.')
    connectionString: string
    @description('Log Analytics workspace resource id. Required when deploy is true.')
    workspaceResourceId: string
    retentionInDays: int
    samplingPercentage: int
  }

  keyVault: {
    @description('Create a Key Vault for this application or environment.')
    deploy: bool
    name: string
    @description('standard or premium.')
    sku: 'standard' | 'premium'
    enableRbacAuthorization: bool
    @description('Enabled or Disabled.')
    publicNetworkAccess: 'Enabled' | 'Disabled'
  }

  jobs: {
    @description('Create the Container App jobs below.')
    deploy: bool
    items: jobConfig[]
  }

  frontDoor: {
    @description('Create the shared Front Door profile. False references an existing profile.')
    deployProfile: bool
    profileName: string
    @description('Resource group that holds the Front Door profile.')
    profileResourceGroup: string
    sku: 'Standard_AzureFrontDoor' | 'Premium_AzureFrontDoor'
    @description('Add an endpoint, origin group, origins and route for this application.')
    deployEndpoint: bool
    endpointName: string
    originGroupName: string
    @description('As { name, hostName, originHostHeader?, priority?, weight?, httpPort?, httpsPort? }.')
    origins: array
    @description('Ids of custom domains already validated on the profile.')
    customDomainIds: array
    patternsToMatch: array
    forwardingProtocol: 'MatchRequest' | 'HttpOnly' | 'HttpsOnly'
    httpsRedirect: 'Enabled' | 'Disabled'
    @description('Stop scanners on the endpoint and custom domains of this application. Leave it out where another policy protects them.')
    firewall: {
      deploy: bool
      policyName: string
      mode: 'Prevention' | 'Detection'
      @description('Also block backups and configuration files. Not for a site that serves /appsettings.json itself.')
      blockConfigurationFiles: bool
    }?
    @description('Empty chooses Enabled unless custom domains are bound.')
    linkToDefaultDomain: '' | 'Enabled' | 'Disabled'
  }
}

var insightsConnectionString = app.insights.deploy
  ? insights!.outputs.connectionString
  : app.insights.connectionString

var apiAppSettings = union(
  app.api.appSettings,
  empty(insightsConnectionString) ? {} : { APPLICATIONINSIGHTS_CONNECTION_STRING: insightsConnectionString }
)

var webEnvironmentVariables = union(
  app.web.environmentVariables,
  empty(insightsConnectionString) ? {} : { APPLICATIONINSIGHTS_CONNECTION_STRING: insightsConnectionString }
)

resource appResourceGroup 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: app.resourceGroup
  location: app.location
}

module plan './modules/app-service-plan.bicep' = if (app.plan.create) {
  name: 'plan'
  scope: resourceGroup(app.plan.resourceGroup)
  params: {
    name: app.plan.name
    location: app.location
    sku: app.plan.sku
    tier: app.plan.tier
    tags: app.tags
  }
}

module api './modules/app-service-container.bicep' = if (app.api.deploy) {
  name: 'api'
  scope: resourceGroup(app.resourceGroup)
  dependsOn: [
    appResourceGroup
  ]
  params: {
    name: app.api.name
    location: app.location
    planResourceGroup: app.plan.resourceGroup
    planName: app.plan.name
    containerImage: app.api.containerImage
    imageTag: app.api.imageTag
    appCommandLine: app.api.appCommandLine
    healthCheckPath: app.api.healthCheckPath
    acrUseManagedIdentityCreds: app.api.acrUseManagedIdentityCreds
    ipSecurityRestrictions: app.api.ipSecurityRestrictions
    appSettings: apiAppSettings
    tags: app.tags
  }
}

module environment './modules/container-app-environment.bicep' = if (app.environment.deploy) {
  name: 'environment'
  scope: resourceGroup(app.resourceGroup)
  dependsOn: [
    appResourceGroup
  ]
  params: {
    name: app.environment.name
    location: app.location
    logAnalyticsCustomerId: app.environment.logAnalyticsCustomerId
    logAnalyticsSharedKey: logAnalyticsSharedKey
    tags: app.tags
  }
}

module web './modules/container-app.bicep' = if (app.web.deploy) {
  name: 'web'
  scope: resourceGroup(app.resourceGroup)
  dependsOn: [
    appResourceGroup
  ]
  params: {
    name: app.web.name
    location: app.location
    environmentName: app.environment.name
    containerImage: app.web.containerImage
    imageTag: app.web.imageTag
    minReplicas: app.web.minReplicas
    maxReplicas: app.web.maxReplicas
    customDomains: app.web.customDomains
    environmentVariables: webEnvironmentVariables
    tags: app.tags
  }
}

module storage './modules/storage-account.bicep' = if (app.storage.deploy) {
  name: 'storage'
  scope: resourceGroup(app.resourceGroup)
  dependsOn: [
    appResourceGroup
  ]
  params: {
    name: app.storage.name
    location: app.location
    sku: app.storage.sku
    containers: app.storage.containers
    tags: app.tags
  }
}

// A new server owns its databases; an existing one only gets the database, so no administrator
// password is ever needed for a server this deployment did not create.
module sqlServer './modules/sql-server.bicep' = if (app.database.deploy && app.database.createServer) {
  name: 'sql-server'
  scope: resourceGroup(app.database.serverResourceGroup)
  params: {
    name: app.database.serverName
    location: app.location
    administratorLogin: app.database.administratorLogin
    administratorLoginPassword: administratorLoginPassword
    databases: [
      {
        name: app.database.name
        sku: app.database.sku
        maxSizeBytes: app.database.maxSizeBytes
        collation: 'SQL_Latin1_General_CP1_CI_AS'
      }
    ]
    tags: app.tags
  }
}

module sqlDatabase './modules/sql-database.bicep' = if (app.database.deploy && !app.database.createServer) {
  name: 'sql-database'
  scope: resourceGroup(app.database.serverResourceGroup)
  params: {
    name: app.database.name
    serverName: app.database.serverName
    location: app.location
    sku: app.database.sku
    maxSizeBytes: app.database.maxSizeBytes
    tags: app.tags
  }
}

// Application Insights is shared when deploy is false: the existing connection string is passed
// through to the apps and no component is created.
module insights './modules/application-insights.bicep' = if (app.insights.deploy) {
  name: 'insights'
  scope: resourceGroup(app.resourceGroup)
  dependsOn: [
    appResourceGroup
  ]
  params: {
    name: app.insights.name
    location: app.location
    workspaceResourceId: app.insights.workspaceResourceId
    retentionInDays: app.insights.retentionInDays
    samplingPercentage: app.insights.samplingPercentage
    tags: app.tags
  }
}

// Shared by every app that needs secrets; grant access with role assignments on the vault scope.
module keyVault './modules/key-vault.bicep' = if (app.keyVault.deploy) {
  name: 'key-vault'
  scope: resourceGroup(app.resourceGroup)
  dependsOn: [
    appResourceGroup
  ]
  params: {
    name: app.keyVault.name
    location: app.location
    sku: app.keyVault.sku
    enableRbacAuthorization: app.keyVault.enableRbacAuthorization
    publicNetworkAccess: app.keyVault.publicNetworkAccess
    tags: app.tags
  }
}

// One module instance per job: jobs are run-to-completion workloads on the shared environment.
module job './modules/container-app-job.bicep' = [
  for jobConfig in app.jobs.items: if (app.jobs.deploy) {
    name: take('job-${jobConfig.name}', 64)
    scope: resourceGroup(app.resourceGroup)
    dependsOn: [
      appResourceGroup
    ]
    params: {
      name: jobConfig.name
      location: app.location
      environmentName: app.environment.name
      containerImage: jobConfig.containerImage
      imageTag: jobConfig.imageTag
      triggerType: jobConfig.triggerType
      cronExpression: jobConfig.cronExpression
      parallelism: jobConfig.parallelism
      replicaCompletionCount: jobConfig.replicaCompletionCount
      cpu: jobConfig.cpu
      memory: jobConfig.memory
      command: jobConfig.command
      args: jobConfig.args
      environmentVariables: jobConfig.environmentVariables
      tags: app.tags
    }
  }
]

// Front Door: the profile is shared and carries the base fee; the endpoint belongs to this app.
module frontDoorProfile './modules/front-door-profile.bicep' = if (app.frontDoor.deployProfile) {
  name: 'front-door-profile'
  scope: resourceGroup(app.frontDoor.profileResourceGroup)
  params: {
    name: app.frontDoor.profileName
    sku: app.frontDoor.sku
    tags: app.tags
  }
}

module frontDoorEndpoint './modules/front-door-endpoint.bicep' = if (app.frontDoor.deployEndpoint) {
  name: 'front-door-endpoint'
  scope: resourceGroup(app.frontDoor.profileResourceGroup)
  dependsOn: app.frontDoor.deployProfile ? [frontDoorProfile] : []
  params: {
    profileName: app.frontDoor.profileName
    endpointName: app.frontDoor.endpointName
    originGroupName: app.frontDoor.originGroupName
    origins: app.frontDoor.origins
    customDomainIds: app.frontDoor.customDomainIds
    patternsToMatch: app.frontDoor.patternsToMatch
    forwardingProtocol: app.frontDoor.forwardingProtocol
    httpsRedirect: app.frontDoor.httpsRedirect
    linkToDefaultDomain: app.frontDoor.linkToDefaultDomain
    tags: app.tags
  }
}

module frontDoorFirewall './modules/front-door-firewall.bicep' = if (app.frontDoor.deployEndpoint && (app.frontDoor.?firewall.?deploy ?? false)) {
  name: 'front-door-firewall'
  scope: resourceGroup(app.frontDoor.profileResourceGroup)
  params: {
    profileName: app.frontDoor.profileName
    name: app.frontDoor.firewall!.policyName
    sku: app.frontDoor.sku
    domainIds: concat([frontDoorEndpoint!.outputs.id], app.frontDoor.customDomainIds)
    mode: app.frontDoor.firewall!.mode
    blockConfigurationFiles: app.frontDoor.firewall!.blockConfigurationFiles
    tags: app.tags
  }
}

output resourceGroup string = appResourceGroup.name
output apiSiteId string = app.api.deploy ? api!.outputs.id : ''
output webFqdn string = app.web.deploy ? web!.outputs.fqdn : ''
output storageAccountName string = app.storage.deploy ? storage!.outputs.name : ''
output databaseId string = app.database.deploy
  ? (app.database.createServer ? sqlServer!.outputs.id : sqlDatabase!.outputs.id)
  : ''
output insightsConnectionString string = insightsConnectionString
output keyVaultUri string = app.keyVault.deploy ? keyVault!.outputs.uri : ''
output jobIds array = [
  for (jobConfig, i) in app.jobs.items: app.jobs.deploy ? job[i]!.outputs.id : ''
]
output frontDoorHostName string = app.frontDoor.deployEndpoint ? frontDoorEndpoint!.outputs.hostName : ''
