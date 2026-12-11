function Test-HorizonRecoveryActive([psobject]$Route) {
    $flag = $Route.PSObject.Properties['recoveryActive']
    return ($null -ne $flag -and $flag.Value -is [bool] -and $flag.Value)
}

function Read-HorizonRoute([string]$Path) {
    $route = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($route.activeEnvironment -isnot [string] -or $route.activeEnvironment -cnotin @('blue', 'green')) {
        throw 'Set activeEnvironment to blue or green in router/route.json.'
    }
    $route
}

function Confirm-HorizonRoute([string]$Path, [psobject]$ExpectedRoute) {
    $actual = Read-HorizonRoute $Path | ConvertTo-Json -Depth 10 -Compress
    if ($actual -cne ($ExpectedRoute | ConvertTo-Json -Depth 10 -Compress)) {
        throw 'The route changed during the operation. Recheck the active and fallback releases before retrying.'
    }
}

function New-HorizonRoute {
    param(
        [psobject]$CurrentRoute,
        [string]$ActiveEnvironment,
        [string]$ActiveVersion,
        $PreviousEnvironment = $null,
        $PreviousVersion = $null
    )

    # Copy the record so a failed promotion can restore its exact previous contents.
    $next = $CurrentRoute | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $next | Add-Member -NotePropertyMembers @{
        activeEnvironment   = $ActiveEnvironment
        activeVersion       = $ActiveVersion
        previousEnvironment = $PreviousEnvironment
        previousVersion     = $PreviousVersion
    } -Force
    $next
}

function Get-HorizonRegionalLocation([string]$UpstreamPath, [string]$Environment) {
    if (!(Test-Path -LiteralPath $UpstreamPath -PathType Leaf)) { return }
    $upstreams = Get-Content -LiteralPath $UpstreamPath -Raw | ConvertFrom-Json
    $regions = $upstreams.PSObject.Properties['regions']
    if (!$regions -or !$regions.Value) { return }
    $entry = $regions.Value.PSObject.Properties[$Environment]
    if (!$entry) { return }
    if ($entry.Value -isnot [string] -or $entry.Value -cnotmatch '\A[a-z0-9]+\z') {
        throw "Invalid regional target for $Environment in router/upstreams.json."
    }
    $entry.Value
}

function Get-HorizonGroupName([string]$Environment, [string]$RegionalLocation) {
    $baseName = "rg-cc17-horizon-ai-$Environment"
    if ($RegionalLocation) { "$baseName-$RegionalLocation" } else { $baseName }
}

function Set-HorizonJsonRecord([string]$Path, [psobject]$Expected, [psobject]$Next) {
    # Replace in one operation so health probes cannot read half a JSON document.
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $backup = "$temporary.backup"
    try {
        [IO.File]::WriteAllText($temporary, ($Next | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
        $current = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        if (($current | ConvertTo-Json -Depth 10 -Compress) -cne ($Expected | ConvertTo-Json -Depth 10 -Compress)) {
            throw "Configuration changed during the operation. Kept the current $Path."
        }
        [IO.File]::Replace($temporary, $Path, $backup)
    }
    finally {
        foreach ($file in @($temporary, $backup)) {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Remove-Item -LiteralPath $file -Force
            }
        }
    }
}

function Set-HorizonRoute([string]$Path, [psobject]$ExpectedRoute, [psobject]$NextRoute) {
    Set-HorizonJsonRecord -Path $Path -Expected $ExpectedRoute -Next $NextRoute
}

function New-HorizonHealthClient {
    Add-Type -AssemblyName System.Net.Http
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $false
    $client = New-Object System.Net.Http.HttpClient -ArgumentList $handler
    $client.Timeout = [TimeSpan]::FromSeconds(10)
    $client
}

function Wait-HorizonHealth {
    param(
        $Client,
        [string]$Url,
        [string]$ExpectedEnvironment,
        [string]$ExpectedVersion,
        [string]$ExpectedTarget,
        [int]$ExpectedStatus = 200,
        [int]$Attempts = 12
    )

    # Validate the app's reported identity as well as the HTTP status.
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            $response = $Client.GetAsync($Url).GetAwaiter().GetResult()
            try {
                $status = [int]$response.StatusCode
                if ($status -ne $ExpectedStatus) {
                    throw "Expected HTTP $ExpectedStatus but received HTTP $status."
                }
                if ($ExpectedTarget -and (!$response.Headers.Contains('X-Horizon-Target') -or
                    $ExpectedTarget -cnotin @($response.Headers.GetValues('X-Horizon-Target')))) {
                    throw "The router did not report target $ExpectedTarget."
                }
                $health = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
                if ($health.environment -cne $ExpectedEnvironment -or
                    ($ExpectedVersion -and $health.version -cne $ExpectedVersion)) {
                    throw "Expected $ExpectedEnvironment $ExpectedVersion but received $($health.environment) $($health.version)."
                }
                if ($ExpectedStatus -eq 200 -and $health.status -cne 'ok') {
                    throw 'The app did not report a healthy status.'
                }
                if ($ExpectedStatus -eq 503 -and ($health.status -cne 'unhealthy' -or $health.reason -cne 'simulated_failure')) {
                    throw 'The HTTP 503 did not come from the app failure simulation.'
                }
                return $health
            }
            finally {
                $response.Dispose()
            }
        }
        catch {
            $lastFailure = $_.Exception.Message
            if ($attempt -lt $Attempts) {
                Start-Sleep -Seconds 5
            }
        }
    }
    throw "Health check failed for $Url. $lastFailure"
}
