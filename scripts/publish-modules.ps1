param(
    # Registry and path that receive the modules, for example ghcr.io/<owner>/bicep or
    # <name>.azurecr.io/bicep. Required unless -SkipPublish is set.
    [string]$Registry = '',

    # Module alias in the generated entry file and its bicepconfig.json.
    [string]$Alias = 'shared',

    [Parameter(Mandatory = $true)]
    [string]$Version,

    # Build every module and emit the registry-referencing entry file, but publish nothing.
    [switch]$SkipPublish,

    # Publish only modules whose version is not already in the registry. A rerun after a partial
    # publish resumes cleanly instead of failing on an immutable version.
    [switch]$SkipExisting
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Registry)) {
    if (-not $SkipPublish) {
        throw 'Registry is required to publish. Pass -Registry, or -SkipPublish to only build.'
    }

    # A build without publishing still writes dist/, so it needs a placeholder registry.
    $Registry = 'registry.example.com/bicep'
}

# Registries only accept lower case, while the name of a GitHub owner may hold capitals.
$registryHost, $modulePath = $Registry.ToLowerInvariant().Split('/', 2)
if ([string]::IsNullOrWhiteSpace($modulePath)) {
    throw "Registry must hold a path, for example ghcr.io/<owner>/bicep; got '$Registry'."
}

$isAzure = $registryHost.EndsWith('.azurecr.io')

# scripts/ -> repository root
$repoRoot = Split-Path -Parent $PSScriptRoot
$modulesDirectory = Join-Path $repoRoot 'modules'
$distDirectory = Join-Path $repoRoot 'dist'
$entrySourcePath = Join-Path $repoRoot 'main.bicep'
$exampleParametersPath = Join-Path $repoRoot 'examples/main.bicepparam'

if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "Version must be semantic (e.g. 1.0.0); got '$Version'. Bicep registries version modules by this string only."
}

if (-not (Test-Path $modulesDirectory)) {
    throw "Module directory not found: $modulesDirectory"
}

$modules = Get-ChildItem -Path $modulesDirectory -Filter '*.bicep' | Sort-Object Name
if ($modules.Count -eq 0) {
    throw "No modules found in $modulesDirectory"
}

Write-Host "Modules: $($modules.Count), version $Version, target br:$registryHost/$modulePath"

# Build first so a broken module never reaches the registry.
foreach ($module in $modules) {
    Write-Host "Building $($module.Name)"
    az bicep build --file $module.FullName --stdout | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "az bicep build failed for $($module.Name)"
    }
}

if (-not $SkipPublish -and $isAzure) {
    # Bicep publish authenticates with the Azure CLI's credentials; the identity needs AcrPush on
    # the registry. `az acr login` is not required but makes a missing role fail early and clearly.
    $registryName = $registryHost.Split('.')[0]
    Write-Host "Authenticating to $registryName"
    az acr login --name $registryName
    if ($LASTEXITCODE -ne 0) {
        throw "az acr login failed for $registryName. The current identity needs AcrPush on the registry."
    }

    foreach ($module in $modules) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($module.Name)

        if ($SkipExisting) {
            $existingTags = az acr repository show-tags --name $registryName --repository "$modulePath/$name" -o tsv 2>$null
            if ($LASTEXITCODE -eq 0 -and $existingTags -and (($existingTags -split "`r?`n") -contains $Version)) {
                Write-Host "Skipping $name $Version (already published)"
                continue
            }
        }

        $target = "br:${registryHost}/${modulePath}/${name}:$Version"

        Write-Host "Publishing $($module.Name) -> $target"
        az bicep publish --file $module.FullName --target $target --force
        if ($LASTEXITCODE -ne 0) {
            throw "az bicep publish failed for $name"
        }
    }
}
elseif (-not $SkipPublish) {
    # Any other registry needs the experimental Bicep feature ociEnabled. It is on for this copy only, so publishing to
    # Azure keeps using the stable route. Bicep signs in with DOCKER_REGISTRY, DOCKER_USERNAME and DOCKER_PASSWORD, or
    # with an earlier `docker login`.
    $staging = Join-Path ([System.IO.Path]::GetTempPath()) "bicep-modules-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $staging | Out-Null
    try {
        Copy-Item -Path (Join-Path $modulesDirectory '*') -Destination $staging -Recurse
        Set-Content -Path (Join-Path $staging 'bicepconfig.json') -Value '{ "experimentalFeaturesEnabled": { "ociEnabled": true } }'

        foreach ($module in $modules) {
            $name = [System.IO.Path]::GetFileNameWithoutExtension($module.Name)
            $target = "br:${registryHost}/${modulePath}/${name}:$Version"

            Write-Host "Publishing $($module.Name) -> $target"
            # Without --force, Bicep refuses a version that exists.
            $output = bicep publish (Join-Path $staging $module.Name) --target $target 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0) {
                continue
            }

            if ($SkipExisting -and $output -match 'already exists in registry') {
                Write-Host "Skipping $name $Version (already published)"
                continue
            }

            throw "bicep publish failed for ${name}: $output"
        }
    }
    finally {
        Remove-Item -Recurse -Force -Path $staging
    }
}

# A consuming project should not need this repository, so emit an entry file whose module
# references point at the registry instead of ./modules.
New-Item -ItemType Directory -Force -Path $distDirectory | Out-Null

$entrySource = Get-Content -Raw $entrySourcePath
$entryRegistry = $entrySource

foreach ($module in $modules) {
    $name = [System.IO.Path]::GetFileNameWithoutExtension($module.Name)
    $entryRegistry = $entryRegistry.Replace(
        "./modules/$name.bicep",
        "br/${Alias}:${name}:$Version"
    )
}

$entryRegistryPath = Join-Path $distDirectory 'main.bicep'
Set-Content -Path $entryRegistryPath -Value $entryRegistry -NoNewline
Write-Host "Wrote registry-referencing entry file: $entryRegistryPath"

# The alias is the one place that names the registry. A project that wants another registry changes only this file.
$configuration = Get-Content -Raw (Join-Path $repoRoot 'bicepconfig.json') | ConvertFrom-Json -AsHashtable
$configuration.moduleAliases.br[$Alias] = [ordered]@{ registry = $registryHost; modulePath = $modulePath }
if (-not $isAzure) {
    $configuration.experimentalFeaturesEnabled = @{ ociEnabled = $true }
}

$configurationPath = Join-Path $distDirectory 'bicepconfig.json'
$configuration | ConvertTo-Json -Depth 10 | Set-Content -Path $configurationPath
Write-Host "Wrote registry alias '$Alias': $configurationPath"

if (Test-Path $exampleParametersPath) {
    # The in-repo example points at ../main.bicep; next to the generated entry file it must point
    # at ./main.bicep, which is also the shape a consumer copies into its own infra directory.
    $exampleParameters = (Get-Content -Raw $exampleParametersPath).Replace(
        "using '../main.bicep'",
        "using './main.bicep'"
    )
    $distParametersPath = Join-Path $distDirectory 'main.bicepparam'
    Set-Content -Path $distParametersPath -Value $exampleParameters -NoNewline
    Write-Host "Copied settings template: $distParametersPath"
}
