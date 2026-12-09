# Task 17 verification ledger

**Assessment question** · Can the same source create Free F1 hosting, deploy a functioning branch website, change its campaign and recover the environment after deletion?

The task PDF places these four requirements under Task 17 on physical page 6. This ledger distinguishes a source definition, an executed local test and a successful Azure operation. A cloud receipt requires the matching run files. An empty timeline means there is no captured deployment evidence.

**Cloud gate observed on 29 November 2026.** Azure CLI 2.85.0 queried the current account and exited 1 with “Please run 'az login' to setup account.” An authenticated subscription is required to inspect quota, request Azure validation, provision resources or verify a live URL. The supplied project has no successful cloud deployment, live URL or measured cloud recovery time. [Toolchain audit](../evidence/tests/toolchain.md)

## Verified Azure results ? 2 December 2026

All four mandatory Task 17 requirements passed on Azure for Students in Malaysia West. All cloud writes targeted the dedicated BranchLaunch group and its deployment records.

| Requirement | Verified evidence |
|---|---|
| Provision Free F1 and a web app using Bicep | [Initial subscription deployment](../evidence/runs/20261202T082516326Z-9878f9/deployment.json) |
| Deploy through Azure CLI | [Azure publication record](../evidence/runs/20261202T082516326Z-9878f9/publication.json) |
| Change the campaign and redeploy | [Update deployment](../evidence/runs/20261202T083515664Z-8a373a/deployment.json), [before/after and stable IDs](../evidence/runs/verified-update.json), [updated storefront](../evidence/runs/20261202T085210194Z-edabf3/before-delete-storefront.png) |
| Delete and recreate from the same source | [Confirmed absence](../evidence/runs/20261202T085210194Z-edabf3/15-before-delete.json), [recreation deployment](../evidence/runs/20261202T085210194Z-edabf3/deployment.json), [matched state](../evidence/runs/20261202T085210194Z-edabf3/recovery-comparison.json), [recovered storefront](../evidence/runs/20261202T085210194Z-edabf3/after-recreate-storefront.png) |

The final script invocation completed the live post-recreation checks, then its summary comparison received an extra browser log line. An independent comparison of both saved JSON state records matched every field. The script now routes the browser log to the console.

## Verification levels

| Capability | Implementation or evidence | Current verification |
|---|---|---|
| Syntax, lint and compilation | [Toolchain audit](../evidence/tests/toolchain.md) | Bicep 0.49.2 compiled the subscription entry point and linted it with zero diagnostics. |
| Module scope, dependencies and environment inputs | [Parameter files](../infra/parameters) and compiled ARM checks in the audit | Examined locally. Regional runtime support, provider registration, free quota and account policy require Azure preflight. |
| Tags, security policy and Free SKU | [Plan](../infra/modules/app-service-plan.bicep) and [site](../infra/modules/web-app.bicep) | Static checks cover Linux F1, HTTPS, TLS, runtime and configuration. Read back and verified on Azure. |
| Before/after campaign and tag values | [Baseline](../infra/parameters/dev.json) and [opening](../infra/parameters/dev.opening.json) | Source comparison confirms three changed inputs. Updated campaign and release tag verified on Azure. |
| Parameterized development, staging and production-like definitions | [Parameters](../infra/parameters) | Parameter shapes checked locally. Only dev is a target for the live classroom lifecycle. |
| Preview, repeat deployment, drift correction and deletion safeguards | [Lifecycle script](../scripts/lifecycle.ps1) | Implementation available. Their Azure outcomes require an authorized subscription run. |
| Frontend, business flows, entry points, monitoring and mobile view | [Frontend](../frontend), [server](../backend) | Current local execution results are summarized below. |
| Secure persistence | [API](../backend/app.mjs) and [recovery exercise](DATA_RECOVERY.md) | Local drill created, backed up and restored two synthetic submissions with matching receipt IDs and SHA-256 hashes. Actual cloud storage and restore require an approved account and container. |
| CI validation and OIDC deployment | [Workflows](../.github/workflows) | Repository workflows can be inspected locally. A GitHub Actions run URL is needed to claim execution on GitHub. |
| Report, presentation and Q&A | [Technical report](FINAL_CLOUD_REPORT.md), [PowerPoint](BRANCHLAUNCH_PRESENTATION.pptx), [walkthrough](DEMO_GUIDE.md), [Q&A](INSTRUCTOR_QA.md) | Instructor materials available in the repository. |
| Paid or separately authorized enhancements | Storage provisioning, Azure Monitor alerts, Logic Apps notifications, Azure budgets, authenticated staff administration | Outside the baseline. The dashboard has no billing or alert receipt for these services. |

## Local application verification

The toolchain audit records actual infrastructure tests. Application test and browser evidence belongs in `evidence/tests/`. Before awarding a pass for an application feature, inspect the matching execution record or independently run the test against the current source. [Evidence directory](../evidence/tests)

## Recovery timings

| Measurement | Source after a real operation | Value at handoff |
|---|---|---|
| Initial provisioning | Initial run, `*-deploy.json` → `seconds` | 82.93 s |
| Application publication | Initial run, `*-publish.json` → `seconds` | 194.4 s |
| Campaign redeployment | Update run, `*-update.json` → `seconds` | 75 s |
| Recreation after observed absence | Recreate run, `*-recreate.json` → `seconds` | Unmeasured |
| Post-recreation verification | Recreate run, `*-after-recreate.json` → `seconds` | 55.72 s |

Each duration belongs to the named stage. Time from operator approval through group deletion precedes the recreation stage timer. The business's total interruption can also include incident detection, approval and DNS or client recovery. A measured duration and a target RTO answer different questions.
