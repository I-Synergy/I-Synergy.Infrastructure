// Container App job on an existing Container Apps environment.
//
// Published to `br:<registry alias>:container-app-job:<version>`.
//
// A job is a run-to-completion workload, not a service: it has no ingress and no probes. Manual and
// Schedule triggers are declared here; an Event trigger needs consumer/scale configuration that is
// specific to the event source, so it is deliberately left out rather than guessed.
//
// The job pulls its image with a system-assigned identity by default. If the registry requires
// credentials instead, pass a secret-bearing configuration from outside this module.
targetScope = 'resourceGroup'

@description('Job name, unique within the resource group.')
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

@description('Registry credential: system (job identity) or system-environment.')
param registryIdentity string = 'system'

@description('Trigger type: Manual or Schedule.')
@allowed([
  'Manual'
  'Schedule'
])
param triggerType string = 'Manual'

@description('Cron expression for a Schedule trigger, in UTC.')
param cronExpression string = '0 3 * * *'

@description('Number of parallel replicas per execution.')
param parallelism int = 1

@description('Successful replicas required before an execution completes.')
param replicaCompletionCount int = 1

@description('Maximum seconds a single replica may run.')
param replicaTimeout int = 1800

@description('Retries after a failed replica.')
param replicaRetryLimit int = 0

@description('CPU cores, e.g. 0.25, 0.5, 1.0.')
param cpu string = '0.25'

@description('Memory allocation, e.g. 0.5Gi, 1Gi, 2Gi.')
param memory string = '0.5Gi'

@description('Container entrypoint override. Empty uses the image entrypoint.')
param command array = []

@description('Arguments passed to the entrypoint.')
param args array = []

@description('Environment variables. Empty means the image carries its own configuration.')
param environmentVariables object = {}

@description('Resource tags.')
param tags object = {}

var containerEnvironmentVariables = [
  for variable in items(environmentVariables): {
    name: variable.key
    value: string(variable.value)
  }
]

resource environment 'Microsoft.App/managedEnvironments@2025-01-01' existing = {
  name: environmentName
}

resource job 'Microsoft.App/jobs@2025-01-01' = {
  name: name
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  tags: tags
  properties: {
    environmentId: environment.id
    configuration: {
      triggerType: triggerType
      replicaTimeout: replicaTimeout
      replicaRetryLimit: replicaRetryLimit
      registries: [
        {
          server: registryServer
          identity: registryIdentity
        }
      ]
      scheduleTriggerConfig: triggerType == 'Schedule'
        ? {
            cronExpression: cronExpression
            parallelism: parallelism
            replicaCompletionCount: replicaCompletionCount
          }
        : null
      manualTriggerConfig: triggerType == 'Manual'
        ? {
            parallelism: parallelism
            replicaCompletionCount: replicaCompletionCount
          }
        : null
    }
    template: {
      containers: [
        {
          name: name
          image: '${containerImage}:${imageTag}'
          command: empty(command) ? null : command
          args: empty(args) ? null : args
          resources: {
            cpu: json(cpu)
            memory: memory
          }
          env: empty(environmentVariables) ? null : containerEnvironmentVariables
        }
      ]
    }
  }
}

output id string = job.id
output name string = job.name
