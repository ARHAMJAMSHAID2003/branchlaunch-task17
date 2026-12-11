<#
.SYNOPSIS
Checks the live primary Web App's release tag and reapplies its approved Bicep configuration if it drifts.

.DESCRIPTION
Reads the production environment and approved release from the router on every check.
Skips checks while cross-region recovery is active or a regional outage drill is in progress.

.PARAMETER Subscription
The Azure subscription ID that contains the Web App.

.PARAMETER PollSeconds
The delay between checks. The default is 15 seconds.

.PARAMETER Once
Runs a single check and exits.

.PARAMETER CheckOnly
Reports the current and approved tag values without deploying changes.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [guid]$Subscription,

    [ValidateRange(5, 300)]
    [int]$PollSeconds = 15,

    [switch]$Once,
    [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'routing.ps1')

$root = Split-Path -Parent $PSScriptRoot
$routePath = Join-Path $root 'router/route.json'
$upstreamPath = Join-Path $root 'router/upstreams.json'
$routerHealthUrl = 'http://127.0.0.1:8080/health'

$az = Get-Command az -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (!$az) {
    throw 'Azure CLI is required. Sign in with az login before checking drift.'
}

$runtimePath = Join-Path $root '.runtime'
$null = New-Item -ItemType Directory -Path $runtimePath -Force
$lockPath = Join-Path $runtimePath 'release.lock'
$eventPath = Join-Path $runtimePath 'drift-events.jsonl'
$drillFlag = Join-Path $runtimePath 'simulate-primary-outage'

function Get-DriftTarget([string]$Environment, [string]$GroupName, [string]$Hostname, [string]$ExpectedLocation) {
    # Match the router's Azure hostname and verify ownership tags before trusting the release tag.
    $json = & $az.Source webapp list --resource-group $groupName --subscription ($Subscription.ToString()) `
        --query '[].{name:name,host:defaultHostName,region:location,project:tags.project,environment:tags.environment,managedBy:tags.managedBy,release:tags.release}' `
        --output json --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI could not read the Web App in $groupName."
    }
    $apps = $json | Out-String | ConvertFrom-Json
    $hostnameMatches = @($apps | Where-Object { $_ -and $_.host -ieq $Hostname })
    if ($hostnameMatches.Count -ne 1) {
        throw "Expected one Web App matching $Hostname in $GroupName."
    }
    $app = $hostnameMatches[0]
    if ($app.project -cne 'Horizon AI' -or $app.environment -cne $Environment -or $app.managedBy -cne 'Bicep') {
        throw "The ownership tags on $($app.name) do not match Horizon AI $Environment."
    }
    if (($app.region -replace '[^a-zA-Z0-9]', '') -ine $expectedLocation) {
        throw 'The Azure region does not match the configured production location.'
    }
    $app
}

function Write-DriftEvent([string]$Type, [psobject]$App, [string]$ApprovedVersion, [string]$Message, $RestoredTag = $null) {
    $event = [ordered]@{
        timestamp          = [DateTimeOffset]::UtcNow.ToString('o')
        type               = $Type
        environment        = $App.environment
        webApp             = $App.name
        approvedReleaseTag = $ApprovedVersion
        observedReleaseTag = $App.release
        restoredReleaseTag = $RestoredTag
        message            = $Message
    }
    [IO.File]::AppendAllText($eventPath, ($event | ConvertTo-Json -Compress) + [Environment]::NewLine)
    Write-Host $Message
}

function Invoke-DriftCheck {
    # Use the same lock as promotion and rollback so the live target stays fixed during a repair.
    try {
        $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    }
    catch [IO.IOException] {
        if ($Once) { Write-Host 'Another release or recovery is in progress. Skipped this check.' }
        return
    }

    try {
        $route = Read-HorizonRoute $routePath
        if ((Test-HorizonRecoveryActive $route) -or (Test-Path -LiteralPath $drillFlag -PathType Leaf)) {
            if ($Once) { Write-Host 'Regional recovery or an outage drill is active. Skipped this check.' }
            return
        }
        $environment = $route.activeEnvironment
        $versionEntry = $route.PSObject.Properties['activeVersion']
        if (!$versionEntry -or $versionEntry.Value -isnot [string] -or
            $versionEntry.Value -cnotmatch '\Av[0-9]+(\.[0-9]+){0,2}\z') {
            throw 'The approved production release version is missing or invalid in router/route.json.'
        }
        $approvedVersion = $versionEntry.Value
        $snapshot = Join-Path $root "build/horizon-ai-$approvedVersion/infra"
        $parameterFile = Join-Path $snapshot "parameters/$environment.json"
        if (!(Test-Path -LiteralPath (Join-Path $snapshot 'main.bicep') -PathType Leaf) -or
            !(Test-Path -LiteralPath $parameterFile -PathType Leaf)) {
            throw "The saved Bicep snapshot for $environment $approvedVersion is missing."
        }
        $deploymentInputs = (Get-Content -Raw -LiteralPath $parameterFile | ConvertFrom-Json).parameters
        if ($deploymentInputs.environment.value -cne $environment) {
            throw "The saved parameter file does not target $environment."
        }

        $upstreams = Get-Content -Raw -LiteralPath $upstreamPath | ConvertFrom-Json
        $origin = [uri]$upstreams.$Environment
        $regionalLocation = Get-HorizonRegionalLocation $upstreamPath $Environment
        $expectedLocation = if ($regionalLocation) { $regionalLocation } else { $deploymentInputs.location.value }
        $groupName = Get-HorizonGroupName $Environment $regionalLocation
        $target = @{
            Environment = $environment
            GroupName = $groupName
            Hostname = $origin.Host
            ExpectedLocation = $expectedLocation
        }
        $app = Get-DriftTarget @target
        if ($app.release -ceq $ApprovedVersion) {
            if ($Once) { Write-Host "$Environment release tag matches $ApprovedVersion." }
            return
        }

        $observed = if ($null -eq $app.release) { '(missing)' } else { $app.release }
        $message = "Detected release tag drift on $Environment. Azure reports $observed and the approved value is $ApprovedVersion."
        if ($CheckOnly) {
            Write-Host $message
            return
        }
        Write-DriftEvent -Type 'drift_detected' -App $app -ApprovedVersion $approvedVersion -Message $message

        try {
            # Verify the router is serving the approved release before changing production.
            $healthCheck = @{
                Client = $httpClient
                Url = $routerHealthUrl
                ExpectedEnvironment = $environment
                ExpectedVersion = $approvedVersion
                ExpectedTarget = $environment
            }
            $null = Wait-HorizonHealth @healthCheck -Attempts 1
            Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route

            $deployment = & (Join-Path $PSScriptRoot 'lifecycle.ps1') -Action deploy -Environment $Environment -Subscription $Subscription `
                -InfrastructurePath $snapshot -ReleaseVersion $ApprovedVersion
            if ($deployment.WebApp -cne $app.name -or $deployment.Environment -cne $environment -or
                $deployment.Release -cne $approvedVersion) {
                throw 'The deployment returned an unexpected Web App.'
            }

            # Read Azure again after Bicep finishes, then check that the same app build responds.
            $after = Get-DriftTarget @target
            if ($after.release -cne $ApprovedVersion) {
                throw "Azure still reports $($after.release) after applying $ApprovedVersion."
            }
            $null = Wait-HorizonHealth @healthCheck -Attempts 6
            Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
            Write-DriftEvent -Type 'drift_repaired' -App $app -ApprovedVersion $approvedVersion -RestoredTag $after.release `
                -Message "Restored the $Environment release tag from $observed to $ApprovedVersion and verified app health."
        }
        catch {
            Write-DriftEvent -Type 'drift_repair_failed' -App $app -ApprovedVersion $approvedVersion -Message $_.Exception.Message
            throw
        }
    }
    finally {
        $lock.Dispose()
    }
}

$httpClient = New-HorizonHealthClient
try {
    if (!$Once) { Write-Host "Checking the approved production release every $PollSeconds seconds. Press Ctrl+C to stop." }
    do {
        try {
            Invoke-DriftCheck
        }
        catch {
            if ($Once) { throw }
            Write-Warning $_.Exception.Message
        }
        if (!$Once) { Start-Sleep -Seconds $PollSeconds }
    } while (!$Once)
}
finally {
    $httpClient.Dispose()
}
