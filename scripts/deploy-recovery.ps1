<#
.SYNOPSIS
Deploys the cross-region F1 recovery app with the same ZIP as the verified live release.

.PARAMETER ExpectedRoute
The route verified by the release script. Skip deployment if production has changed since promotion.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$Subscription,
    [psobject]$ExpectedRoute
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'routing.ps1')

$root = Split-Path -Parent $PSScriptRoot
$routePath = Join-Path $root 'router/route.json'
$upstreamPath = Join-Path $root 'router/upstreams.json'
$parameterPath = Join-Path $root 'infra/parameters/recovery.json'
$region = (Get-Content -LiteralPath $parameterPath -Raw | ConvertFrom-Json).parameters.location.value
$az = Get-Command az -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (!$az) { throw 'Azure CLI is required. Sign in with az login.' }

function Invoke-RecoveryDeploymentAzure([string[]]$Arguments) {
    & $az.Source @Arguments --subscription ($Subscription.ToString()) --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed during $(($Arguments | Select-Object -First 3) -join ' ')." }
}

$runtimePath = Join-Path $root '.runtime'
$null = New-Item -Path $runtimePath -ItemType Directory -Force
$lock = [IO.File]::Open((Join-Path $runtimePath 'release.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    if ($ExpectedRoute) { Confirm-HorizonRoute -Path $routePath -ExpectedRoute $ExpectedRoute }
    $route = Read-HorizonRoute $routePath
    if (Test-HorizonRecoveryActive $route) { throw 'Restore the primary route before updating the recovery app.' }
    $upstreams = Get-Content -LiteralPath $upstreamPath -Raw | ConvertFrom-Json
    $version = $route.activeVersion
    if ($version -cnotmatch '\Av[0-9]+(\.[0-9]+){0,2}\z') { throw 'The live release version is missing from route.json.' }
    $releaseName = "horizon-ai-$version"
    $releasePath = Join-Path $root "build/$releaseName"
    $zip = Join-Path $releasePath "$releaseName.zip"
    if (!(Test-Path -LiteralPath $zip -PathType Leaf)) { throw "Missing the saved ZIP for $version." }
    foreach ($color in 'blue', 'green') {
        $regionalLocation = Get-HorizonRegionalLocation $upstreamPath $color
        $savedProfile = Get-Content -LiteralPath (Join-Path $releasePath "infra/parameters/$color.json") -Raw | ConvertFrom-Json
        $primaryLocation = if ($regionalLocation) { $regionalLocation } else { $savedProfile.parameters.location.value }
        if ($primaryLocation -eq $region) { throw "The recovery region must differ from the $color Web App region." }
    }
    $client = New-HorizonHealthClient
    try {
        $null = Wait-HorizonHealth -Client $client -Url 'http://127.0.0.1:8080/health' -ExpectedEnvironment $route.activeEnvironment `
            -ExpectedVersion $version -ExpectedTarget $route.activeEnvironment -Attempts 1
        $templatePath = Join-Path $root 'infra/recovery.bicep'
        $expectedGroup = "rg-cc17-horizon-ai-recovery-$region"
        $exists = Invoke-RecoveryDeploymentAzure @('group', 'exists', '--name', $expectedGroup, '--output', 'tsv')
        if ($exists -ceq 'true') {
            $existing = Invoke-RecoveryDeploymentAzure @('group', 'show', '--name', $expectedGroup, '--query', 'tags', '--output', 'json') |
                Out-String | ConvertFrom-Json
            if (!$existing -or $existing.project -cne 'Horizon AI' -or $existing.environment -cne 'recovery' -or $existing.managedBy -cne 'Bicep') {
                throw "Ownership of $expectedGroup could not be verified."
            }
        }
        Write-Host "Provisioning the F1 recovery site in $region."
        $outputs = Invoke-RecoveryDeploymentAzure @('deployment', 'sub', 'create', '--name', "horizon-ai-recovery-$region",
            '--location', $region, '--template-file', $templatePath, '--parameters', "@$parameterPath",
            "releaseVersion=$version", "sourceEnvironment=$($route.activeEnvironment)", '--query', 'properties.outputs', '--output', 'json') |
            Out-String | ConvertFrom-Json
        $groupName = $outputs.resourceGroup.value
        $appName = $outputs.webAppName.value
        $url = $outputs.publicUrl.value
        if ($groupName -cne $expectedGroup -or $appName -cnotmatch '\Aapp-horizon-ai-recovery-[a-z0-9]{13}\z') {
            throw 'Unexpected recovery deployment identity.'
        }
        $sku = Invoke-RecoveryDeploymentAzure @('appservice', 'plan', 'show', '--resource-group', $groupName, '--name', $outputs.planName.value,
            '--query', 'sku.name', '--output', 'tsv')
        if ($sku -cne 'F1') { throw 'Unable to verify the F1 recovery plan.' }
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
        Write-Host "Publishing the saved $version ZIP to $appName."
        $null = Invoke-RecoveryDeploymentAzure @('webapp', 'deploy', '--resource-group', $groupName, '--name', $appName,
            '--src-path', $zip, '--type', 'zip', '--track-status', 'false', '--timeout', '300000', '--output', 'none')
        $null = Wait-HorizonHealth -Client $client -Url "$url/health" -ExpectedEnvironment $route.activeEnvironment -ExpectedVersion $version -Attempts 72
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route

        $next = $upstreams | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $next | Add-Member -NotePropertyName recovery -NotePropertyValue ([pscustomobject]@{
            url = $url; region = $region; environment = $route.activeEnvironment; version = $version
        }) -Force
        Set-HorizonJsonRecord -Path $upstreamPath -Expected $upstreams -Next $next
        [pscustomobject]@{ Region = $region; Sku = $sku; Url = $url; Version = $version }
    }
    finally { $client.Dispose() }
}
finally { $lock.Dispose() }
