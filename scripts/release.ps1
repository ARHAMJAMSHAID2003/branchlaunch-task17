<#
.SYNOPSIS
Deploys a packaged Horizon AI release to standby and promotes it after health checks pass.
Updates the cross-region copy after promotion when a recovery site is already configured.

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
$upstreamPath = Join-Path $root 'router/upstreams.json'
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
    $ErrorActionPreference = 'Continue'
    $output = & $az.Source @Arguments --subscription ($Subscription.ToString()) --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) {
        $details = ($output | Out-String).Trim()
        throw "Azure CLI failed while running $($Arguments[0..2] -join ' '). $details"
    }
}

function Write-ReleaseEvent {
    param(
        [string]$Type,
        [string]$RunId,
        [string]$Step,
        [string]$Environment,
        [string]$Version,
        [string]$PreviousEnvironment,
        [string]$PreviousVersion,
        [string]$Message
    )

    $loggedMessage = $Message -replace '(?i)[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', '<redacted-id>'
    if ($loggedMessage.Length -gt 1200) { $loggedMessage = $loggedMessage.Substring(0, 1200) + '...' }
    $event = [ordered]@{
        timestamp           = [DateTimeOffset]::UtcNow.ToString('o')
        type                = $Type
        runId               = $RunId
        step                = $Step
        environment         = $Environment
        version             = $Version
        previousEnvironment = $PreviousEnvironment
        previousVersion     = $PreviousVersion
        message             = $loggedMessage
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
        if (Test-HorizonRecoveryActive $route) { throw 'Restore the primary route before promoting another release.' }
        $active = $route.activeEnvironment
        $standby = if ($active -eq 'blue') { 'green' } else { 'blue' }
        $current = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $active -Attempts 1
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
        Write-Host "Keeping $active $($current.version) live while deploying $Version to $standby."
        $releaseEvent = @{
            RunId               = [guid]::NewGuid().ToString('N')
            Environment         = $standby
            Version             = $Version
            PreviousEnvironment = $active
            PreviousVersion     = $current.version
        }
        $phase = 'staging'

        # Bicep prepares the standby hosting. The ZIP then installs the exact app build.
        $step = 'infrastructure'
        Write-ReleaseEvent @releaseEvent -Type 'release_progress' -Step $step -Message "Applying the saved Bicep configuration to $standby."
        $deployment = & $lifecyclePath -Action deploy -Environment $standby -Subscription $Subscription `
            -InfrastructurePath $infraPath -ReleaseVersion $Version
        if ($deployment.Environment -cne $standby -or $deployment.Release -cne $Version) {
            throw "Azure did not report the expected $standby infrastructure for $Version. The app ZIP was not uploaded."
        }
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
        $targetArgs = @('--resource-group', $deployment.ResourceGroup, '--name', $deployment.WebApp)
        $step = 'upload'
        Write-ReleaseEvent @releaseEvent -Type 'release_progress' -Step $step -Message "Uploading $Version to $standby."
        Write-Host "Uploading $Version to $standby."
        # Wait for the ZIP deployment. The direct health check handles Linux startup.
        Invoke-ReleaseAzure (@('webapp', 'deploy') + $targetArgs + @(
            '--src-path', $zipPath, '--type', 'zip', '--track-status', 'false', '--timeout', '300000', '--output', 'none'
        ))

        # Test the app's direct Azure URL before making it reachable through the router.
        $step = 'health'
        Write-ReleaseEvent @releaseEvent -Type 'release_progress' -Step $step -Message "Checking the direct health URL for $standby $Version."
        $standbyHealthUrl = "$($deployment.Url.TrimEnd('/'))/health"
        Write-Host "Upload finished. Waiting for $standby $Version to report healthy."
        $null = Wait-HorizonHealth -Client $httpClient -Url $standbyHealthUrl -ExpectedEnvironment $standby -ExpectedVersion $Version -Attempts 72
        Write-Host "$standby $Version passed its direct health check."

        if ($SimulateStagingFailure) {
            Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
            Write-ReleaseEvent @releaseEvent -Type 'release_progress' -Step $step -Message "Running the simulated HTTP 503 check on $standby."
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

        Write-ReleaseEvent @releaseEvent -Type 'staging_passed' -Step $step -Message "$standby $Version passed its direct health check. $active stayed live."
        $phase = 'promotion'
        $step = 'promotion'
        Write-ReleaseEvent @releaseEvent -Type 'release_progress' -Step $step -Message "Switching traffic to $standby $Version and checking the router."

        # Record both versions in the same atomic switch. The monitor can now verify the previous app.
        $promotion = New-HorizonRoute -CurrentRoute $route -ActiveEnvironment $standby -ActiveVersion $Version `
            -PreviousEnvironment $active -PreviousVersion $current.version
        Set-HorizonRoute -Path $routePath -ExpectedRoute $route -NextRoute $promotion
        try {
            $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $standby -ExpectedVersion $Version -ExpectedTarget $standby -Attempts 3
        }
        catch {
            $verificationError = $_.Exception.Message
            # Undo this switch if it cannot be verified. Ongoing rollback monitoring is separate.
            Set-HorizonRoute -Path $routePath -ExpectedRoute $promotion -NextRoute $route
            throw "Promotion could not be verified. Traffic was switched back to $active. $verificationError"
        }

        Write-ReleaseEvent @releaseEvent -Type 'promotion_succeeded' -Step $step -Message "Switched traffic from $active to $standby $Version and verified it through the router."
        $releaseResult = [pscustomobject]@{
            ActiveEnvironment   = $standby
            Version             = $Version
            PreviousEnvironment = $active
            Url                 = 'http://localhost:8080'
            RecoverySync        = 'Not configured'
        }
    }
    catch {
        if ($phase) {
            Write-ReleaseEvent @releaseEvent -Type "${phase}_failed" -Step $step -Message $_.Exception.Message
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

# The standalone recovery deploy acquires the same lock and verifies that the promotion is still current.
try {
    $upstreams = Get-Content -LiteralPath $upstreamPath -Raw | ConvertFrom-Json
    $configuredRecovery = $upstreams.PSObject.Properties['recovery']
    if ($configuredRecovery -and $configuredRecovery.Value) {
        Write-ReleaseEvent @releaseEvent -Type 'release_progress' -Step 'recovery' -Message "Updating the cross-region copy of $standby $Version."
        $recovery = & (Join-Path $PSScriptRoot 'deploy-recovery.ps1') -Subscription $Subscription -ExpectedRoute $promotion
        $releaseResult.RecoverySync = 'Verified'
        Write-ReleaseEvent @releaseEvent -Type 'recovery_sync_succeeded' -Step 'recovery' `
            -Message "Verified $standby $Version in the recovery region $($recovery.Region)."
    }
}
catch {
    $releaseResult.RecoverySync = 'Failed'
    $message = "Promotion was verified, but cross-region sync failed. $($_.Exception.Message)"
    Write-ReleaseEvent @releaseEvent -Type 'recovery_sync_failed' -Step 'recovery' -Message $message
    Write-Warning "$message Run scripts/deploy-recovery.ps1 to retry the current production release."
}
$releaseResult
