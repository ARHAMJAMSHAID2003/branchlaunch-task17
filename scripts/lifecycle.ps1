[CmdletBinding()]
param(
  [Parameter(Mandatory)][ValidateSet('preflight','validate','preview','deploy','publish','verify','initial','update','idempotency','destroy','recreate','drift')][string]$Action,
  [Parameter(Mandatory)][guid]$Subscription,
  [ValidatePattern('^[a-z0-9]+$')][string]$Location='eastus',
  [ValidateSet('launch','opening')][string]$Campaign='launch',
  [ValidatePattern('^[a-z0-9-]{1,16}$')][string]$NameInstance='primary',
  [ValidatePattern('^$|^https://[a-z0-9]{3,24}\.blob\.core\.windows\.net/[a-z0-9-]{3,63}$')][string]$InquiryBlobUrl='',
  [switch]$ApproveDrift
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$env:PYTHONIOENCODING='utf-8'
$root=Split-Path -Parent $PSScriptRoot
Push-Location $root
$rg='rg-cc17-branchlaunch-dev'
$run=[DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6)
$deployment="bl-dev-$run"
$dir=Join-Path $root "evidence/runs/$run"
$public=Join-Path $root 'evidence/public.json'
$lock=$null
$script:outputs=$null
$script:events=@()
function Save-Json($Path,$Value) {
  $temp=$Path+'.tmp'
  [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject $Value -Depth 60),[Text.UTF8Encoding]::new($false))
  if([IO.File]::Exists($Path)){[IO.File]::Replace($temp,$Path,[System.Management.Automation.Language.NullString]::Value)}else{[IO.File]::Move($temp,$Path)}
}
function Invoke-AzureCli([string[]]$Arguments) {
  $result=& $script:cli @Arguments --only-show-errors --output json
  if($LASTEXITCODE -ne 0){throw "Azure CLI failed during $($Arguments[0..1] -join ' '). See the Azure error above."}
  if($null -ne $result){
    $parsed=($result -join [Environment]::NewLine) | ConvertFrom-Json
    foreach($item in $parsed){Write-Output $item}
  }
}
function Call-Az([string[]]$Arguments){Invoke-AzureCli ($Arguments+@('--subscription',$Subscription.ToString()))}
function Event($Stage,$Command,$Summary,$Started,$Facts=@{}) {
  $entry=[ordered]@{stage=$Stage;command=$Command;summary=$Summary;at=[datetime]::UtcNow.ToString('o');run=$run;deployment=$script:recordName;seconds=[math]::Round(([datetime]::UtcNow-$Started).TotalSeconds,2);facts=$Facts}
  $script:events=@($script:events)+@($entry)
  Save-Json $public @{events=$script:events}
  Save-Json (Join-Path $dir ("{0:D2}-{1}.json" -f $script:events.Count,$Stage)) $entry
  Write-Host "$Stage - $Summary"
}
function Select-Configuration([string]$Version) {
  $filename=if($Version -eq 'opening'){'dev.opening.json'}else{'dev.json'}
  $script:paramFile="infra/parameters/$filename"
  $script:desired=(Get-Content -Raw -Encoding UTF8 $script:paramFile|ConvertFrom-Json).parameters
  $script:templateArgs=@('--location',$Location,'--template-file','infra/main.bicep','--parameters',('@'+$script:paramFile),"location=$Location","nameInstance=$NameInstance","inquiryBlobUrl=$InquiryBlobUrl")
}
function Check-Inventory {
  $group=Call-Az @('group','show','-n',$rg)
  if($group.name -cne $rg -or $group.tags.project -cne 'BranchLaunch' -or $group.tags.managedBy -cne 'Bicep' -or $group.tags.environment -cne 'dev'){throw 'Unexpected group ownership.'}
  $inventory=@(Call-Az @('resource','list','-g',$rg))
  $allowed=@($script:outputs.planId.value,$script:outputs.appId.value)
  foreach($item in $inventory){
    if($item.id -notin $allowed -or $item.tags.project -cne 'BranchLaunch' -or $item.tags.environment -cne 'dev' -or $item.tags.managedBy -cne 'Bicep'){throw "Unexpected resource in dedicated group: $($item.name)."}
  }
  if($inventory.Count -ne 2){throw 'Expected exactly the F1 plan and web app. Inspect partial deployments before continuing.'}
  $app=Call-Az @('webapp','show','-g',$rg,'-n',$script:outputs.appNameOut.value)
  if(@(Call-Az @('webapp','deployment','slot','list','-g',$rg,'-n',$app.name)).Count -gt 0){throw 'Unexpected deployment slot.'}
  if(@($app.hostNames | Where-Object {$_ -ne $app.defaultHostName}).Count -gt 0){throw 'Unexpected custom hostname.'}
  $plan=Call-Az @('appservice','plan','show','-g',$rg,'-n',$script:outputs.planName.value)
  $sites=Call-Az @('rest','--method','get','--url',("https://management.azure.com"+$plan.id+"/sites?api-version=2024-04-01"))
  if($plan.sku.name -ne 'F1' -or @($sites.value).Count -ne 1 -or $sites.value[0].id -ne $app.id){throw 'Unexpected plan tier or hosted sites.'}
  Save-Json (Join-Path $dir 'inventory.json') $inventory
}
function Resolve-Existing {
  $history=@(Call-Az @('deployment','sub','list','--query',"[?starts_with(name, 'bl-dev-') && properties.provisioningState=='Succeeded'].{name:name,at:properties.timestamp} | sort_by(@, &at) | reverse(@)"))
  foreach($record in $history){
    $d=Call-Az @('deployment','sub','show','-n',$record.name)
    $o=$d.properties.outputs
    if($o -and $o.PSObject.Properties['groupId'] -and $o.groupId.value -eq "/subscriptions/$Subscription/resourceGroups/$rg"){
      $script:outputs=$o
      $script:recordName=$record.name
      Check-Inventory
      return
    }
  }
  throw 'Group already exists without a matching successful BranchLaunch subscription deployment. Inspect ownership before continuing.'
}
function Preflight {
  $t=[datetime]::UtcNow
  $account=Invoke-AzureCli @('account','show')
  if($account.id -ne $Subscription.ToString() -or $account.state -ne 'Enabled'){throw 'Select the intended enabled subscription with az account set first.'}
  foreach($provider in @('Microsoft.Web','Microsoft.Resources')){
    $providerState=Call-Az @('provider','show','-n',$provider,'--query','registrationState')
    if($providerState -ne 'Registered'){throw "Register $provider in this subscription first."}
  }
  $version=& $script:cli bicep version
  if($LASTEXITCODE -ne 0){throw 'Install Bicep with az bicep install.'}
  $regions=@(Call-Az @('appservice','list-locations','--sku','F1','--linux-workers-enabled','--query','[].name'))
  if($Location -notin @($regions | ForEach-Object {($_ -replace '\s','').ToLowerInvariant()})){throw "F1 Linux not offered here. Returned F1 locations: $($regions -join ', ')."}
  $runtime=@(Call-Az @('webapp','list-runtimes','--os','linux'))
  if('NODE:24-lts' -notin $runtime){throw 'Linux Node 24 LTS is unavailable.'}
  try { $usage=Call-Az @('rest','--method','get','--url',"https://management.azure.com/subscriptions/$Subscription/providers/Microsoft.Web/locations/$Location/usages?api-version=2025-05-01") } catch { Write-Warning "Regional usage API unavailable. ARM validation will check deployment quota."; $usage=@{value=@();status="unavailable"} }
  Save-Json (Join-Path $dir 'regional-usage.json') $usage
  $exists=Call-Az @('group','exists','-n',$rg)
  if($exists){Resolve-Existing}else{
    foreach($q in $usage.value){if($q.name.value -match '^Free($|VMs?$)|^F1$' -and $q.limit -ge 0 -and $q.currentValue -ge $q.limit){throw 'Regional Free quota is exhausted. Select another listed F1 region.'}}
  }
  Event 'preflight' 'az account show / az appservice list-locations / az webapp list-runtimes' "Selected subscription checked. Linux F1 and Node 24 listed in $Location. ARM validation checks deployment restrictions." $t @{region=$Location;bicep=($version -join ' ')}
}
function Validate-Infra {
  $t=[datetime]::UtcNow
  & $script:cli bicep lint --file infra/main.bicep
  if($LASTEXITCODE -ne 0){throw 'Bicep lint failed.'}
  & $script:cli bicep build --file infra/main.bicep --outfile (Join-Path $dir 'compiled.json')
  if($LASTEXITCODE -ne 0){throw 'Bicep compile failed.'}
  $result=Call-Az (@('deployment','sub','validate','-n',$deployment)+$script:templateArgs)
  Save-Json (Join-Path $dir 'validation.json') $result
  Event 'validate' 'az deployment sub validate' 'ARM accepted the subscription template and parameters.' $t
}
function Preview {
  $t=[datetime]::UtcNow
  $result=Call-Az (@('deployment','sub','what-if','-n',$deployment,'--no-pretty-print')+$script:templateArgs)
  Save-Json (Join-Path $dir 'what-if.json') $result
  $changes=@($result.changes | ForEach-Object { @{type=$_.changeType;name=($_.resourceId -split '/')[-1]} })
  Event 'preview' 'az deployment sub what-if --no-pretty-print' 'Azure returned a deployment prediction.' $t @{changes=$changes}
}
function Deploy($Stage='deploy'){
  $t=[datetime]::UtcNow
  $d=Call-Az (@('deployment','sub','create','-n',$deployment)+$script:templateArgs)
  if($d.properties.provisioningState -ne 'Succeeded'){throw 'ARM deployment did not succeed.'}
  $script:outputs=$d.properties.outputs
  $script:recordName=$d.name
  Save-Json (Join-Path $dir 'deployment.json') $d
  Event $Stage 'az deployment sub create' 'Subscription deployment succeeded.' $t @{group=$rg;app=$script:outputs.appNameOut.value}
}
function Publish {
  $t=[datetime]::UtcNow
  $npm=if($env:OS -eq 'Windows_NT'){'npm.cmd'}else{'npm'}
  & $npm run package
  if($LASTEXITCODE -ne 0){throw 'Application build or packaging failed.'}
  $result=Call-Az @('webapp','deploy','-g',$rg,'-n',$script:outputs.appNameOut.value,'--src-path','build/branchlaunch.zip','--type','zip')
  Save-Json (Join-Path $dir 'publication.json') $result
  Event 'publish' 'az webapp deploy --type zip' 'Published the bundled Node server and React application.' $t
}
function Verify($Label='verify') {
  $t=[datetime]::UtcNow
  Check-Inventory
  $o=$script:outputs
  $plan=Call-Az @('appservice','plan','show','-g',$rg,'-n',$o.planName.value)
  $app=Call-Az @('webapp','show','-g',$rg,'-n',$o.appNameOut.value)
  $site=Call-Az @('webapp','config','show','-g',$rg,'-n',$app.name)
  $token=Call-Az @('account','get-access-token','--resource','https://management.azure.com/')
  $settingsUri="https://management.azure.com"+$o.appId.value+"/config/appsettings/list?api-version=2024-04-01"
  $response=Invoke-WebRequest -UseBasicParsing -Method Post -Uri $settingsUri -Headers @{Authorization=('Bearer '+$token.accessToken)}
  $settings=[Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray()) | ConvertFrom-Json
  $expected=$script:desired
  $group=Call-Az @('group','show','-n',$rg)
  $tags=@{project='BranchLaunch';environment='dev';managedBy='Bicep';release=$expected.releaseLabel.value;costCenter=$expected.costCenter.value;owner=$expected.owner.value;businessUnit=$expected.businessUnit.value}
  foreach($resource in @($group,$app,$plan)){foreach($key in $tags.Keys){if($resource.tags.$key -cne $tags[$key]){throw "Tag mismatch: $key"}}}
  if($plan.sku.name -ne 'F1' -or $plan.kind -notmatch 'linux' -or !$app.httpsOnly -or $site.minTlsVersion -ne '1.2' -or $site.alwaysOn -or $site.ftpsState -ne 'Disabled' -or $site.linuxFxVersion -ne 'NODE|24-lts' -or ($plan.id -notin @($app.PSObject.Properties | Where-Object Name -in @('serverFarmId','appServicePlanId') | ForEach-Object Value)) -or $settings.properties.CAMPAIGN_TITLE -cne $expected.campaignTitle.value){throw ("Hosting mismatch: sku={0}, kind={1}, HTTPS={2}, TLS={3}, alwaysOn={4}, FTP={5}, runtime={6}, plan matches={7}, ARM campaign bytes={8}, desired bytes={9}" -f $plan.sku.name,$plan.kind,$app.httpsOnly,$site.minTlsVersion,$site.alwaysOn,$site.ftpsState,$site.linuxFxVersion,($plan.id -in @($app.PSObject.Properties | Where-Object Name -in @('serverFarmId','appServicePlanId') | ForEach-Object Value)),[bitconverter]::ToString([text.encoding]::UTF8.GetBytes($settings.properties.CAMPAIGN_TITLE)),[bitconverter]::ToString([text.encoding]::UTF8.GetBytes($expected.campaignTitle.value)))}
  $url=$o.publicUrl.value
  $ok=$false
  for($i=0;$i -lt 18;$i++){try{
    $cfg=Invoke-RestMethod "$url/api/config" -TimeoutSec 15
    $health=Invoke-RestMethod "$url/api/health" -TimeoutSec 15
    $page=Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 15
    if($health.status -eq 'ok' -and $page.Content -match 'id="root"' -and $cfg.hosting -eq 'Azure App Service' -and $cfg.campaign -ceq $expected.campaignTitle.value -and $cfg.announcement -ceq $expected.campaignAnnouncement.value -and $cfg.branch -ceq $expected.branchName.value -and $cfg.version -ceq $expected.appVersion.value){$ok=$true;break}
  }catch{Write-Verbose 'Waiting for HTTPS readiness.'};Start-Sleep -Seconds 5}
  if(!$ok){throw 'HTTPS application or configuration verification timed out.'}
  & node scripts/check-live.mjs $url $cfg.campaign (Join-Path $dir "$Label-storefront.png") | Out-Host
  if($LASTEXITCODE -ne 0){throw 'Live browser verification failed. Check browser availability and the rendered campaign.'}
  $state=[ordered]@{appId=$app.id;planId=$plan.id;groupId=$group.id;url=$url;tier=$plan.sku.name;region=$Location;branch=$cfg.branch;campaign=$cfg.campaign;announcement=$cfg.announcement;version=$cfg.version;tags=$tags;https=$app.httpsOnly;tls=$site.minTlsVersion;runtime=$site.linuxFxVersion}
  Save-Json (Join-Path $dir "$Label-state.json") $state
  Event $Label 'az webapp show / az appservice plan show / GET /api/config / GET /api/health' 'Verified two resources, F1 Linux hosting, tags, HTTPS and business configuration.' $t @{tier='F1';region=$Location;count=2;url=$url;tags=$tags;campaign=$cfg.campaign;branch=$cfg.branch;app=$app.name;plan=$plan.name;group=$rg}
  return $state
}
function Check-Matching($Before,$After){
  foreach($key in $Before.Keys){if((ConvertTo-Json $Before[$key] -Compress) -cne (ConvertTo-Json $After[$key] -Compress)){throw "Configuration mismatch after operation: $key"}}
}
function Remove-Dedicated {
  $t=[datetime]::UtcNow
  Check-Inventory
  Write-Host "Verified $rg contains only $($script:outputs.planName.value) and $($script:outputs.appNameOut.value). Evidence: $dir"
  $reply=Read-Host "To delete this group in subscription $Subscription type DELETE $rg"
  if($reply -cne "DELETE $rg"){throw 'Deletion was not confirmed.'}
  Check-Inventory
  Call-Az @('group','delete','-n',$rg,'--yes') | Out-Null
  if((Call-Az @('group','exists','-n',$rg)) -ne $false){throw 'Group absence was not confirmed.'}
  Event 'delete' 'az group delete / az group exists' 'Explicitly approved deletion completed. Azure confirmed group absence.' $t @{group=$rg}
  $script:outputs=$null
}
try {
  [IO.Directory]::CreateDirectory($dir)|Out-Null
  $lock=[IO.File]::Open((Join-Path $root 'evidence/lifecycle.lock'),'OpenOrCreate','ReadWrite','None')
  $script:recordName=$null
    $azCommand=Get-Command az -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if($azCommand){$script:cli=$azCommand.Source}
  elseif(Test-Path '.tools/azure-cli/bin/az.cmd'){$script:cli=(Resolve-Path '.tools/azure-cli/bin/az.cmd').Path}
  else{throw 'Azure CLI missing. Install Azure CLI and sign in with az login.'}
  if(Test-Path '.tools/bicep.exe'){
    $env:PATH=(Resolve-Path '.tools').Path+[IO.Path]::PathSeparator+$env:PATH
    $env:AZURE_BICEP_USE_BINARY_FROM_PATH='true'
    $env:AZURE_BICEP_CHECK_VERSION='false'
  }
  # Keep the local public timeline bound to one subscription and group.
  $scopeFile=Join-Path $root 'evidence/runs/scope.txt'
  if((Test-Path $scopeFile) -and (Get-Content -Raw $scopeFile).Trim() -ne $Subscription.ToString()){throw 'Use a separate checkout for a different subscription.'}
  [IO.File]::WriteAllText($scopeFile,$Subscription.ToString())
  if(Test-Path $public){$script:events=@((Get-Content -Raw -Encoding UTF8 $public|ConvertFrom-Json).events)}
  Select-Configuration $Campaign
  Preflight
  if($Action -in @('publish','verify','update','idempotency','drift','recreate','destroy') -and !$script:outputs){throw 'No existing verified project deployment.'}
  switch($Action) {
    preflight {}
    validate {Validate-Infra}
    preview {Preview}
    deploy {Validate-Infra;Preview;Deploy}
    publish {Publish}
    verify {$null=Verify}
    initial {Validate-Infra;Preview;Deploy;Publish;$null=Verify}
    update {
      Select-Configuration 'launch';$before=Verify 'before-update'
      Select-Configuration 'opening';Validate-Infra;Preview;Deploy 'update';$after=Verify
      foreach($key in @('groupId','appId','planId')){if($before[$key] -ne $after[$key]){throw 'Resource identity changed during update.'}}
      Event 'updated' 'Compare IDs, release tag and live campaign' 'Original resource IDs retained and opening campaign verified.' ([datetime]::UtcNow) @{before=$before.campaign;after=$after.campaign}
    }
    idempotency {
      $before=Verify 'before-repeat';Preview;Deploy;$after=Verify;Check-Matching $before $after
      Event 'idempotency' 'Compare verified states' 'Resource IDs, inventory and intended configuration matched.' ([datetime]::UtcNow)
    }
    destroy {$null=Verify 'before-delete';Remove-Dedicated}
    recreate {
      $before=Verify 'before-delete';Remove-Dedicated;$t=[datetime]::UtcNow
      Validate-Infra;Preview;Deploy;Publish;$after=Verify 'after-recreate';Check-Matching $before $after
      Event 'recreate' 'Compare pre-deletion and recovered state' 'Group absence, redeployment, matching configuration and live HTTPS verified.' $t @{campaign=$after.campaign}
    }
    drift {
      if(!$ApproveDrift){throw 'Supply -ApproveDrift to change the release tag on this project web app.'}
      $before=Verify 'before-drift'
      Call-Az @('tag','update','--resource-id',$before.appId,'--operation','Merge','--tags','release=drift-demo')|Out-Null
      try {Preview} finally {Deploy}
      $after=Verify;Check-Matching $before $after
      Event 'drift' 'az tag update / what-if / redeploy' 'Verified restoration of the source-controlled release tag.' ([datetime]::UtcNow)
    }
  }
  Write-Host "Evidence directory: $dir"
}finally{if($lock){$lock.Dispose()};Pop-Location}
