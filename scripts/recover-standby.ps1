<#
.SYNOPSIS
Restores an unavailable standby from a saved release and tries approved Linux F1 regions on a capacity conflict.

.DESCRIPTION
The packaged region is attempted twice. If Azure still reports unavailable App Service capacity, the script
tries other policy-approved Linux F1 regions one at a time. It publishes the replacement URL only after
the saved app build passes its direct health check. The active route stays on the other app.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('blue', 'green')]
    [string]$Environment,

    [Parameter(Mandatory)]
    [ValidatePattern('\Av[0-9]+(\.[0-9]+){0,2}\z')]
    [string]$Version,

    [Parameter(Mandatory)]
    [guid]$Subscription
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'routing.ps1')

$Environment = $Environment.ToLowerInvariant()
$Version = $Version.ToLowerInvariant()
$root = Split-Path -Parent $PSScriptRoot
$releaseName = "horizon-ai-$Version"
$releasePath = Join-Path $root "build/$releaseName"
$snapshot = Join-Path $releasePath 'infra'
$template = Join-Path $snapshot 'main.bicep'
$zip = Join-Path $releasePath "$releaseName.zip"
$routePath = Join-Path $root 'router/route.json'
$upstreamPath = Join-Path $root 'router/upstreams.json'
$parameterFile = Join-Path $snapshot "parameters/$Environment.json"
$routerHealthUrl = 'http://127.0.0.1:8080/health'
foreach ($file in @($zip, $template, $parameterFile)) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing saved release file $file." }
}
$inputs = (Get-Content -LiteralPath $parameterFile -Raw | ConvertFrom-Json).parameters
$primary = $inputs.location.value
if ($inputs.environment.value -cne $Environment -or $primary -cnotmatch '\A[a-z0-9]+\z') {
    throw 'The saved parameter file must identify the selected standby and its Azure region.'
}
$az = Get-Command az -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (!$az) { throw 'Azure CLI is required. Sign in with az login.' }

function Invoke-RecoveryAzure([string[]]$Arguments) {
    & $az.Source @Arguments --subscription ($Subscription.ToString()) --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI failed while running $(($Arguments | Select-Object -First 3) -join ' ')."
    }
}

function Get-ApprovedF1Regions {
    # An F1 listing describes service availability. The subscription policy restricts where we may try it.
    $policyJson = Invoke-RecoveryAzure @('policy', 'assignment', 'list', '--scope', "/subscriptions/$Subscription",
        '--disable-scope-strict-match', '--query', '[].{label:displayName,mode:enforcementMode,parameters:parameters}', '--output', 'json')
    $policies = $policyJson | Out-String | ConvertFrom-Json
    $allowed = $null
    foreach ($policy in $policies) {
        if ($policy.mode -eq 'DoNotEnforce' -or $policy.label -notmatch 'allowed.*(region|location)' -or !$policy.parameters) { continue }
        foreach ($parameter in $policy.parameters.PSObject.Properties) {
            if ($parameter.Name -notmatch 'region|location' -or $parameter.Value.value -isnot [array]) { continue }
            $regions = @($parameter.Value.value | ForEach-Object { ($_ -replace '[^a-zA-Z0-9]', '').ToLowerInvariant() })
            $allowed = if ($null -eq $allowed) { ,$regions } else { ,@($allowed | Where-Object { $_ -in $regions }) }
        }
    }
    if (!$allowed) { throw 'Could not determine an explicit list of permitted Azure regions from the subscription policy.' }
    $locationJson = Invoke-RecoveryAzure @('appservice', 'list-locations', '--sku', 'F1', '--linux-workers-enabled', '--query', '[].name', '--output', 'json')
    $locations = $locationJson | Out-String | ConvertFrom-Json
    $linuxF1 = @($locations | ForEach-Object { ($_ -replace '[^a-zA-Z0-9]', '').ToLowerInvariant() })
    $allowed | Where-Object { $_ -in $linuxF1 } | Select-Object -Unique
}

$runtime = Join-Path $root '.runtime'
$null = New-Item -ItemType Directory -Path $runtime -Force
$lock = [IO.File]::Open((Join-Path $runtime 'release.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    $httpClient = New-HorizonHealthClient
    try {
        $route = Read-HorizonRoute $routePath
        if (Test-HorizonRecoveryActive $route) { throw 'Restore the primary route before running standby allocation recovery.' }
        if ($route.activeEnvironment -ceq $Environment) { throw "The $Environment app is live. Recovery may only modify standby." }
        $null = Wait-HorizonHealth -Client $httpClient -Url $routerHealthUrl -ExpectedEnvironment $route.activeEnvironment -Attempts 1
        $upstreams = Get-Content -LiteralPath $upstreamPath -Raw | ConvertFrom-Json
        $oldOrigin = [uri]$upstreams.$Environment
        $currentHealth = $null
        try {
            $currentHealth = Wait-HorizonHealth -Client $httpClient -Url "$($oldOrigin.AbsoluteUri.TrimEnd('/'))/health" -ExpectedEnvironment $Environment -Attempts 1
        } catch { Write-Verbose $_.Exception.Message }
        if ($currentHealth) {
            if ($currentHealth.version -cne $Version) {
                throw "$Environment is healthy on $($currentHealth.version). Use release.ps1 for a planned version change."
            }
            Write-Host "$Environment $Version is already healthy. No recovery was needed."
            return
        }

        $registeredGroup = Get-HorizonGroupName $Environment (Get-HorizonRegionalLocation $upstreamPath $Environment)
        $groupExists = Invoke-RecoveryAzure @('group', 'exists', '--name', $registeredGroup, '--output', 'tsv')
        if ($groupExists -eq 'true') {
            $siteJson = Invoke-RecoveryAzure @('webapp', 'list', '--resource-group', $registeredGroup,
                '--query', '[].{host:defaultHostName,state:state}', '--output', 'json')
            $sites = $siteJson | Out-String | ConvertFrom-Json
            if ($sites | Where-Object { $_.host -ieq $oldOrigin.Host -and $_.state -eq 'QuotaExceeded' }) {
                throw 'Azure reports QuotaExceeded on the standby Web App. Check its quota reset and health before retrying.'
            }
        }

        $approvedRegions = @(Get-ApprovedF1Regions)
        if ($primary -notin $approvedRegions) { throw "The packaged region $primary is not approved for Linux F1 in this subscription." }
        $attempts = @($primary, $primary) + @($approvedRegions | Where-Object { $_ -cne $primary })
        $deployment = $null
        for ($index = 0; $index -lt $attempts.Count; $index++) {
            $region = $attempts[$index]
            $alternate = $region -cne $primary
            Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
            Write-Host "Trying $Environment F1 in $region."
            try {
                $deployment = & (Join-Path $PSScriptRoot 'lifecycle.ps1') -Action deploy -Environment $Environment `
                    -Subscription $Subscription -InfrastructurePath $snapshot -ReleaseVersion $Version -DeploymentRegion $region -RegionalRecovery:$alternate
                break
            } catch {
                if (!$_.Exception.Data['HorizonCapacityUnavailable']) { throw }
                Write-Host "Azure reported no F1 capacity for this attempt in $region."
                if ($index -eq 0) { Start-Sleep -Seconds 30 }
            }
        }
        if (!$deployment) { throw "No standby could be allocated in the approved Linux F1 regions after trying $($attempts -join ', ')." }
        if ($deployment.Environment -cne $Environment -or $deployment.Release -cne $Version -or $deployment.Sku -cne 'F1') {
            throw 'Azure returned an unexpected deployment. The router configuration was not changed.'
        }

        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route
        $null = Invoke-RecoveryAzure @('webapp', 'deploy', '--resource-group', $deployment.ResourceGroup, '--name', $deployment.WebApp,
            '--src-path', $zip, '--type', 'zip', '--output', 'none')
        $null = Wait-HorizonHealth -Client $httpClient -Url "$($deployment.Url.TrimEnd('/'))/health" `
            -ExpectedEnvironment $Environment -ExpectedVersion $Version
        Confirm-HorizonRoute -Path $routePath -ExpectedRoute $route

        # Commit the verified endpoint and its resource identity together. The live route keeps its current color.
        $next = $upstreams | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $next | Add-Member -NotePropertyName $Environment -NotePropertyValue $deployment.Url -Force
        if (!$next.PSObject.Properties['locations'] -or !$next.locations) {
            $next | Add-Member -NotePropertyName locations -NotePropertyValue ([pscustomobject]@{}) -Force
        }
        $next.locations | Add-Member -NotePropertyName $Environment -NotePropertyValue $region -Force
        if (!$next.PSObject.Properties['regions'] -or !$next.regions) {
            $next | Add-Member -NotePropertyName regions -NotePropertyValue ([pscustomobject]@{}) -Force
        }
        if ($alternate) {
            $next.regions | Add-Member -NotePropertyName $Environment -NotePropertyValue $region -Force
        } else {
            $next.regions.PSObject.Properties.Remove($Environment)
        }
        Set-HorizonJsonRecord -Path $upstreamPath -Expected $upstreams -Next $next
        [pscustomobject]@{
            Environment = $Environment
            Region = $region
            Version = $Version
            ResourceGroup = $deployment.ResourceGroup
            Url = $deployment.Url
            ActiveEnvironment = $route.activeEnvironment
        }
    }
    finally { $httpClient.Dispose() }
}
finally { $lock.Dispose() }
