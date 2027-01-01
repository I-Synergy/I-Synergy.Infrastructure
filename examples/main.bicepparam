// Placeholder settings file. Copy into a project as `main.bicepparam` and replace the values.
//
// In this repository the entry file is one level up; the publish script rewrites this to
// `using './main.bicep'` when it writes dist/main.bicepparam next to the generated entry file.
//
// Secrets never belong here: administratorLoginPassword and logAnalyticsSharedKey are supplied at
// deploy time with -p.
using '../main.bicep'

param app = {
  name: 'My Application'
  location: 'westeurope'
  resourceGroup: 'MyApplication'
  tags: {
    application: 'My Application'
    owner: 'my-organization'
  }

  plan: {
    // true creates a Linux plan in `resourceGroup`; false references a shared plan.
    create: false
    name: 'shared-plan'
    resourceGroup: 'Shared'
    sku: 'P1v3'
    tier: 'PremiumV3'
  }

  api: {
    deploy: true
    name: 'myapplication-service-api'
    containerImage: 'myregistry.azurecr.io/myapplication-service-api'
    imageTag: 'latest'
    appCommandLine: ''
    healthCheckPath: '/health/ready'
    acrUseManagedIdentityCreds: true
    // Empty leaves the site open. Provide rules to restrict it to Front Door, a VNet or an IP range.
    ipSecurityRestrictions: []
    // Merged with APPLICATIONINSIGHTS_CONNECTION_STRING when insights are deployed.
    appSettings: {}
  }

  environment: {
    // Keep false for a per-release deployment: updating an environment restarts every app on it.
    deploy: false
    name: 'MyApplication'
    logAnalyticsCustomerId: ''
  }

  web: {
    deploy: true
    name: 'myapplication-app-web'
    containerImage: 'myregistry.azurecr.io/myapplication-app-web'
    imageTag: 'latest'
    minReplicas: 0
    maxReplicas: 1
    // As { name, certificateName } - the certificate must already exist on the environment.
    customDomains: []
    // Merged with APPLICATIONINSIGHTS_CONNECTION_STRING when insights are deployed.
    environmentVariables: {}
  }

  storage: {
    deploy: true
    name: 'myapplicationstorage'
    sku: 'Standard_LRS'
    containers: [
      {
        name: 'documents'
        publicAccess: 'None'
      }
    ]
  }

  database: {
    deploy: true
    serverName: 'myapplication'
    serverResourceGroup: 'Database'
    // true creates the server (administratorLoginPassword required at deploy time);
    // false manages only the database on an existing server.
    createServer: false
    administratorLogin: 'unused-for-an-existing-server'
    name: 'myapplication-db'
    sku: 'Basic'
    maxSizeBytes: 2147483648
  }

  insights: {
    // Shared by default: set deploy false and provide an existing connection string instead.
    deploy: true
    name: 'myapplication-insights'
    connectionString: ''
    // Attach to the shared Log Analytics workspace. Required when deploy is true.
    workspaceResourceId: '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/Shared/providers/Microsoft.OperationalInsights/workspaces/shared-log-analytics'
    retentionInDays: 90
    samplingPercentage: 100
  }

  keyVault: {
    // Shared vault for this environment. Grant access with role assignments on the vault scope.
    deploy: false
    name: 'myapplication-kv'
    sku: 'standard'
    enableRbacAuthorization: true
    publicNetworkAccess: 'Enabled'
  }

  jobs: {
    deploy: false
    items: [
      {
        name: 'myapplication-jobs-cleanup'
        containerImage: 'myregistry.azurecr.io/myapplication-jobs-cleanup'
        imageTag: 'latest'
        // Manual or Schedule. Event triggers need their own scale configuration.
        triggerType: 'Schedule'
        cronExpression: '0 3 * * *'
        parallelism: 1
        replicaCompletionCount: 1
        cpu: '0.25'
        memory: '0.5Gi'
        command: []
        args: []
        environmentVariables: {}
      }
    ]
  }

  frontDoor: {
    // The profile is shared and carries the base fee; add an endpoint per application.
    deployProfile: false
    profileName: 'shared-front-door'
    profileResourceGroup: 'Shared'
    sku: 'Standard_AzureFrontDoor'
    deployEndpoint: false
    endpointName: 'myapplication-service-api'
    originGroupName: 'myapplication-service-api-origin-group'
    origins: [
      {
        name: 'Default'
        hostName: 'myapplication-service-api.azurewebsites.net'
      }
    ]
    customDomainIds: []
    patternsToMatch: [
      '/*'
    ]
    forwardingProtocol: 'MatchRequest'
    httpsRedirect: 'Enabled'
    linkToDefaultDomain: ''
    firewall: {
      deploy: true
      policyName: 'myapplicationserviceapi'
      mode: 'Prevention'
      blockConfigurationFiles: true // False for a site that serves /appsettings.json itself, such as Blazor WebAssembly.
    }
  }
}
