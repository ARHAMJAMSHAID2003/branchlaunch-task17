# Restore a private inquiry backup

## Executed local recovery

Run the isolated synthetic drill from the repository root after installing the application dependencies.

```powershell
node docs/inquiry-recovery.mjs
```

At `2026-11-29T15:31:30.226Z` the actual inquiry API accepted two synthetic records. The drill stopped the server, backed up both records, restored them to a new empty directory, then verified both original receipt IDs and both SHA-256 hashes. The process exited 0. Each invocation uses a new temporary directory and reports its location. It leaves existing application data untouched. This verifies the local file store. [Runnable experiment](inquiry-recovery.mjs)

## Optional Azure Blob exercise

This optional exercise tests the inquiry records independently of the Task 17 hosting drill. Use synthetic submissions and an operator-approved private storage account outside `rg-cc17-branchlaunch-dev`. The hosting exercise can be completed with cloud inquiry storage disabled. Blob storage capacity, transactions, retention and possible transfer charges apply to this exercise.

## Set up the exercise

Use an existing source container holding only the application's UUID-named JSON records and a separate empty, private restore container in the same approved account. The user running the drill needs read access to the source and data write access to the destination. Use an encrypted private directory outside the project for the backup. Quiesce the synthetic source for the drill so the file list describes one consistent dataset. Keep the application's active container setting pointed at the original source.

The following PowerShell block downloads the records, writes a SHA-256 manifest, uploads them to the separate container with overwrite disabled and downloads the restored objects for a byte-for-byte check. The source container receives no writes. Print the final receipt for the private recovery record. Do not publish the backup or filenames in the dashboard. [Azure CLI Blob commands](https://learn.microsoft.com/en-us/cli/azure/storage/blob?view=azure-cli-latest)

```powershell
$ErrorActionPreference = 'Stop'
$storageAccount = Read-Host 'Approved storage account for the synthetic exercise'
$sourceContainer = Read-Host 'Source container holding only synthetic inquiry records'
$restoreContainer = Read-Host 'Separate empty private container for restoration'
$privateFolder = (Resolve-Path -LiteralPath (Read-Host 'Existing encrypted private backup directory')).Path
if ($restoreContainer -eq $sourceContainer) { throw 'Use separate containers.' }

function StorageCommand([string[]]$Arguments) {
    $value = az storage @Arguments --account-name $storageAccount --auth-mode login --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw 'Azure storage command failed.' }
    return $value
}

foreach ($container in @($sourceContainer, $restoreContainer)) {
    $access = StorageCommand @('container','show','-n',$container,'--query','properties.publicAccess','-o','tsv')
    if ($access -and $access -notin @('off','None')) { throw 'Both containers must be private.' }
}

function BlobNames($container) {
    StorageCommand @('blob','list','--container-name',$container,'--num-results','*','--query','[].name','-o','tsv')
}

$original = @(BlobNames $sourceContainer | Sort-Object)
if ($original.Count -eq 0) { throw 'Seed synthetic records before the drill.' }
if (@(BlobNames $restoreContainer).Count -ne 0) { throw 'The destination must be empty.' }
foreach ($name in $original) {
    if ($name -notmatch '^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}\.json$') {
        throw 'The source includes objects outside the inquiry record format.'
    }
}

$started = [DateTime]::UtcNow
$runFolder = New-Item -ItemType Directory -Path (Join-Path $privateFolder ([guid]::NewGuid().ToString()))
$backup = (New-Item -ItemType Directory -Path (Join-Path $runFolder.FullName 'backup')).FullName
$readback = (New-Item -ItemType Directory -Path (Join-Path $runFolder.FullName 'readback')).FullName

StorageCommand @('blob','download-batch','-s',$sourceContainer,'-d',$backup,'-o','none')
$downloaded = @(Get-ChildItem -LiteralPath $backup -File | Sort-Object Name)
if (@(Compare-Object $original @($downloaded.Name)).Count -gt 0) { throw 'Backup object list differs.' }
$manifest = @($downloaded | ForEach-Object {
    [pscustomobject]@{ name = $_.Name; sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash }
})
ConvertTo-Json -InputObject $manifest | Set-Content -Encoding utf8 -LiteralPath (Join-Path $runFolder.FullName 'sha256.json')

StorageCommand @('blob','upload-batch','-s',$backup,'-d',$restoreContainer,'--overwrite','false','-o','none')
StorageCommand @('blob','download-batch','-s',$restoreContainer,'-d',$readback,'-o','none')
$restored = @(Get-ChildItem -LiteralPath $readback -File | Sort-Object Name)
if (@(Compare-Object $original @($restored.Name)).Count -gt 0) { throw 'Restored object list differs.' }
foreach ($file in $manifest) {
    $actual = Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $readback $file.name)
    if ($actual.Hash -cne $file.sha256) { throw 'Restored content differs from its backup.' }
}

[pscustomobject]@{
    completedUtc = [DateTime]::UtcNow.ToString('o')
    verifiedRecords = $manifest.Count
    elapsedSeconds = [math]::Round(([DateTime]::UtcNow - $started).TotalSeconds, 2)
    verification = 'Restored object names and all SHA-256 hashes matched.'
}
```

A failed transfer may leave a partial copy in the isolated destination. Preserve the source and backup, record the failing step and use a fresh empty destination to repeat the drill. This exercise compares the recoverable record bytes. Before any cutover, verify account policy, access assignments and access from the application identity. Retain or dispose of the isolated copies according to the approved retention period.
