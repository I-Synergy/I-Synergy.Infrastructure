// Rights of one identity on resources in one resource group, for example of the identity that a deployment workflow signs in with.
//
// Published to `br/<registry alias>:role-assignments:<version>`.
//
// Deploy it by hand, as somebody who may assign roles, and never from the workflow that uses the identity: an identity that
// can assign roles can give itself any right. A project keeps one file with its rights, and calls this module once for each
// resource group. Give a role on the smallest scope that works.
targetScope = 'resourceGroup'

@description('Object id of the identity that gets the roles. For an app registration, that of its service principal.')
param principalId string

@description('Kind of identity. ServicePrincipal covers a managed identity and an app registration.')
@allowed([
  'ServicePrincipal'
  'Group'
  'User'
])
param principalType string = 'ServicePrincipal'

type roleAssignment = {
  @description('Where the role applies: this resource group, or one resource in it.')
  scope:
    | 'resourceGroup'
    | 'appServicePlan'
    | 'site'
    | 'containerAppJob'
    | 'containerRegistry'
    | 'storageAccount'
    | 'applicationInsights'
    | 'frontDoorEndpoint'

  @description('Name of the resource. Leave it out for resourceGroup. For frontDoorEndpoint: <profile>/<endpoint>.')
  name: string?

  @description('Id of the role definition: the GUID of a built-in role, or of a custom role in this subscription.')
  role: string
}

@description('The roles to assign. A role that the identity already has on that scope, assigned in another way, makes the deployment fail: remove that assignment first.')
param assignments roleAssignment[]

resource onResourceGroup 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for item in filter(assignments, item => item.scope == 'resourceGroup'): {
    name: guid(resourceGroup().id, principalId, item.role)
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var appServicePlanItems = filter(assignments, item => item.scope == 'appServicePlan')

resource appServicePlan 'Microsoft.Web/serverfarms@2025-03-01' existing = [
  for item in appServicePlanItems: {
    name: item.name!
  }
]

resource onAppServicePlan 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in appServicePlanItems: {
    name: guid(appServicePlan[index].id, principalId, item.role)
    scope: appServicePlan[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var siteItems = filter(assignments, item => item.scope == 'site')

resource site 'Microsoft.Web/sites@2025-03-01' existing = [
  for item in siteItems: {
    name: item.name!
  }
]

resource onSite 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in siteItems: {
    name: guid(site[index].id, principalId, item.role)
    scope: site[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var containerAppJobItems = filter(assignments, item => item.scope == 'containerAppJob')

resource containerAppJob 'Microsoft.App/jobs@2025-01-01' existing = [
  for item in containerAppJobItems: {
    name: item.name!
  }
]

resource onContainerAppJob 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in containerAppJobItems: {
    name: guid(containerAppJob[index].id, principalId, item.role)
    scope: containerAppJob[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var containerRegistryItems = filter(assignments, item => item.scope == 'containerRegistry')

resource containerRegistry 'Microsoft.ContainerRegistry/registries@2025-04-01' existing = [
  for item in containerRegistryItems: {
    name: item.name!
  }
]

resource onContainerRegistry 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in containerRegistryItems: {
    name: guid(containerRegistry[index].id, principalId, item.role)
    scope: containerRegistry[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var storageAccountItems = filter(assignments, item => item.scope == 'storageAccount')

resource storageAccount 'Microsoft.Storage/storageAccounts@2025-08-01' existing = [
  for item in storageAccountItems: {
    name: item.name!
  }
]

resource onStorageAccount 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in storageAccountItems: {
    name: guid(storageAccount[index].id, principalId, item.role)
    scope: storageAccount[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var applicationInsightsItems = filter(assignments, item => item.scope == 'applicationInsights')

resource applicationInsights 'Microsoft.Insights/components@2020-02-02' existing = [
  for item in applicationInsightsItems: {
    name: item.name!
  }
]

resource onApplicationInsights 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in applicationInsightsItems: {
    name: guid(applicationInsights[index].id, principalId, item.role)
    scope: applicationInsights[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]

var frontDoorEndpointItems = filter(assignments, item => item.scope == 'frontDoorEndpoint')

resource frontDoorEndpoint 'Microsoft.Cdn/profiles/afdEndpoints@2025-06-01' existing = [
  for item in frontDoorEndpointItems: {
    name: item.name!
  }
]

resource onFrontDoorEndpoint 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (item, index) in frontDoorEndpointItems: {
    name: guid(frontDoorEndpoint[index].id, principalId, item.role)
    scope: frontDoorEndpoint[index]
    properties: {
      principalId: principalId
      principalType: principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', item.role)
    }
  }
]
