<#
.SYNOPSIS
Starts a local primary-region outage simulation or verifies and restores the primary route.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('simulate', 'restore')][string]$Action)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'routing.ps1')

$root = Split-Path -Parent $PSScriptRoot
$routePath = Join-Path $root 'router/route.json'
$upstreamPath = Join-Path $root 'router/upstreams.json'
$runtimePath = Join-Path $root '.runtime'
$null = New-Item -ItemType Directory -Path $runtimePath -Force
$flag = Join-Path $runtimePath 'simulate-primary-outage'
$lock = [IO.File]::Open((Join-Path $runtimePath 'release.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    $route = Read-HorizonRoute $routePath
    $upstreams = Get-Content -LiteralPath $upstreamPath -Raw | ConvertFrom-Json
    $client = New-HorizonHealthClient
    $routerUrl = 'http://127.0.0.1:8080/health'
    try {
        if ($Action -eq 'simulate') {
            if (Test-HorizonRecoveryActive $route) { throw 'Restore the primary route before starting another drill.' }
            if (!$upstreams.PSObject.Properties['recovery']) { throw 'Deploy and verify the recovery Web App first.' }
            $site = $upstreams.recovery
            if ($site.version -cne $route.activeVersion -or $site.environment -cne $route.activeEnvironment) {
                throw 'Publish the current live release to the recovery Web App first.'
            }
            $null = Wait-HorizonHealth -Client $client -Url $routerUrl -ExpectedEnvironment $route.activeEnvironment `
                -ExpectedVersion $route.activeVersion -ExpectedTarget $route.activeEnvironment -Attempts 1
            $null = Wait-HorizonHealth -Client $client -Url "$($site.url.TrimEnd('/'))/health" `
                -ExpectedEnvironment $site.environment -ExpectedVersion $site.version -Attempts 1
            [IO.File]::WriteAllText($flag, [DateTimeOffset]::UtcNow.ToString('o'))
            Write-Host 'Primary endpoints are now simulated as unavailable. The monitor will check the recovery route.'
            return
        }

        # Re-enable primary checks even if the app is still unavailable and must remain on standby.
        if (Test-Path -LiteralPath $flag -PathType Leaf) { Remove-Item -LiteralPath $flag }
        $color = $route.activeEnvironment
        $null = Wait-HorizonHealth -Client $client -Url "$($upstreams.$color.TrimEnd('/'))/health" `
            -ExpectedEnvironment $color -ExpectedVersion $route.activeVersion -Attempts 3
        $wasRecovery = Test-HorizonRecoveryActive $route
        if ($wasRecovery) {
            $primary = $route | ConvertTo-Json -Depth 10 | ConvertFrom-Json
            $primary | Add-Member -NotePropertyName recoveryActive -NotePropertyValue $false -Force
            Set-HorizonRoute -Path $routePath -ExpectedRoute $route -NextRoute $primary
        }
        try {
            $null = Wait-HorizonHealth -Client $client -Url $routerUrl -ExpectedEnvironment $color `
                -ExpectedVersion $route.activeVersion -ExpectedTarget $color -Attempts 3
        } catch {
            if ($wasRecovery) { Set-HorizonRoute -Path $routePath -ExpectedRoute $primary -NextRoute $route }
            throw
        }
        Write-Host "Verified the primary route on $color $($route.activeVersion)."
    }
    finally { $client.Dispose() }
}
finally { $lock.Dispose() }
