param(
    # Name of the Azure container registry, without the domain. Required unless -SkipPublish is set.
    [string]$RegistryName = '',

    # Host of that registry. Defaults to <RegistryName>.azurecr.io.
    [string]$RegistryHost = '',

    [string]$ModulePath = 'bicep',

    [Parameter(Mandatory = $true)]
    [string]$Version,

    # Build every module and emit the registry-referencing entry file, but publish nothing.
    [switch]$SkipPublish,

    # Publish only modules whose version is not already in the registry. A rerun after a partial
    # publish resumes cleanly instead of failing on an immutable version.
    [switch]$SkipExisting
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($RegistryName)) {
    if (-not $SkipPublish) {
        throw 'RegistryName is required to publish. Pass -RegistryName, or -SkipPublish to only build.'
    }

    # A build without publishing still writes dist/, so it needs a placeholder registry.
    $RegistryName = 'example'
}

if ([string]::IsNullOrWhiteSpace($RegistryHost)) {
    $RegistryHost = "$RegistryName.azurecr.io"
}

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

Write-Host "Modules: $($modules.Count), version $Version, target br:$RegistryHost/$ModulePath"

# Build first so a broken module never reaches the registry.
foreach ($module in $modules) {
    Write-Host "Building $($module.Name)"
    az bicep build --file $module.FullName --stdout | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "az bicep build failed for $($module.Name)"
    }
}

if (-not $SkipPublish) {
    # Bicep publish authenticates with the Azure CLI's credentials; the identity needs AcrPush on
    # the registry. `az acr login` is not required but makes a missing role fail early and clearly.
    Write-Host "Authenticating to $RegistryName"
    az acr login --name $RegistryName
    if ($LASTEXITCODE -ne 0) {
        throw "az acr login failed for $RegistryName. The current identity needs AcrPush on the registry."
    }

    foreach ($module in $modules) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($module.Name)

        if ($SkipExisting) {
            $existingTags = az acr repository show-tags --name $RegistryName --repository "$ModulePath/$name" -o tsv 2>$null
            if ($LASTEXITCODE -eq 0 -and $existingTags -and (($existingTags -split "`r?`n") -contains $Version)) {
                Write-Host "Skipping $name $Version (already published)"
                continue
            }
        }

        $target = "br:${RegistryHost}/${ModulePath}/${name}:$Version"

        Write-Host "Publishing $($module.Name) -> $target"
        az bicep publish --file $module.FullName --target $target --force
        if ($LASTEXITCODE -ne 0) {
            throw "az bicep publish failed for $name"
        }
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
        "br:${RegistryHost}/${ModulePath}/${name}:$Version"
    )
}

$entryRegistryPath = Join-Path $distDirectory 'main.bicep'
Set-Content -Path $entryRegistryPath -Value $entryRegistry -NoNewline
Write-Host "Wrote registry-referencing entry file: $entryRegistryPath"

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
