// Container App on an existing environment.
//
// Published to `br/<registry alias>:container-app:<version>`.
//
// The three probes and the explicit `traffic` entry are not optional detail: without `traffic` the
// platform decides where requests go, and a single-revision rollout should never be left to a
// default. Custom domains are bound by certificate *name* on the environment, so this module never
// claims ownership of a certificate that was validated outside the template.
targetScope = 'resourceGroup'

@description('Container app name.')
param name string

@description('Azure region. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Name of the existing Container Apps environment.')
param environmentName string

@description('Image repository including the registry, without the tag.')
param containerImage string

@description('Image tag.')
param imageTag string = 'latest'

@description('Container registry host that serves the image. Defaults to the host in containerImage.')
param registryServer string = split(containerImage, '/')[0]

@description('Registry credential: system-environment, system (app identity) or a secret reference name.')
param registryIdentity string = 'system-environment'

@description('Port the container listens on.')
param targetPort int = 8080

@description('CPU cores, e.g. 0.25, 0.5, 1.0.')
param cpu string = '0.5'

@description('Memory allocation, e.g. 0.5Gi, 1Gi, 2Gi.')
param memory string = '1Gi'

@description('Minimum replicas. 0 scales to zero between requests.')
param minReplicas int = 0

@description('Maximum replicas.')
param maxReplicas int = 1

@description('Concurrent requests per replica that triggers a scale-out.')
param concurrentRequests string = '10'

@description('Revision suffix. Empty lets the platform name the revision.')
param revisionSuffix string = ''

@description('Liveness probe path.')
param livenessPath string = '/health/live'

@description('Readiness probe path.')
param readinessPath string = '/health/ready'

@description('Startup probe path.')
param startupPath string = '/health/live'

@description('Percentage of traffic sent to the latest revision. Single-revision apps use 100.')
param trafficWeight int = 100

@description('Custom domains. `certificateName` is the managed certificate on the environment.')
param customDomains array = []

@description('Environment variables. Empty means the image carries its own configuration.')
param environmentVariables object = {}

@description('Managed identity type of the container app.')
@allowed([
  'None'
  'SystemAssigned'
])
param identityType string = 'SystemAssigned'

@description('Resource tags.')
param tags object = {}

var probes = [
  {
    type: 'Liveness'
    httpGet: {
      path: livenessPath
      port: targetPort
      scheme: 'HTTP'
    }
    initialDelaySeconds: 0
    periodSeconds: 10
    failureThreshold: 3
    successThreshold: 1
    timeoutSeconds: 3
  }
  {
    type: 'Readiness'
    httpGet: {
      path: readinessPath
      port: targetPort
      scheme: 'HTTP'
    }
    initialDelaySeconds: 0
    periodSeconds: 10
    failureThreshold: 3
    successThreshold: 1
    timeoutSeconds: 8
  }
  {
    // 5s interval with a 30-failure threshold gives the first start (image pull, prerender,
    // database warm-up) 150 seconds before the platform gives up on the revision.
    type: 'Startup'
    httpGet: {
      path: startupPath
      port: targetPort
      scheme: 'HTTP'
    }
    initialDelaySeconds: 5
    periodSeconds: 5
    failureThreshold: 30
    successThreshold: 1
    timeoutSeconds: 3
  }
]

var containerEnvironmentVariables = [
  for variable in items(environmentVariables): {
    name: variable.key
    value: string(variable.value)
  }
]

var boundDomains = [
  for domain in customDomains: {
    name: domain.name
    bindingType: 'SniEnabled'
    certificateId: resourceId(
      'Microsoft.App/managedEnvironments/managedCertificates',
      environmentName,
      domain.certificateName
    )
  }
]

resource environment 'Microsoft.App/managedEnvironments@2025-01-01' existing = {
  name: environmentName
}

resource app 'Microsoft.App/containerApps@2025-01-01' = {
  name: name
  location: location
  identity: {
    type: identityType
  }
  tags: tags
  properties: {
    managedEnvironmentId: environment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      maxInactiveRevisions: 100
      registries: [
        {
          server: registryServer
          identity: registryIdentity
        }
      ]
      ingress: {
        external: true
        targetPort: targetPort
        exposedPort: 0
        transport: 'auto'
        allowInsecure: false
        stickySessions: {
          affinity: 'none'
        }
        traffic: [
          {
            latestRevision: true
            weight: trafficWeight
          }
        ]
        customDomains: empty(customDomains) ? null : boundDomains
      }
    }
    template: {
      revisionSuffix: empty(revisionSuffix) ? null : revisionSuffix
      containers: [
        {
          name: name
          image: '${containerImage}:${imageTag}'
          resources: {
            cpu: json(cpu)
            memory: memory
          }
          env: empty(environmentVariables) ? null : containerEnvironmentVariables
          probes: probes
        }
      ]
      scale: {
        minReplicas: minReplicas
        maxReplicas: maxReplicas
        cooldownPeriod: 300
        pollingInterval: 30
        rules: [
          {
            name: 'http-scaler'
            http: {
              metadata: {
                concurrentRequests: concurrentRequests
              }
            }
          }
        ]
      }
    }
  }
}

output id string = app.id
output fqdn string = app.properties.configuration.ingress.fqdn
output latestRevisionName string = app.properties.latestRevisionName
