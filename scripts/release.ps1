<#
.SYNOPSIS
Deploys a packaged Horizon AI release to standby and promotes it after health checks pass.

.PARAMETER Version
The version packaged by package.ps1, such as v2. Its ZIP and Bicep snapshot must both exist.

.PARAMETER Subscription
The Azure subscription ID that contains the Blue and Green Web Apps.

.PARAMETER SimulateStagingFailure
Temporarily enables the standby app's health failure flag and expects HTTP 503.
The script rejects the promotion and clears the flag before exiting.

.EXAMPLE
.\scripts\release.ps1 -Version v2 -Subscription $subscriptionId
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^v[0-9]+(\.[0-9]+){0,2}$')]
    [string]$Version,

    [Parameter(Mandatory)]
    [guid]$Subscription,

    [switch]$SimulateStagingFailure
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Version = $Version.ToLowerInvariant()

# A packaged release contains both the deployable app and the infrastructure to reproduce it.
$root = Split-Path -Parent $PSScriptRoot
$releaseName = "horizon-ai-$Version"
$releasePath = Join-Path $root "build/$releaseName"
$zipPath = Join-Path $releasePath "$releaseName.zip"
$infraPath = Join-Path $releasePath 'infra'
$routePath = Join-Path $root 'router/route.json'
$lifecyclePath = Join-Path $PSScriptRoot 'lifecycle.ps1'
$routerHealthUrl = 'http://127.0.0.1:8080/health'

if (!(Test-Path -LiteralPath $zipPath -PathType Leaf) -or
    !(Test-Path -LiteralPath (Join-Path $infraPath 'main.bicep') -PathType Leaf)) {
    throw "Package $Version with scripts/package.ps1 before deploying it."
}

$az = Get-Command az -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (!$az) {
    throw 'Azure CLI is required. Sign in with az login before running a release.'
}

function Invoke-ReleaseAzure([string[]]$Arguments) {
    & $az.Source @Arguments --subscription ($Subscription.ToString()) --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI failed while running $($Arguments[0..2] -join ' ')."
    }
}

function Write-ReleaseEvent {
    param(
        [string]$Type,
        [string]$Environment,
        [string]$Version,
        [string]$PreviousEnvironment,
        [string]$PreviousVersion,
        [string]$Message
    )

    $event = [ordered]@{
        timestamp           = [DateTimeOffset]::UtcNow.ToString('o')
        type                = $Type
        environment         = $Environment
        version             = $Version
        previousEnvironment = $PreviousEnvironment
        previousVersion     = $PreviousVersion
        message             = $Message
    }
    # The dashboard reads the same line-oriented format used by the rollback and drift scripts.
    try {
        [IO.File]::AppendAllText($releaseEventPath, ($event | ConvertTo-Json -Compress) + [Environment]::NewLine)
    }
    catch {
        Write-Warning "Could not write the release event. $($_.Exception.Message)"
    }
}

. (Join-Path $PSScriptRoot 'routing.ps1')

# The release and monitor share this lock so they cannot switch traffic at the same time.
$runtimePath = Join-Path $root '.runtime'
$null = New-Item -ItemType Directory -Path $runtimePath -Force
$releaseEventPath = Join-Path $runtimePath 'release-events.jsonl'
$lock = [System.IO.File]::Open((Join-Path $runtimePath 'release.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    $httpClient = New-HorizonHealthClient
    $phase = $null
    try {
        $route = Read-HorizonRoute $routePath
        $active = $route.activeEnvironment
        $standby = if ($active -eq 'blue') { 'green' } else { 'blue' }
        $current = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $active -Attempts 1
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
        Write-Host "Keeping $active $($current.version) live while deploying $Version to $standby."
        $releaseEvent = @{
            Environment         = $standby
            Version             = $Version
            PreviousEnvironment = $active
            PreviousVersion     = $current.version
        }
        $phase = 'staging'

        # Bicep prepares the standby hosting. The ZIP then installs the exact app build.
        $deployment = & $lifecyclePath -Action deploy -Environment $standby -Subscription $Subscription `
            -InfrastructurePath $infraPath -ReleaseVersion $Version
        if ($deployment.Environment -cne $standby -or $deployment.Release -cne $Version) {
            throw "Azure did not report the expected $standby infrastructure for $Version. The app ZIP was not uploaded."
        }
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
        $targetArgs = @('--resource-group', $deployment.ResourceGroup, '--name', $deployment.WebApp)
        Invoke-ReleaseAzure (@('webapp', 'deploy') + $targetArgs + @('--src-path', $zipPath, '--type', 'zip', '--output', 'none'))

        # Test the app's direct Azure URL before making it reachable through the router.
        $standbyHealthUrl = "$($deployment.Url.TrimEnd('/'))/health"
        $null = Wait-HorizonHealth -Client $httpClient -Url $standbyHealthUrl -ExpectedEnvironment $standby -ExpectedVersion $Version
        Write-Host "$standby $Version passed its direct health check."

        if ($SimulateStagingFailure) {
            Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
            # The app reads this flag on startup. Poll for its deliberate HTTP 503 after the restart.
            try {
                Invoke-ReleaseAzure (@('webapp', 'config', 'appsettings', 'set') + $targetArgs +
                    @('--settings', 'HORIZON_FAIL_HEALTH=true', '--output', 'none'))
                $null = Wait-HorizonHealth -Client $httpClient -Url $standbyHealthUrl -ExpectedEnvironment $standby -ExpectedVersion $Version -ExpectedStatus 503
                throw "Staging rejected $standby $Version after the simulated HTTP 503. Traffic still points to $active."
            }
            finally {
                Invoke-ReleaseAzure (@('webapp', 'config', 'appsettings', 'delete') + $targetArgs +
                    @('--setting-names', 'HORIZON_FAIL_HEALTH', '--output', 'none'))
            }
        }

        Write-ReleaseEvent @releaseEvent -Type 'staging_passed' -Message "$standby $Version passed its direct health check. $active stayed live."
        $phase = 'promotion'

        # Record both versions in the same atomic switch. The monitor can now verify the previous app.
        $promotion = New-HorizonRoute -CurrentRoute $route -ActiveEnvironment $standby -ActiveVersion $Version `
            -PreviousEnvironment $active -PreviousVersion $current.version
        Set-HorizonRoute -Path $routePath -ExpectedRoute $route -NextRoute $promotion
        try {
            $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $standby -ExpectedVersion $Version -Attempts 3
        }
        catch {
            $verificationError = $_.Exception.Message
            # Undo this switch if it cannot be verified. Ongoing rollback monitoring is separate.
            Set-HorizonRoute -Path $routePath -ExpectedRoute $promotion -NextRoute $route
            throw "Promotion could not be verified. Traffic was switched back to $active. $verificationError"
        }

        Write-ReleaseEvent @releaseEvent -Type 'promotion_succeeded' -Message "Switched traffic from $active to $standby $Version and verified it through the router."
        [pscustomobject]@{
            ActiveEnvironment   = $standby
            Version             = $Version
            PreviousEnvironment = $active
            Url                 = 'http://localhost:8080'
        }
    }
    catch {
        if ($phase) {
            Write-ReleaseEvent @releaseEvent -Type "${phase}_failed" -Message $_.Exception.Message
        }
        throw
    }
    finally {
        $httpClient.Dispose()
    }
}
finally {
    $lock.Dispose()
}
