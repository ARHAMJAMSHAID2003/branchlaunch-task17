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

function Set-HorizonRoute([string]$Path, [psobject]$ExpectedRoute, [psobject]$NextRoute) {
    # Replace in one operation so health probes cannot read half a JSON document.
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $backup = "$temporary.backup"
    try {
        [IO.File]::WriteAllText($temporary, ($NextRoute | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
        Confirm-HorizonRoute -Path $Path -ExpectedRoute $ExpectedRoute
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
