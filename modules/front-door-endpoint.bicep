// Front Door endpoint, origin group, origins and route for one application.
//
// Published to `br/<registry alias>:front-door-endpoint:<version>`.
//
// Resource-specific: an endpoint is added to a shared profile. Applications can share one when each has its own
// route name and custom domains; the routes of the others are not declared here, so they stay. The
// route can bind custom domains that were validated outside the template (DNS validation and
// certificate issuance are not part of a deployment), so pass their resource ids in.
targetScope = 'resourceGroup'

@description('Name of the existing Front Door profile.')
param profileName string

@description('Endpoint name, unique within the profile.')
param endpointName string

@description('Origin group name. Defaults to the endpoint name plus a suffix.')
param originGroupName string = '${endpointName}-origin-group'

@description('Route name. Give each application its own when several share an endpoint. Defaults to the endpoint name.')
param routeName string = endpointName

@description('Origins as { name, hostName, originHostHeader?, priority?, weight?, httpPort?, httpsPort?, enforceCertificateNameCheck? }.')
param origins array

@description('Resource ids of custom domains that are already validated on the profile.')
param customDomainIds array = []

@description('Route patterns to match.')
param patternsToMatch array = [
  '/*'
]

@description('Forwarding protocol: MatchRequest, HttpOnly or HttpsOnly.')
@allowed([
  'MatchRequest'
  'HttpOnly'
  'HttpsOnly'
])
param forwardingProtocol string = 'MatchRequest'

@description('Redirect HTTP to HTTPS: Enabled or Disabled. The route accepts HTTP only to redirect it; Disabled means HTTPS only.')
@allowed([
  'Enabled'
  'Disabled'
])
param httpsRedirect string = 'Enabled'

@description('Link the endpoint default hostname to the route. Empty chooses Enabled unless custom domains are bound.')
@allowed([
  ''
  'Enabled'
  'Disabled'
])
param linkToDefaultDomain string = ''

@description('Endpoint and route state: Enabled or Disabled.')
@allowed([
  'Enabled'
  'Disabled'
])
param enabledState string = 'Enabled'

@description('Health probe path.')
param healthProbePath string = '/'

@description('Health probe protocol: Http or Https.')
@allowed([
  'Http'
  'Https'
])
param healthProbeProtocol string = 'Http'

@description('Health probe interval in seconds.')
param healthProbeIntervalInSeconds int = 240

@description('Load-balancing sample size.')
param sampleSize int = 4

@description('Successful samples required before an origin is considered healthy.')
param successfulSamplesRequired int = 3

@description('Additional latency allowed before an origin is deprioritised, in milliseconds.')
param additionalLatencyInMilliseconds int = 50

@description('Resource tags.')
param tags object = {}

var resolvedLinkToDefaultDomain = empty(linkToDefaultDomain)
  ? (empty(customDomainIds) ? 'Enabled' : 'Disabled')
  : linkToDefaultDomain

var routeCustomDomains = [
  for domainId in customDomainIds: {
    id: domainId
  }
]

resource profile 'Microsoft.Cdn/profiles@2025-04-15' existing = {
  name: profileName
}

resource endpoint 'Microsoft.Cdn/profiles/afdEndpoints@2025-04-15' = {
  parent: profile
  name: endpointName
  location: 'global'
  tags: tags
  properties: {
    enabledState: enabledState
  }
}

resource originGroup 'Microsoft.Cdn/profiles/originGroups@2025-04-15' = {
  parent: profile
  name: originGroupName
  properties: {
    loadBalancingSettings: {
      additionalLatencyInMilliseconds: additionalLatencyInMilliseconds
      sampleSize: sampleSize
      successfulSamplesRequired: successfulSamplesRequired
    }
    healthProbeSettings: {
      probeIntervalInSeconds: healthProbeIntervalInSeconds
      probePath: healthProbePath
      probeProtocol: healthProbeProtocol
      probeRequestType: 'HEAD'
    }
    sessionAffinityState: 'Disabled'
  }
}

resource origin 'Microsoft.Cdn/profiles/originGroups/origins@2025-04-15' = [
  for originConfig in origins: {
    parent: originGroup
    name: originConfig.name
    properties: {
      hostName: originConfig.hostName
      originHostHeader: empty(originConfig.?originHostHeader) ? originConfig.hostName : originConfig.originHostHeader
      priority: originConfig.?priority ?? 1
      weight: originConfig.?weight ?? 1000
      httpPort: originConfig.?httpPort ?? 80
      httpsPort: originConfig.?httpsPort ?? 443
      enabledState: 'Enabled'
      enforceCertificateNameCheck: originConfig.?enforceCertificateNameCheck ?? true
    }
  }
]

resource route 'Microsoft.Cdn/profiles/afdEndpoints/routes@2025-04-15' = {
  parent: endpoint
  name: routeName
  properties: {
    originGroup: {
      id: originGroup.id
    }
    supportedProtocols: httpsRedirect == 'Enabled' ? ['Http', 'Https'] : ['Https']
    patternsToMatch: patternsToMatch
    forwardingProtocol: forwardingProtocol
    linkToDefaultDomain: resolvedLinkToDefaultDomain
    httpsRedirect: httpsRedirect
    enabledState: enabledState
    customDomains: empty(customDomainIds) ? null : routeCustomDomains
  }
  // Azure refuses a route to an origin group that has no origin yet.
  dependsOn: [
    origin
  ]
}

output id string = endpoint.id
output hostName string = endpoint.properties.hostName
output originGroupId string = originGroup.id
output routeId string = route.id
