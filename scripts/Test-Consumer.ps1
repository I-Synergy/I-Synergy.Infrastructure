# Proves that a project can use the modules that publish-modules.ps1 published last: restores and builds the generated
# entry file in dist/ outside this repository, through its registry alias.
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) "bicep-consumer-$([guid]::NewGuid())"
Copy-Item -Recurse -Path (Join-Path $repoRoot 'dist') -Destination $scratch

try {
    $main = Join-Path $scratch 'main.bicep'

    # --force skips the local cache, so the modules really come from the registry.
    az bicep restore --file $main --force
    if ($LASTEXITCODE -ne 0) { throw 'az bicep restore failed.' }

    $template = az bicep build --file $main --stdout | Out-String
    if ($LASTEXITCODE -ne 0) { throw 'az bicep build failed.' }

    Write-Host "Consumer build OK: $($template.Length) characters"
}
finally {
    Remove-Item -Recurse -Force -Path $scratch
}
