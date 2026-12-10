[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$appPath = Join-Path $root 'app'
$release = Get-Content -LiteralPath (Join-Path $appPath 'release.json') -Raw | ConvertFrom-Json
$version = $release.version
if ($version -isnot [string] -or $version -cnotmatch '^v[0-9]+(?:\.[0-9]+){0,2}$') {
    throw 'Set app/release.json to a version such as v1 or v2.1.'
}

$releaseName = "horizon-ai-$version"
$buildPath = Join-Path $root 'build'
$buildDirectory = New-Item -ItemType Directory -Path $buildPath -Force
if ($buildDirectory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
    throw 'The build directory must be inside the project.'
}
$buildPath = $buildDirectory.FullName
$releasePath = Join-Path $buildPath $releaseName
if (Test-Path -LiteralPath $releasePath) {
    throw "Release $version is already packaged at $releasePath. Use the existing package or update app/release.json for a new release."
}

$appFiles = @('index.html', 'server.cjs', 'release.json') | ForEach-Object {
    Join-Path $appPath $_
}
$infraFiles = @(
    'main.bicep',
    'modules/app-service-plan.bicep',
    'modules/web-app.bicep',
    'parameters/blue.json',
    'parameters/green.json'
)

$stagingPath = Join-Path $buildPath ('.packaging-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stagingPath
try {
    $zipName = "$releaseName.zip"
    Compress-Archive -LiteralPath $appFiles -DestinationPath (Join-Path $stagingPath $zipName)

    $snapshotPath = Join-Path $stagingPath 'infra'
    foreach ($file in $infraFiles) {
        $source = Join-Path $root "infra/$file"
        $destination = Join-Path $snapshotPath $file
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force
        Copy-Item -LiteralPath $source -Destination $destination
    }

    $stagingPath = (Resolve-Path -LiteralPath $stagingPath).ProviderPath
    if ((Split-Path -Parent $stagingPath) -ine $buildPath -or
        (Split-Path -Parent $releasePath) -ine $buildPath) {
        throw 'Both release paths must be inside the build directory.'
    }
    [System.IO.Directory]::Move($stagingPath, $releasePath)
}
finally {
    if (Test-Path -LiteralPath $stagingPath -PathType Container) {
        $resolvedStagingPath = (Resolve-Path -LiteralPath $stagingPath).ProviderPath
        if ((Split-Path -Parent $resolvedStagingPath) -ieq $buildPath) {
            Remove-Item -LiteralPath $resolvedStagingPath -Recurse -Force
        }
    }
}

[pscustomobject]@{
    Version = $version
    Zip = Join-Path $releasePath $zipName
    BicepSnapshot = Join-Path $releasePath 'infra'
}
