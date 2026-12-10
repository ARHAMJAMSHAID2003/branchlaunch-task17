<#
.SYNOPSIS
Monitors the live Horizon AI URL and switches to the recorded healthy fallback.

.DESCRIPTION
Run this in a separate PowerShell window while the local router is running.
Three consecutive failed checks trigger direct probes of both Azure apps.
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
$upstreams = Get-Content -LiteralPath (Join-Path $root 'router/upstreams.json') -Raw | ConvertFrom-Json
$routerHealthUrl = 'http://127.0.0.1:8080/health'
$runtimePath = Join-Path $root '.runtime'
$null = New-Item -ItemType Directory -Path $runtimePath -Force
$lockPath = Join-Path $runtimePath 'release.lock'
$eventPath = Join-Path $runtimePath 'rollback-events.jsonl'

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
        $active = $Route.activeEnvironment
        $fallback = $Route.previousEnvironment
        $activeUrl = "$($upstreams.$active.TrimEnd('/'))/health"

        # If the active Azure app is healthy, switching the router cannot fix the path to it.
        $directHealth = $null
        try {
            $directHealth = Wait-HorizonHealth -Client $httpClient -Url $activeUrl -ExpectedEnvironment $active -Attempts 1
        }
        catch {
            $directError = $_.Exception.Message
        }
        if ($directHealth) {
            return @{
                Type = 'router_unhealthy'
                Message = "Router checks for $active $($Route.activeVersion) failed, but the direct app check passed for $($directHealth.version). Traffic stayed on $active."
            }
        }

        if ($fallback -isnot [string] -or $fallback -cnotin @('blue', 'green') -or $fallback -ceq $active -or
            $Route.previousVersion -isnot [string] -or !$Route.previousVersion) {
            return @{ Type = 'rollback_blocked'; Message = "$directError No eligible fallback is recorded." }
        }

        $fallbackUrl = "$($upstreams.$fallback.TrimEnd('/'))/health"
        try {
            $null = Wait-HorizonHealth -Client $httpClient -Url $fallbackUrl -ExpectedEnvironment $fallback `
                -ExpectedVersion $Route.previousVersion -Attempts 1
        }
        catch {
            return @{ Type = 'rollback_blocked'; Message = "Fallback check failed. $($_.Exception.Message) Traffic stayed on $active." }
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
    if ($Result.Type -eq 'rollback_recovered') {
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
            $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $route.activeEnvironment `
                -ExpectedVersion $route.activeVersion -Attempts 1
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
