# An eleven-minute BranchLaunch demonstration

**Audience** · Cloud computing instructor assessing Task 17  
**Scenario** · Fieldwork Studio opens its Karachi workplace showroom, changes its campaign and recovers the hosting environment.

## Before class

Open the PowerPoint deck, the operations console, the customer storefront and the verification ledger. Prefer a previously captured genuine run for slow cloud operations. Keep each run's outputs together so a later verification cannot be mistaken for part of an earlier deployment. Screen-share the public console, not an Azure sign-in prompt, a customer record or a raw account dump.

Build and serve the production application from the repository root in PowerShell. Open the displayed URL in a browser.

```powershell
npm.cmd ci
npm.cmd run build
npm.cmd start
```

The default combined origin is `http://127.0.0.1:4173`. For development, keep the backend running and use the following command in another terminal. The Vite interface at `http://127.0.0.1:5173` forwards API requests to the backend.

```powershell
npm.cmd run dev
```

Use a dev-only Azure subscription context you have personally identified. Select an approved Linux F1 region from the preflight results. The commands below take their subscription ID from the selected account. Follow the actual returned URL when opening a deployed app.

```powershell
az login
az account list --query "[].{Name:name,Id:id}" --output table
$subscription = Read-Host 'Enter the intended Azure for Students subscription ID'
az account set --subscription $subscription
$location = Read-Host 'Enter an allowed Linux F1 Azure region'
$cloud = @{ Subscription = $subscription; Location = $location }
.\scripts\lifecycle.ps1 -Action preflight @cloud
.\scripts\lifecycle.ps1 -Action initial @cloud
.\scripts\lifecycle.ps1 -Action update @cloud
.\scripts\lifecycle.ps1 -Action idempotency -Campaign opening @cloud
```

Schedule recreation separately from the talk. After the operator has reviewed the target group and inventory, the following action takes the deliberate teardown/recovery path. Read and respond to the script's confirmation at that time. The exercise targets `rg-cc17-branchlaunch-dev`. Keep `rg-task6-student`, its VM and Logic Apps outside every command.

```powershell
.\scripts\lifecycle.ps1 -Action recreate -Campaign opening @cloud
```

## Run of show

| Elapsed | Show | What to say or inspect |
|---|---|---|
| 0:00–1:00 | Deck title and business problem | “The Karachi manager wants a working showroom today and a promotion tomorrow. Which of those changes require a new application release?” Introduce the branch, catalog and campaign. |
| 1:00–2:20 | Architecture and Bicep explorer | Open the entry point. Point to the group declaration, module scope and `plan.outputs.id`. Then show `sku.name: 'F1'`, HTTPS and the stable naming inputs. |
| 2:20–3:20 | Lifecycle lab and baseline | Trace validation, preview, deployment, publication and verification. Read the captured deployment name, timestamp, SKU and hostname if present. A compiled file and an unexecuted stage indicate local evidence only. |
| 3:20–4:30 | Customer storefront | Show the branch, campaign and an item from the catalog. In local storage mode submit a fictional inquiry. Show the receipt only after confirmation. On the default cloud configuration explain the disabled storage state. |
| 4:30–5:20 | Source-controlled change | Compare the baseline and opening parameters. Point out `campaignTitle`, `campaignAnnouncement` and `releaseLabel`. The app name, plan and build stay fixed. |
| 5:20–6:35 | What-if and deployment evidence | Show the captured ARM prediction for the same configuration. Explain any provider-default noise. Inspect the actual update result and compare the before/after resource identifiers. |
| 6:35–7:35 | Configuration propagation | Open the returned HTTPS app's `/api/config` and refresh the storefront. Read the new campaign aloud. If only the local service is available, identify the local hostname on screen. |
| 7:35–8:35 | Runtime and governance | Take a fresh health sample, read the observed time and latency, then show the source for the cost classification and tags. Explain when counters reset and which values require Azure verification. |
| 8:35–9:50 | Recovery | Replay three observations from the same drill. First the final pre-deletion inventory, then confirmed group absence, then the new deployment and successful post-recovery HTTP check. Compare the campaign and SKU. |
| 9:50–11:00 | Evidence ledger and conclusion | Report actual tests and cloud operations against the four assignment rows. Compare the measured interruption to a business RTO only if one has been set. Ask what must be restored separately to recover customer inquiries. |

## Useful read-only checks

```powershell
Invoke-RestMethod http://127.0.0.1:4173/api/config
Invoke-RestMethod http://127.0.0.1:4173/api/health
Get-ChildItem evidence/tests
Get-ChildItem evidence/runs -Recurse -File -ErrorAction SilentlyContinue
git diff --no-index -- infra/parameters/dev.json infra/parameters/dev.opening.json
```

The last command returns exit code 1 when the two files differ. Use the repository readme for a fresh cloud run and its options. [Runbook](../README.md)

## If Azure is unavailable during class

Use the local storefront for the business workflow and the source-controlled parameter diff for the change proposal. Replay an Azure stage only when its evidence includes an actual deployment outcome. Leave unexecuted stages marked pending and name the blocker in the ledger. An endpoint screenshot establishes the displayed campaign on the photographed host. A separate ARM readback establishes the configuration applied in Azure. [Verification ledger](COMPLIANCE.md)
