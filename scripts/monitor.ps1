<#
.SYNOPSIS
Monitors the live Horizon AI URL and switches to an approved rollback or cross-region copy.

.DESCRIPTION
Run this in a separate PowerShell window while the local router is running.
Three consecutive failed checks trigger direct probes. A regional outage drill goes straight to cross-region recovery.
Recovery events are written to .runtime/rollback-events.jsonl.

.PARAMETER PollSeconds
The delay between health checks. The default is five seconds.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 60)]
    [int]$PollSeconds = 5
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'routing.ps1')

$root = Split-Path -Parent $PSScriptRoot
$routePath = Join-Path $root 'router/route.json'
$upstreamPath = Join-Path $root 'router/upstreams.json'
$routerHealthUrl = 'http://127.0.0.1:8080/health'
$runtimePath = Join-Path $root '.runtime'
$null = New-Item -ItemType Directory -Path $runtimePath -Force
$lockPath = Join-Path $runtimePath 'release.lock'
$eventPath = Join-Path $runtimePath 'rollback-events.jsonl'
$drillFlag = Join-Path $runtimePath 'simulate-primary-outage'

function Get-PrimaryHealth([psobject]$Upstreams, [string]$Environment) {
    try {
        Wait-HorizonHealth -Client $httpClient -Url "$($Upstreams.$Environment.TrimEnd('/'))/health" `
            -ExpectedEnvironment $Environment -Attempts 1
    } catch {
        Write-Verbose $_.Exception.Message
    }
}

function Invoke-RegionalFailover([psobject]$Route, [psobject]$Upstreams, [bool]$Simulation, [string]$Reason) {
    $entry = $Upstreams.PSObject.Properties['recovery']
    if (!$entry -or !$entry.Value) {
        return @{ Type = 'rollback_blocked'; Message = "$Reason No cross-region recovery app is registered." }
    }
    $site = $entry.Value
    if ($site.environment -cne $Route.activeEnvironment -or $site.version -cne $Route.activeVersion) {
        return @{ Type = 'rollback_blocked'; Message = "$Reason The recovery copy does not match $($Route.activeEnvironment) $($Route.activeVersion) (production)." }
    }
    try {
        $null = Wait-HorizonHealth -Client $httpClient -Url "$($site.url.TrimEnd('/'))/health" `
            -ExpectedEnvironment $site.environment -ExpectedVersion $site.version -Attempts 1
    } catch {
        return @{ Type = 'rollback_blocked'; Message = "$Reason Recovery health check failed. $($_.Exception.Message)" }
    }

    $next = $Route | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $next | Add-Member -NotePropertyName recoveryActive -NotePropertyValue $true -Force
    Set-HorizonRoute -Path $routePath -ExpectedRoute $Route -NextRoute $next
    $result = @{ RecoveryRegion = $site.region; Simulation = $Simulation }
    try {
        $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $site.environment `
            -ExpectedVersion $site.version -ExpectedTarget 'recovery' -Attempts 3
        $result.Type = 'regional_recovery'
        $result.Message = "$Reason Cross-region recovery is serving $($site.environment) $($site.version) from $($site.region)."
        $result.RecoveredAt = [DateTimeOffset]::UtcNow
    } catch {
        $result.Type = 'regional_recovery_unverified'
        $result.Message = "Selected recovery in $($site.region), but the router did not verify it. $($_.Exception.Message)"
    }
    $result
}

function Read-MonitoredRoute {
    $route = Read-HorizonRoute $routePath
    foreach ($field in @('activeVersion', 'previousEnvironment', 'previousVersion')) {
        if ($null -eq $route.PSObject.Properties[$field]) {
            throw "Record $field in router/route.json before monitoring this release."
        }
    }
    if ($route.activeVersion -isnot [string] -or !$route.activeVersion) {
        throw 'Record the active app version in router/route.json.'
    }
    $route
}

function Invoke-HorizonFailback([psobject]$Route) {
    # A release owns this lock from staging through promotion. Let it finish before changing traffic.
    try {
        $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    }
    catch [IO.IOException] {
        return
    }

    try {
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $Route
        if (Test-HorizonRecoveryActive $Route) {
            return @{ Type = 'rollback_blocked'; Message = 'The recovery route is unhealthy. A return to the primary region requires verification.' }
        }
        $upstreams = Get-Content -LiteralPath $upstreamPath -Raw | ConvertFrom-Json
        $active = $Route.activeEnvironment
        $other = if ($active -ceq 'blue') { 'green' } else { 'blue' }
        $fallback = $Route.previousEnvironment
        $simulation = Test-Path -LiteralPath $drillFlag -PathType Leaf
        if ($simulation) {
            return Invoke-RegionalFailover $Route $upstreams $true 'The primary-region outage drill is active.'
        }

        # If the active Azure app is healthy, switching the router cannot fix the path to it.
        $directHealth = Get-PrimaryHealth $upstreams $active
        if ($directHealth -and $directHealth.version -ceq $Route.activeVersion) {
            return @{
                Type = 'router_unhealthy'
                Message = "Router checks for $active $($Route.activeVersion) failed, but the direct app check passed for $($directHealth.version). Traffic stayed on $active."
            }
        }

        $otherHealth = Get-PrimaryHealth $upstreams $other
        if (!$otherHealth -or $fallback -cne $other -or !$Route.previousVersion -or
            $otherHealth.version -cne $Route.previousVersion) {
            $reason = if ($otherHealth) {
                "$other $($otherHealth.version) is reachable but is not the approved rollback target."
            } else {
                'The primary release and the local fallback are unavailable.'
            }
            return Invoke-RegionalFailover $Route $upstreams $false $reason
        }

        # Retire the failed release as a fallback until it has been fixed and promoted again.
        $recovery = New-HorizonRoute -CurrentRoute $Route -ActiveEnvironment $fallback -ActiveVersion $Route.previousVersion
        Set-HorizonRoute -Path $routePath -ExpectedRoute $Route -NextRoute $recovery
        try {
            $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $fallback `
                -ExpectedVersion $Route.previousVersion -Attempts 3
        }
        catch {
            return @{
                Type = 'rollback_unverified'
                Message = "Traffic was switched to $fallback, but the router did not confirm recovery. $($_.Exception.Message)"
            }
        }

        @{
            Type = 'rollback_recovered'
            Message = "Switched to $fallback $($Route.previousVersion) and verified it through the router."
            RecoveredAt = [DateTimeOffset]::UtcNow
        }
    }
    finally {
        $lock.Dispose()
    }
}

function Write-RollbackEvent([hashtable]$Result, [psobject]$Route, [DateTimeOffset]$FirstFailure) {
    $recoverySeconds = $null
    if ($Result.Type -in @('rollback_recovered', 'regional_recovery')) {
        $recoverySeconds = [Math]::Round(($Result.RecoveredAt - $FirstFailure).TotalSeconds, 2)
    }
    $event = [ordered]@{
        timestamp          = [DateTimeOffset]::UtcNow.ToString('o')
        type               = $Result.Type
        activeEnvironment  = $Route.activeEnvironment
        activeVersion      = $Route.activeVersion
        fallbackEnvironment = $Route.previousEnvironment
        fallbackVersion     = $Route.previousVersion
        firstFailureAt     = $FirstFailure.ToString('o')
        recoverySeconds    = $recoverySeconds
        recoveryRegion     = $Result['RecoveryRegion']
        simulation         = $Result['Simulation']
        message            = $Result.Message
    }
    [IO.File]::AppendAllText($eventPath, ($event | ConvertTo-Json -Compress) + [Environment]::NewLine)
    if ($null -ne $recoverySeconds) {
        Write-Host "$($Result.Message) Recovery took $recoverySeconds seconds."
    } else {
        Write-Warning $Result.Message
    }
}

$httpClient = New-HorizonHealthClient
try {
    $routeSignature = $null
    $failures = 0
    $lastEventType = $null
    $configWarning = $null
    Write-Host "Monitoring $routerHealthUrl every $PollSeconds seconds. Press Ctrl+C to stop."

    while ($true) {
        try {
            $route = Read-MonitoredRoute
            $configWarning = $null
        }
        catch {
            if ($configWarning -cne $_.Exception.Message) {
                $configWarning = $_.Exception.Message
                Write-Warning $configWarning
            }
            $routeSignature = $null
            Start-Sleep -Seconds $PollSeconds
            continue
        }

        # Reset the failure count after a release or manual change replaces the current route.
        $currentSignature = $route | ConvertTo-Json -Depth 10 -Compress
        if ($routeSignature -cne $currentSignature) {
            $routeSignature = $currentSignature
            $failures = 0
            $lastEventType = $null
        }

        $probeStartedAt = [DateTimeOffset]::UtcNow
        try {
            $expectedTarget = if (Test-HorizonRecoveryActive $route) { 'recovery' } else { '' }
            $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $route.activeEnvironment `
                -ExpectedVersion $route.activeVersion -ExpectedTarget $expectedTarget -Attempts 1
            $failures = 0
            $lastEventType = $null
        }
        catch {
            if ($failures -eq 0) { $firstFailure = $probeStartedAt }
            $failures++
            if ($failures -ge 3) {
                try {
                    $result = Invoke-HorizonFailback $route
                }
                catch {
                    $result = @{ Type = 'rollback_blocked'; Message = $_.Exception.Message }
                }
                if ($result -and $result.Type -cne $lastEventType) {
                    Write-RollbackEvent -Result $result -Route $route -FirstFailure $firstFailure
                    $lastEventType = $result.Type
                }
            }
        }
        Start-Sleep -Seconds $PollSeconds
    }
}
finally {
    $httpClient.Dispose()
}
