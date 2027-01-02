# I-Synergy.Infrastructure

Shared Azure infrastructure as code: a versioned Bicep module library, published to GitHub Container
Registry and consumed by any project, without a sign-in. Next to it, shared GitHub workflows that publish
an app in one standard way. Everything that differs per organization or project is a parameter.

A new project writes **one settings file** and gets an App Service, a database, a container app,
storage and the environment wiring — from modules that are reviewed once, pinned by version, and
identical across projects.

## Layout

```
bicepconfig.json            registry aliases (br:public) and linter rules
main.bicep                  generic subscription-scope entry template
modules/                    the library - one concern per file
  app-service-plan.bicep
  app-service-container.bicep
  container-app-environment.bicep
  container-app.bicep
  container-app-job.bicep
  application-insights.bicep
  key-vault.bicep
  front-door-profile.bicep
  front-door-endpoint.bicep
  front-door-firewall.bicep
  sql-server.bicep
  sql-database.bicep
  storage-account.bicep
examples/main.bicepparam    placeholder settings file to copy into a project
scripts/publish-modules.ps1 build, publish, generate the registry-referencing entry file
scripts/Test-Consumer.ps1   restore and build the published modules as a project would
scripts/Set-VersionVariables.ps1 date-based version
scripts/New-GitTag.ps1      create and push the release tag
scripts/test-firewall-rules.py which addresses the firewall rules stop, and which must pass
scripts/google-play-upload.py upload to Google Play, used by the shared Android workflows
.github/workflows/ci.yml      build-only validation on every pull request and on main
.github/workflows/release.yml date-based publish and tag on main
.github/workflows/publish-android.yml shared: build an Android app and put it on a test track
.github/workflows/release-android.yml shared: send a tested Android app to production
```

## Modules

Shared modules describe a resource one environment owns once. Resource-specific modules describe a
per-application resource and reference the shared ones by name.

| Module | Ownership | Creates |
|---|---|---|
| `app-service-plan` | shared (optional) | Linux App Service plan; `create: false` references an existing one |
| `app-service-container` | resource-specific | Linux container site on a plan |
| `container-app-environment` | shared | Container Apps environment, optionally with Log Analytics |
| `container-app` | resource-specific | Container App with probes, traffic and scaling |
| `container-app-job` | resource-specific | Run-to-completion job with Manual or Schedule trigger |
| `application-insights` | shared | Workspace-based Application Insights component |
| `key-vault` | shared | Vault with RBAC, soft delete, purge protection and network rules |
| `front-door-profile` | shared | Front Door profile, which carries the base fee |
| `front-door-endpoint` | resource-specific | Endpoint, origin group, origins and route on a profile |
| `front-door-firewall` | resource-specific | Firewall policy that stops scanners on a set of domains of a profile |
| `storage-account` | resource-specific | Storage account and blob containers |
| `sql-server` | shared (optional) | SQL server and its databases |
| `sql-database` | resource-specific | Database on an existing SQL server |
| `role-assignments` | resource-specific | Roles of one identity on a resource group and on resources in it |

### Rights of a deployment identity

The rights that a workflow needs in Azure are code too. A project keeps them in one file, `infra/deploy-access.bicep`, and calls
`role-assignments` once for each resource group:

```bicep
param principalId string

var storageBlobDataContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

module access 'br/shared:role-assignments:<version>' = {
  name: 'deploy-access'
  params: {
    principalId: principalId
    assignments: [
      { scope: 'storageAccount', name: 'mywebfiles', role: storageBlobDataContributor }
    ]
  }
}
```

- **An owner deploys this file by hand**, once and after each change. The workflow never does: an identity that may assign roles
  can give itself any right.
- Choose the smallest scope that works, and a resource group only when a release creates resources in it.
- A role that was assigned by hand before makes the deployment fail with `RoleAssignmentExists`; remove that assignment first.
- Taking a role out of the file does not take it away in Azure; remove the assignment there too.

### Stopping scanners in Front Door

`front-door-firewall` blocks addresses that only scanners ask for, before they reach the service. It uses custom rules, so the
Standard SKU is enough.

| Rule | Blocks | When |
|---|---|---|
| `BlockDotFiles` | `/.env`, `/.git/config` and every other name that starts with a dot, except `/.well-known/` | always |
| `BlockScripts` | `.php`, `.aspx`, `.asp`, `.jsp`, `.cgi`, `.axd`, and WordPress: `/wp-admin`, `/wp-content`, `/wp-json` and the like | always |
| `BlockServerTools` | `/actuator`, `/telescope/`, `/server-status` and other management pages | always |
| `BlockBackups` | `.sql`, `.bak`, `.zip`, `.yml`, `.yaml`, `.ini`, `.log`, `.config`, `.backup`, `.tfstate` | `blockConfigurationFiles` |
| `BlockConfigurationScripts` | `/config.json`, `/env.js`, `/appsettings.json` and the like | `blockConfigurationFiles` |
| `BlockConsoles` | `/console/`, `/graphql`, `/api/gql` | `blockConfigurationFiles` |
| `BlockSourceFiles` | `/package.json`, `/node_modules/`, `/requirements.txt`, `/www.git/config` and the like | `blockConfigurationFiles` |
| `BlockSecretFiles` | `/kubeconfig`, `/privkey.pem`, `/terraform.tfvars` and the like | `blockConfigurationFiles` |
| `BlockPath1`, … | The whole paths that you list, on the hosts that you list, such as `/auth.json` | `blockedPaths` |

- Front Door accepts at most 5 regular expressions in one policy, and these rules use all 5. Other addresses go in a rule
  with `texts`, which also looks at the query.
- Use `blockedPaths` for an address that another site may serve, such as `/sitemap.xml`. `/auth` blocks neither `/auth/login` nor `/auth?x=1`.
- **Leave `blockConfigurationFiles` off** for a site that serves such files itself. A Blazor WebAssembly app loads `/appsettings.json`.
- Pass the endpoint and each custom domain: a rule only counts for the addresses in `domainIds`. A domain can be in one policy only.
- It does not help when the service can be reached without Front Door. Limit the origin to the service tag
  `AzureFrontDoor.Backend` and the id of your profile in the header `X-Azure-FDID`.
- Add an example to `scripts/test-firewall-rules.py` with every change to a rule. CI runs it.

Identity and authentication settings:

| Module | Parameter | Default | Effect |
|---|---|---|---|
| `app-service-container` | `identityType` | `SystemAssigned` | Managed identity of the site |
| `app-service-container` | `authSettings` | empty | Configures App Service authentication (`authsettingsV2`) |
| `container-app`, `front-door-profile`, `sql-server`, `storage-account` | `identityType` | `SystemAssigned` | Managed identity of the resource; `None` removes it |
| `sql-database` | `userAssignedIdentityId` | empty | User-assigned identity of the database |
| `sql-server` | `databaseUserAssignedIdentityId` | empty | User-assigned identity of each database |

Check these before upgrading an existing deployment:

- Identity values are applied as written. An identity that was assigned outside this template is
  replaced by the parameter value.
- `storage-account` declares Microsoft-managed encryption. An account that was switched to a
  customer-managed key outside this template is reset to Microsoft-managed keys on redeploy.
- `requireInfrastructureEncryption` cannot be changed after the storage account is created, and Azure also refuses a
  deployment that leaves it out where the account has `false`, or the other way round. What-if does not show that. Look it up
  with `az storage account show --query encryption.requireInfrastructureEncryption` and pass the parameter only when that
  prints a value.

`.sonarcloud.properties` limits SonarQube Cloud to the module library; `.ai/` is not analysed.

The entry template merges an Application Insights connection string into the App Service
`appSettings` and the Container App `environmentVariables` when `insights.deploy` is true, and
passes through an existing connection string when it is false.

## Releasing and versioning

Releases are automated by `.github/workflows/release.yml` on every push to `main` that changes a module, a shared
workflow or a script of a shared workflow. A change to anything else makes no new version. The modules and the
workflows share one version.

**Date-based versioning:** `yyyy.1MMdd.1HHmm` in UTC, computed by
`scripts/Set-VersionVariables.ps1` (for example `2026.11115.11913`). The leading `1` keeps every
segment non-zero and sortable. The same value is the registry version of every module and the git
tag:

```
release 2026.11115.11913  ->  bicep/<module>:2026.11115.11913  ->  tag v2026.11115.11913
```

A release:

1. computes the version and fails if `v<version>` already exists;
2. builds every module, then publishes to `ghcr.io/<owner>/bicep` with `-SkipExisting` — a rerun after a
   partial publish resumes instead of rewriting an immutable version;
3. rewrites `dist/main.bicep`, then restores and builds it from a scratch directory to prove a
   consumer can resolve the published modules;
4. does the same for an Azure container registry, if the repository variable `BICEP_REGISTRY` names one;
5. creates and pushes the annotated `v<version>` tag only after that verification passes, and publishes
   the GitHub release of that version with the pull requests since the previous one.

Publishing to GitHub needs no setup. A package gets the visibility of this repository when it is first
published.

Publishing to Azure is optional. It logs in with OIDC federation, so no client secret is stored or
rotated. It needs the repository secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_SUBSCRIPTION_ID`, and the app
registration needs a federated credential for this repository and the `production` environment,
with **AcrPush** on the registry only. The repository variable `BICEP_REGISTRY` holds the name of the
registry, without the domain.

Third-party actions are pinned to a full commit SHA (Dependabot keeps the pins current), and
permissions are granted per job, not per workflow.

Two permissions/pins are load-bearing:

- The release job needs `contents: write` to push the tag. Tag protection rules must allow the
  `github-actions` actor, otherwise a run publishes a version it cannot tag.
- The Bicep CLI is pinned to **0.49.2** in both workflows. A different Bicep build pruned existing
  registry tags when publishing a new version, which would break consumers pinned to older
  versions.

Manual publish remains available for a hotfix or a backfill:

```powershell
pwsh -File scripts/publish-modules.ps1 -Registry ghcr.io/myorg/bicep -Version 2026.11115.11913 # build + publish + dist/
pwsh -File scripts/publish-modules.ps1 -Registry myregistry.azurecr.io/bicep -Version 2026.11115.11913
pwsh -File scripts/publish-modules.ps1 -Version 2026.11115.11913 -SkipPublish # build only
```

- For a registry that is not in Azure, sign in first with `docker login`, or set `DOCKER_REGISTRY`,
  `DOCKER_USERNAME` and `DOCKER_PASSWORD`.
- Target: `br:<registry>/<path>/<module>:<version>`.
- Every module is built before anything is published, so a broken module never reaches the registry.
- `dist/` is generated and gitignored: `main.bicep` with the `./modules/...` references rewritten
  to the versioned alias form, the `bicepconfig.json` that holds the alias, and the example settings file.

**Version policy:** a published version is immutable. Consumers pin an exact version — there is no
floating `latest` for infrastructure. Every module is published under a date version.

## Consuming

A project needs three things: the registry alias, a settings file, and a deploy step.

```json
// bicepconfig.json in the consuming repository
"experimentalFeaturesEnabled": { "ociEnabled": true },
"moduleAliases": {
  "br": {
    "shared": { "registry": "ghcr.io", "modulePath": "i-synergy/bicep" }
  }
}
```

```bicep
module api 'br/shared:app-service-container:2026.11115.11857' = { ... }
```

The alias is the only place that names the registry. To take the modules from another one, change those
two values: for example `myregistry.azurecr.io` and `bicep`. The templates stay as they are.

`ociEnabled` is needed for any registry outside Azure. Bicep still marks it as experimental, so pin the
Bicep version. It needs version 0.45.6 or later, and an Azure registry works without it.

Or copy the generated `dist/main.bicep` and `dist/bicepconfig.json` as the project's entry file and
configuration, and `dist/main.bicepparam` as its settings file (its `using` line already points at `./main.bicep`), then:

```bash
az deployment sub what-if -l westeurope -f infra/main.bicep -p infra/main.bicepparam
az deployment sub create   -l westeurope -f infra/main.bicep -p infra/main.bicepparam
```

An organization that wants the modules in its own registry publishes them there with
`scripts/publish-modules.ps1`. An Azure registry needs an authenticated Azure CLI for `az bicep restore`,
also for builds and `what-if`.

## Publishing apps

The shared workflows hold the steps that are the same for every app. A project keeps one short workflow that says
when to publish, sets the version and passes its own values. Each app store works in two stages: a test track first,
and later the same build to production.

| Target | Test track | Production |
|---|---|---|
| Android | `publish-android.yml`: builds, signs and uploads to the internal track of Google Play | `release-android.yml` |
| iOS, macOS | `publish-apple.yml`: builds, signs and uploads to TestFlight. Called once for each platform | `release-apple.yml` |

```yaml
jobs:
  android:
    uses: I-Synergy/I-Synergy.Infrastructure/.github/workflows/publish-android.yml@<commit> # v<version>
    with:
      project: src/MyApp/MyApp.csproj
      package-name: com.example.app
      version: 2026.11225.11412
      version-code: 62345678
      upload: true
      metadata: store/android
      key-alias: ${{ vars.GooglePlayKeyAlias }}
    secrets:
      keystore: ${{ secrets.GooglePlayKeystoreBase64 }}
      keystore-password: ${{ secrets.GooglePlayKeystorePassword }}
      key-password: ${{ secrets.GooglePlayKeyPassword }}
      service-account: ${{ secrets.GooglePlayServiceAccountKey }}

  ios:
    uses: I-Synergy/I-Synergy.Infrastructure/.github/workflows/publish-apple.yml@<commit> # v<version>
    with:
      platform: ios # or maccatalyst, which also needs the two installer-certificate secrets
      project: src/MyApp/MyApp.csproj
      version: 2026.11225.11412
      build-number: 62345678
      upload: true
      apple-id: ${{ vars.AppleId }}
    secrets:
      distribution-certificate: ${{ secrets.AppleDistributionCertBase64 }}
      distribution-certificate-password: ${{ secrets.AppleDistributionCertPassword }}
      provisioning-profile: ${{ secrets.AppleiOSProvisioningProfileBase64 }}
      app-password: ${{ secrets.AppleIdAppPassword }}
```

- **Pin a commit**, with the version behind it as a comment. The workflow gets the signing key, so a project must choose
  itself when it takes a new version. Dependabot proposes updates.
- **Pass secrets by name.** `secrets: inherit` works only inside one organization and passes more than is needed.
- Without `upload` the package only stays with the run for seven days. Without the signing secrets the build is an unsigned
  test.
- `metadata` holds a folder for each language, such as `en-US`, with `title.txt`, `short_description.txt`,
  `full_description.txt` and `release_notes.txt` for Google Play. For the App Store these are `name.txt`, `subtitle.txt`,
  `description.txt`, `keywords.txt`, `support_url.txt`, `promotional_text.txt` and `release_notes.txt`. `release-notes` names
  one file for all languages instead of the last one. Only the release workflows change the store page.
- **Apple:** the names of the certificates and the profile are read from the files. The build looks for the Xcode that the
  .NET SDK needs and stops when the Mac does not have it. `runner` can name a self-hosted Mac.
- The project needs a `global.json`, because the build takes its .NET SDK from there.
- An upload that has started always finishes. A newer build stops an older one with the same goal on the same branch, through
  the concurrency group `publish-build-<android, ios or maccatalyst>-<Test or Build only>-<ref>`.

### Releases on GitHub

Everything that is published gets a GitHub release, in the same form in every repository: one tag and one release per version.
`github-release.yml` makes a pre-release when a version reaches a test track, and turns the same one into the full release once
the version goes live. The notes name the targets and list the merged pull requests.

```yaml
  release:
    needs: [android, ios]
    if: ${{ !cancelled() && inputs.upload && github.ref == 'refs/heads/main' }}
    permissions:
      contents: write
    uses: I-Synergy/I-Synergy.Infrastructure/.github/workflows/github-release.yml@<commit> # v<version>
    with:
      stage: test # or live
      version: 2026.11225.11412
      results: ${{ toJSON(needs) }}
      targets: |
        android: Google Play internal track
        ios: TestFlight (iOS)
```

Only targets whose job succeeded are named; when none did, there is no release. A run that publishes another target of the same
version adds it to the same release. Pass `commit` when the version was built from another commit than the one of the run.

## Conventions

- **Never hard-code a secret.** Passwords and workspace keys are `@secure()` parameters supplied at
  deploy time. Settings files hold names, SKUs and flags only.
- **Shared resources are opt-in.** Shared modules create their resource only when the deployment
  asks (`plan.create`, `environment.deploy`, `frontDoor.deployProfile`, `insights.deploy`,
  `keyVault.deploy`); per-application modules reference them and never recreate them. The container
  registry is always referenced, never created.
- **Shared vs resource-specific is explicit.** Shared modules (`app-service-plan`,
  `container-app-environment`, `application-insights`, `key-vault`, `front-door-profile`) are
  deployed once per environment; resource-specific modules (`app-service-container`, `container-app`,
  `container-app-job`, `front-door-endpoint`, `front-door-firewall`, `storage-account`, `sql-database`) are added per app.
- **Container App jobs support Manual and Schedule triggers.** An Event trigger needs consumer and
  scale configuration that belongs to the event source, so it is not guessed by the module.
- **Optional collections stay null by default.** `appSettings`, `ipSecurityRestrictions` and
  `environmentVariables` are left unset unless a caller passes them, so an existing resource is not
  silently reset by a deployment that only meant to change an image tag.
- **`sql-database` must be deployed at the server's resource group.** Azure does not allow a child
  resource to be deployed into a scope other than the deployment's own (BCP165).
- **The Container Apps environment is opt-in.** Updating a managed environment restarts every app
  on it; keep it out of the per-release path.
- **Do not codify a SQL server you do not own.** `sql-database` references an existing server and
  therefore never needs the administrator password.

## Validating a change

```bash
for f in main.bicep modules/*.bicep; do az bicep build --file "$f" --stdout > /dev/null || echo "FAIL $f"; done
az bicep build-params --file examples/main.bicepparam --stdout > /dev/null
```

`scripts/publish-modules.ps1 -SkipPublish` does the same across the whole library.

`.github/workflows/ci.yml` runs those checks on every pull request and on `main`:

- `az bicep build` over `main.bicep` and every `modules/*.bicep`
- `az bicep build-params` over `examples/main.bicepparam`
- `scripts/publish-modules.ps1 -Version 0.0.0 -SkipPublish` as an end-to-end dry run
- `actionlint` over the workflows and a check of the scripts they use

It needs no Azure credentials, because the checked-in `main.bicep` references `./modules/*`.
Restoring the generated `dist/main.bicep` (registry references) happens in the release, after publishing.

## License

MIT, see [LICENSE](LICENSE).
