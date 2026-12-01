<#
.SYNOPSIS
  Collects exact corresponding upstream source archives referenced in
  scripts/dependencies-windows.json into a single redistributable archive
  (Dustan-<version>-third-party-sources.zip) to accompany binary releases
  under GPL/LGPL source-distribution requirements.

.EXAMPLE
  ./scripts/collect-third-party-sources.ps1 -Version 2.0.0 -OutputDir artifacts
#>
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$OutputDir = "artifacts",
    [string]$ManifestPath = (Join-Path $PSScriptRoot "dependencies-windows.json")
)
$ErrorActionPreference = "Stop"

$manifest = Get-Content -Raw $ManifestPath | ConvertFrom-Json
$outFull = [System.IO.Path]::GetFullPath($OutputDir)
$workDir = Join-Path $outFull "third-party-sources-$Version"
if (Test-Path $workDir) { Remove-Item -Recurse -Force $workDir }
New-Item -ItemType Directory -Force $workDir | Out-Null

foreach ($prop in $manifest.PSObject.Properties) {
    $entry = $prop.Value
    if (-not $entry.sources) { continue }
    foreach ($src in $entry.sources) {
        $dest = Join-Path $workDir $src.name
        Write-Host "Fetching source archive $($src.name) from $($src.url)"
        Invoke-WebRequest -Uri $src.url -OutFile $dest
        if ((Get-Item $dest).Length -lt 1024) {
            throw "Downloaded source archive $($src.name) appears truncated."
        }
    }
}

Copy-Item -Force $ManifestPath (Join-Path $workDir "dependencies-windows.json")
$noticesDir = Join-Path $PSScriptRoot "..\Dustan.Qt\packaging\licenses"
if (Test-Path $noticesDir) {
    Copy-Item -Force "$noticesDir\*" $workDir
}

$zipPath = Join-Path $outFull "Dustan-$Version-third-party-sources.zip"
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
Compress-Archive -Path "$workDir\*" -DestinationPath $zipPath
Remove-Item -Recurse -Force $workDir
Write-Host "Created $zipPath"
