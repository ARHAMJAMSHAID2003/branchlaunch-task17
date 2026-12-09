# Local infrastructure toolchain audit

Audit started on 29 November 2026 in the supplied Windows PowerShell workspace. All Azure operations recorded in this file are read-only.

| Check | Method | Observed result |
| --- | --- | --- |
| Assignment | Extract text from physical page 6 of `final project task list CC.pdf` with Python `pypdf` | Task 17 requires an F1 plan and web app, deployment with Azure CLI or PowerShell, a changed setting and redeployment, then resource group deletion and recreation from the same template. |
| Existing executable discovery | `Get-Command az,bicep -ErrorAction SilentlyContinue` | Neither command was on PATH. The standard 32-bit and 64-bit Azure CLI installation directories and the user's Bicep bin directory had no matching installation. |

The official Azure CLI ZIP distribution supports a workspace-local installation on Windows. The corresponding Microsoft documentation identifies the download host and `bin/az.cmd` entry point. [Microsoft installation instructions](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli-windows?tabs=azure-cli#zip-package)

## Bicep compilation and inspection

Downloaded the standalone Windows x64 compiler from Microsoft's Azure/bicep release. Windows Authenticode returned `Valid` and identified Microsoft Corporation as the signer. The executable SHA-256 was `ACFFF0453C9BCF442AA97103ACBCD845EF366634E6EA2A2BA5734514409CE9C3`. [Bicep installation](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install)

```powershell
& .\.tools\bicep.exe --version
& .\.tools\bicep.exe lint infra/main.bicep
& .\.tools\bicep.exe build infra/main.bicep --outfile .tools/compiled.json
```

The compiler reported `Bicep CLI version 0.49.2 (b34271ac51)`. Both lint and build exited 0 with zero diagnostics. The compiled ARM JSON SHA-256 at this check was `58CD60E555FB97F429C2BC94778B73B521FB75BFE4DC8FE8E83622BEDD831CD7`.

An independent Python check parsed the compiler output and all four ARM parameter files. It passed these assertions on 29 November 2026.

| Check | Verified in the compiled artifact |
| --- | --- |
| Scope and dependencies | Subscription deployment schema; a resource group; a group-scoped nested plan deployment; a web app module depending on the plan module. |
| Hosting | Linux server farm using F1 / Free, and a site bound to its plan ID. |
| Security and runtime | HTTPS-only, common TLS minimum for site and SCM, allowed TLS 1.2/1.3, Node 24 LTS, Always On off, FTP disabled, and FTP/SCM basic credentials disabled. |
| Governance | Group, plan and site specify tags. The top-level tag object contains project, environment, owner, costCenter, managedBy and businessUnit. |
| Parameters | All four files supply the required inputs and match the template's names, string types, lengths, allowed values and corresponding environment's group. |
| Campaign update | The development opening profile changes campaignTitle, campaignAnnouncement and releaseLabel. All other development inputs match the baseline. |

These checks describe the compiled desired state. Azure resource state, regional capacity and subscription policy require an authenticated deployment.

## Azure CLI and authentication

The official Azure CLI 2.85.0 Windows x64 ZIP downloaded successfully. Its 86,856,944-byte length and MD5 matched the Microsoft blob response. The extracted CLI reported version 2.85.0 and zero installed extensions.

From the project root, these settings select the downloaded tools for the current PowerShell session. They also work alongside a normal student login.

```powershell
$env:Path = (Resolve-Path .tools).Path + ';' + (Resolve-Path .tools/azure-cli/bin).Path + ';' + $env:Path
$env:AZURE_BICEP_USE_BINARY_FROM_PATH = 'true'
$env:AZURE_BICEP_CHECK_VERSION = 'false'
az version -o json
az bicep version
az bicep build --file infra/main.bicep --outfile .tools/compiled-via-az.json
```

The version and compilation commands succeeded. A temporary local config directory isolated this offline compile test. The resulting ARM JSON matched the standalone compiler's SHA-256 above.

Separately, the account check used the actual default user profile. It returned exit code 1 on 29 November 2026.

```text
> .\.tools\azure-cli\bin\az.cmd account show --query state -o tsv --only-show-errors
ERROR: Please run 'az login' to setup account.
```

An Azure sign-in is required before the project can collect a subscription validation result, what-if, deployment record, live URL, update, deletion or recovery measurement. The local audit created zero Azure resources. The regional SKU and quota for this student account remain unverified.
