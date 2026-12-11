[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('validate', 'preview', 'deploy', 'verify', 'recreate')]
    [string]$Action,

    [Parameter(Mandatory)]
    [ValidateSet('blue', 'green')]
    [string]$Environment,

    [Parameter(Mandatory)]
    [guid]$Subscription,

    [switch]$ApproveRecreate,

    [string]$InfrastructurePath,

    [ValidatePattern('^v[0-9]+(\.[0-9]+){0,2}$')]
    [string]$ReleaseVersion,

    [ValidatePattern('\A[a-z0-9]+\z')]
    [string]$DeploymentRegion,

    [switch]$RegionalRecovery
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$az = Get-Command az -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (!$az) {
    throw 'Azure CLI is required. Install it and sign in with az login.'
}

$Environment = $Environment.ToLowerInvariant()
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'routing.ps1')
# Standalone commands use the working template. Release automation supplies its saved snapshot.
if (!$InfrastructurePath) {
    $InfrastructurePath = Join-Path $root 'infra'
}
$templateFile = Join-Path $InfrastructurePath 'main.bicep'
$parameterFile = Join-Path $InfrastructurePath "parameters/$Environment.json"
$profile = (Get-Content -Raw -LiteralPath $parameterFile | ConvertFrom-Json).parameters
if ($profile.environment.value -cne $Environment) {
    throw "The environment in the parameter file must be $Environment."
}

$deploymentName = "horizon-ai-$Environment"
$regionalLocation = $null
if ($DeploymentRegion) {
    if ($RegionalRecovery) { $regionalLocation = $DeploymentRegion }
} elseif ($RegionalRecovery) {
    throw 'Specify -DeploymentRegion with -RegionalRecovery.'
} else {
    $regionalLocation = Get-HorizonRegionalLocation (Join-Path $root 'router/upstreams.json') $Environment
}
$location = if ($regionalLocation) { $regionalLocation } elseif ($DeploymentRegion) { $DeploymentRegion } else { $profile.location.value }
$groupName = Get-HorizonGroupName $Environment $regionalLocation
if ($regionalLocation) { $deploymentName = "$deploymentName-$regionalLocation" }
$planName = "asp-horizon-ai-$Environment"
$appPrefix = "app-horizon-ai-$Environment"
$deploymentArgs = @(
    '--name', $deploymentName,
    '--location', $location,
    '--template-file', $templateFile,
    '--parameters', "@$parameterFile"
)
if ($ReleaseVersion) {
    $deploymentArgs += "releaseVersion=$ReleaseVersion"
}
if ($regionalLocation) {
    if ($Action -ne 'verify' -and (Get-Content -LiteralPath $templateFile -Raw) -cnotmatch '(?m)^param regionalRecovery bool\b') {
        throw 'Package this release with the regional recovery Bicep template before deploying to an alternate region.'
    }
    $deploymentArgs += @("location=$location", 'regionalRecovery=true')
} elseif ($DeploymentRegion -and $DeploymentRegion -cne $profile.location.value) {
    throw 'A different location requires -RegionalRecovery to use a distinct resource group.'
}

function Invoke-AzureCli([string[]]$Arguments) {
    & $az.Source @Arguments --subscription ($Subscription.ToString()) --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI failed: $(($Arguments | Select-Object -First 3) -join ' ')."
    }
}

function Get-VerifiedDeployment {
    $group = Invoke-AzureCli @('group', 'show', '--name', $groupName, '--output', 'json') | Out-String | ConvertFrom-Json
    $resourceList = Invoke-AzureCli @('resource', 'list', '--resource-group', $groupName, '--output', 'json') |
        Out-String | ConvertFrom-Json
    $resources = @($resourceList | Where-Object { $null -ne $_ })
    $plan = @($resources | Where-Object { $_.type -eq 'Microsoft.Web/serverfarms' -and $_.name -ceq $planName })
    $app = @($resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.name -cmatch ('^' + [regex]::Escape($appPrefix) + '-[a-z0-9]{13}$') })

    if ($resources.Count -ne 2 -or $plan.Count -ne 1 -or $app.Count -ne 1) {
        throw "Expected one Horizon AI plan and one web app in $groupName."
    }
    foreach ($resource in (@($group) + $resources)) {
        if ($resource.tags.project -cne 'Horizon AI' -or
            $resource.tags.environment -cne $Environment -or
            $resource.tags.managedBy -cne 'Bicep') {
            throw "Unrecognized ownership tags on $($resource.name)."
        }
    }

    $sku = Invoke-AzureCli @('appservice', 'plan', 'show', '--resource-group', $groupName, '--name', $plan[0].name,
        '--query', 'sku.name', '--output', 'tsv')
    $site = Invoke-AzureCli @('webapp', 'show', '--resource-group', $groupName, '--name', $app[0].name,
        '--query', '{httpsOnly:httpsOnly, planId:not_null(serverFarmId, appServicePlanId), hostname:defaultHostName}',
        '--output', 'json') | Out-String | ConvertFrom-Json
    if ($sku -cne 'F1' -or $site.httpsOnly -ne $true -or $site.planId -ine $plan[0].id -or !$site.hostname) {
        throw "Failed to verify F1 hosting, the plan assignment, or HTTPS for $($app[0].name)."
    }

    [pscustomobject]@{
        Environment   = $Environment
        ResourceGroup = $groupName
        Plan          = $plan[0].name
        Sku           = $sku
        WebApp        = $app[0].name
        Release       = $app[0].tags.release
        Url           = "https://$($site.hostname)"
    }
}

function Deploy-Horizon {
    # Keep ARM's error details so recovery can recognize a capacity conflict specifically.
    $arguments = @('deployment', 'sub', 'create') + $deploymentArgs + @('--output', 'none')
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $result = & $az.Source @arguments --subscription ($Subscription.ToString()) --only-show-errors 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousPreference }
    if ($exitCode -ne 0) {
        $details = $result | Out-String
        $failure = [InvalidOperationException]::new("Azure CLI failed deploying $Environment. $details")
        if ($details -match 'No available instances to satisfy this request|\b03029\b') {
            $failure.Data['HorizonCapacityUnavailable'] = $true
        }
        throw $failure
    }
    Get-VerifiedDeployment
}

switch ($Action) {
    'validate' {
        Invoke-AzureCli (@('deployment', 'sub', 'validate') + $deploymentArgs + @('--output', 'json'))
    }
    'preview' {
        Invoke-AzureCli (@('deployment', 'sub', 'what-if') + $deploymentArgs)
    }
    'deploy' {
        Deploy-Horizon
    }
    'verify' {
        Get-VerifiedDeployment
    }
    'recreate' {
        if (!$ApproveRecreate) {
            throw "Recreation deletes $groupName. Use -ApproveRecreate only for the standby environment."
        }
        $null = Get-VerifiedDeployment
        Invoke-AzureCli (@('deployment', 'sub', 'validate') + $deploymentArgs + @('--output', 'none'))
        Invoke-AzureCli @('group', 'delete', '--name', $groupName, '--yes')
        $exists = Invoke-AzureCli @('group', 'exists', '--name', $groupName, '--output', 'tsv')
        if ($exists -cne 'false') {
            throw "Azure did not confirm deletion of $groupName."
        }
        Write-Host "Confirmed $groupName was deleted."
        Deploy-Horizon
    }
}
