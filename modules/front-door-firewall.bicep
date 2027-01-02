// Firewall (WAF policy) on a Front Door profile that stops scanners before they reach an origin.
//
// Published to `br/<registry alias>:front-door-firewall:<version>`.
//
// Resource-specific: one policy for a set of domains that need the same rules. A domain can be in one policy only. It uses
// custom rules, which the Standard SKU has too. A pattern looks at the path and never at the query, because a sign-in carries other
// addresses in its query. It matches with and without the scheme and host in front of the path, after decoding and in lower case.
// Front Door accepts at most 5 regular expressions in one policy, and all 5 are in use. Other addresses go in a rule with `texts`, which
// has no such limit: at most 10 lower-case texts per rule. Those look at the query too, so a text must be one that no real address holds.
// scripts/test-firewall-rules.py holds the addresses that must be stopped and those that must pass.
//
// Deploy it in the resource group of the profile.
targetScope = 'resourceGroup'

@description('Name of the existing Front Door profile.')
param profileName string

@description('Policy name, unique within the resource group: letters and digits only, starting with a letter.')
@minLength(1)
@maxLength(128)
param name string

@description('SKU of the profile. The policy must have the same one.')
@allowed([
  'Standard_AzureFrontDoor'
  'Premium_AzureFrontDoor'
])
param sku string = 'Standard_AzureFrontDoor'

@description('Resource ids of the endpoints and custom domains to protect. An endpoint stands for its own azurefd.net address only.')
@minLength(1)
param domainIds string[]

@description('Prevention blocks. Detection only writes what it would block to the log, which needs diagnostic settings on the profile.')
@allowed([
  'Prevention'
  'Detection'
])
param mode string = 'Prevention'

@description('Also block backups and configuration files, such as /backup.zip, /web.config, /config.json and /appsettings.json, source files such as /package.json, and consoles such as /graphql. Leave it off for a site that serves those itself: a Blazor WebAssembly app loads /appsettings.json.')
param blockConfigurationFiles bool = false

@description('Addresses to block on some hosts only, each as a whole path such as /auth.json. Everything below it, and the same path with a query, still passes.')
param blockedPaths {
  @description('Host names, lower case. They must belong to one of the domains above.')
  @maxLength(4)
  hosts: string[]

  @description('Paths, lower case, with the first slash.')
  paths: string[]
} = { hosts: [], paths: [] }

@description('Resource tags.')
param tags object = {}

// The start of every pattern: an optional scheme and host, and the first slash of the path.
var start = '^(?:https?://[^/]+)?/'
var anyFolder = '(?:[^?]*/)?'

var scannerRules = [
  {
    // /.env, /.git/config, /.aws/credentials. Sign-in, passkeys and app links need /.well-known/.
    name: 'BlockDotFiles'
    pattern: '${start}${anyFolder}\\.[^/?]'
    except: '${start}\\.well-known(?:[/?]|$)'
  }
  {
    // /index.php, /trace.axd, and WordPress without an extension: /wp-admin/, /wp-json/.
    name: 'BlockScripts'
    pattern: '${start}(?:[^?]*\\.(?:php[^a-z]|(?:php|aspx|asp|jsp|cgi|axd)(?:[~/?;]|$))|${anyFolder}wp-(?:admin|content|includes|json|login|config|cron|sitemap))'
  }
  {
    // Management pages of frameworks and servers that we do not run.
    name: 'BlockServerTools'
    texts: [
      '/actuator'
      '/telescope/'
      '/_ignition'
      '/server-status'
      '/v2/_catalog'
      '/@vite'
      '/login.action'
      '/debug/default'
      '/___proxy_subdomain'
      '/ecp/'
    ]
  }
]

var configurationRules = [
  {
    name: 'BlockBackups'
    pattern: '${start}[^?]*\\.(?:(?:sql|bak|zip|yml|yaml|ini|log|config|backup|tfstate)~?|(?:sql|tar)\\.gz)(?:\\?|$)'
  }
  {
    name: 'BlockConfigurationScripts'
    pattern: '${start}${anyFolder}(?:(?:env|runtime|firebase)-config|config|env|settings|secrets|(?:gcp-)?credentials|service-account|appsettings(?:\\.[a-z]+)?)\\.js(?:on)?(?:\\?|$)'
  }
  {
    // Only for services: a site with articles can have a page about GraphQL.
    name: 'BlockConsoles'
    texts: [
      '/console/'
      '/graphql'
      '/api/gql'
    ]
  }
  {
    name: 'BlockSourceFiles'
    texts: [
      '/package.json'
      '/package-lock.json'
      '/bun.lock'
      '/pipfile.lock'
      '/requirements.txt'
      '/go.sum'
      '/node_modules/'
      '/variables.tf'
      '.git/config'
      '/config/environments/'
    ]
  }
  {
    name: 'BlockSecretFiles'
    texts: [
      '/kubeconfig'
      '/privkey.pem'
      '/sftp-config.json'
      '/serviceaccountkey.json'
      '/firebase-adminsdk'
      '/terraform.tfvars'
    ]
  }
]

// One rule per path. Microsoft does not say whether the address holds the scheme, host and port, so each form is listed: at most 9 of the
// 10 texts that a condition accepts.
var pathRules = map(empty(blockedPaths.hosts) ? [] : blockedPaths.paths, (path, index) => {
  name: 'BlockPath${index + 1}'
  hosts: blockedPaths.hosts
  addresses: concat([path], flatten(map(blockedPaths.hosts, host => ['https://${host}${path}', 'https://${host}:443${path}'])))
})

var rules = concat(scannerRules, blockConfigurationFiles ? configurationRules : [], pathRules)

resource profile 'Microsoft.Cdn/profiles@2025-04-15' existing = {
  name: profileName
}

resource policy 'Microsoft.Network/FrontDoorWebApplicationFirewallPolicies@2025-03-01' = {
  name: name
  location: 'global'
  sku: {
    name: sku
  }
  tags: tags
  properties: {
    policySettings: {
      enabledState: 'Enabled'
      mode: mode
    }
    customRules: {
      rules: [
        for (rule, index) in rules: {
          name: rule.name
          priority: (index + 1) * 100
          enabledState: 'Enabled'
          ruleType: 'MatchRule'
          action: 'Block'
          matchConditions: concat(
            [
              {
                matchVariable: 'RequestUri'
                operator: contains(rule, 'addresses') ? 'Equal' : contains(rule, 'texts') ? 'Contains' : 'RegEx'
                negateCondition: false
                matchValue: rule.?addresses ?? rule.?texts ?? [rule.?pattern]
                transforms: ['UrlDecode', 'Lowercase']
              }
            ],
            !contains(rule, 'except')
              ? []
              : [
                  {
                    matchVariable: 'RequestUri'
                    operator: 'RegEx'
                    negateCondition: true
                    matchValue: [rule.?except]
                    transforms: ['UrlDecode', 'Lowercase']
                  }
                ],
            !contains(rule, 'hosts')
              ? []
              : [
                  {
                    matchVariable: 'RequestHeader'
                    selector: 'Host'
                    operator: 'Equal'
                    negateCondition: false
                    matchValue: rule.?hosts
                    transforms: ['Lowercase']
                  }
                ]
          )
        }
      ]
    }
  }
}

resource securityPolicy 'Microsoft.Cdn/profiles/securityPolicies@2025-04-15' = {
  parent: profile
  name: name
  properties: {
    parameters: {
      type: 'WebApplicationFirewall'
      wafPolicy: {
        id: policy.id
      }
      associations: [
        {
          domains: [
            for domainId in domainIds: {
              id: domainId
            }
          ]
          patternsToMatch: ['/*']
        }
      ]
    }
  }
}

output id string = policy.id
output securityPolicyId string = securityPolicy.id
