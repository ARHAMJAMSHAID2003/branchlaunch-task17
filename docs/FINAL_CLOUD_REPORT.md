# BranchLaunch

## Infrastructure as Code for Scalable Business Expansion

**Cloud Computing Final Project · Task 17 · Fieldwork Studio, Karachi**

### Abstract

Fieldwork Studio needs a repeatable way to open a branch showroom online. A branch manager supplies the store identity and campaign. A subscription-scoped Azure Bicep deployment defines the resource group, Linux Free F1 hosting plan and Node web app. The release process then publishes the React storefront and Express API. The assessment follows a single business change, a grand-opening announcement, from versioned configuration to a customer-visible change and finally through a recovery drill. The companion ledger identifies which parts have evidence from a running environment. [Verification ledger](COMPLIANCE.md)

### Business problem

A new branch inherits two kinds of information. Its hosting should follow the same security and cost rules as other branches. Its campaign, local identity and available products may differ. A portal-based launch requires a person to remember both sets of decisions and leaves the next operator to reconstruct them during an outage. A shared template makes the recurring decisions reviewable. Branch parameters record the differences.

For a customer, the result is a furnishings catalog with branch availability and an inquiry form. For the operations team, the result is a reproducible release with a cost classification, an inventory and a way to check whether the public site reflects the approved campaign. The instructor can evaluate these two outcomes independently.

### Architecture and trust boundaries

```mermaid
flowchart LR
    A[Branch parameters] --> B[Subscription Bicep]
    B --> C[Azure Resource Manager]
    C --> G[Dedicated branch resource group]
    G --> P[Linux F1 plan]
    G --> W[Node web app]
    P -->|hosting capacity| W
    Z[Release ZIP] -->|publish| W
    W -->|HTTPS, React and JSON| U[Customer browser]
    V[Operator verification] -->|ARM and HTTP checks| W
    V --> E[Evidence outside resource group]
```

The template creates the resource group at subscription scope. Each module runs at the new group's scope. Passing the plan's resource ID into the web app creates a dependency between them. Infrastructure provisioning and code publication have separate failure modes. A plan and site can appear in Azure while the hostname still serves a default page. The HTTP configuration check and a browser visit test the release independently. [Entry point](../infra/main.bicep) · [Subscription deployments](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deploy-to-subscription)

| Component | Contract |
|---|---|
| Linux plan | `Microsoft.Web/serverfarms` with `sku.name = F1`, tier `Free` and Linux hosting. The template fixes the SKU. |
| Web app | `Microsoft.Web/sites` references the plan. Configuration includes the Node runtime, startup command, HTTPS, TLS and public branch settings. |
| Release | The publisher builds a ZIP with the compiled frontend and Node server and uploads it to the existing app. The web app starts the bundled server. |
| Public configuration | The API returns customer-facing fields. React uses them to render the branch and campaign that the server received. |
| Inquiries | Local persistence supports the classroom demo. Azure persistence requires a separately authorized private Blob container. The baseline avoids a chargeable storage resource. |
| Operator evidence | CLI and HTTP observations belong outside the target group. A small public projection can drive the console. Raw inventory, identifiers and private settings belong with the operator. |

The baseline defines a system-assigned identity, disables FTP and basic publishing credentials, requires HTTPS and configures both site and SCM TLS minimums. The development parameter file uses the module's TLS 1.2 default. Always On is disabled. The initial public endpoint comes from the deployed app's `defaultHostName` output. [Plan module](../infra/modules/app-service-plan.bicep) · [Web app module](../infra/modules/web-app.bicep)

### Parameterization and identity

The baseline and opening configurations share the same app identifier, group, branch and environment. A deterministic suffix is derived from the subscription, group, logical app name and naming instance. Deployment history names may vary while the resource names stay stable. Reusing the same inputs is essential for the idempotency experiment. If a deleted hostname is temporarily reserved, allow for provider release and retain the original inputs for comparison. An explicitly changed naming instance gives a different hostname and must be recorded as a deviation.

| Input | Operational meaning |
|---|---|
| Environment and group | Dev, staging and production-like parameter files share modules. The classroom exercise targets the dedicated dev group. |
| Business and branch names | The same release can identify another showroom without rebuilding the React bundle. |
| Campaign title and announcement | The source-controlled change reaches the browser through App Service settings and the configuration API. |
| Release label | The change from `launch` to `opening` appears in the infrastructure tags. |
| Owner, environment, business unit and cost center | Operators can trace resources to the sponsoring team and branch. |
| Available products | The branch can limit the catalog's product IDs through configuration. |

Compare the two dev configurations side by side. The three modified values are the campaign title, announcement and release label. Compare the staging and production-like files to see the reusable inputs without consuming more live quota. [Baseline](../infra/parameters/dev.json) · [Opening](../infra/parameters/dev.opening.json) · [Other environments](../infra/parameters)

### Deployment experiment

1. **Initial provisioning.** Verify the selected subscription and Linux F1 location, validate the template through ARM, review what-if and deploy at subscription scope. Use the actual outputs to identify the resource group, plan and web app. Publish the release. Read back the SKU and app settings and request the HTTPS endpoint.
2. **Configuration update.** Keep the logical names fixed. Apply the opening parameters and review the changes Azure predicts. Confirm that the resource inventory and IDs remain stable and that both the app setting and customer-visible campaign now contain “Grand Opening — New Branch Now Live”.
3. **Idempotency.** Reapply exactly the same configuration from the preceding run. Capture both inventories, identifiers and public settings. A new deployment record records the attempt. Verify the unchanged target state and record any provider-generated differences that still appear in what-if.
4. **Recreation.** Preserve the launch evidence, release and intended configuration outside Azure's target group. Inspect group ownership and every member, obtain explicit approval for the named group and record its absence after deletion. Redeploy the same Bicep files, republish the app, then verify tier, settings, inventory and HTTPS again.

The comparison between steps 2 and 3 tests convergence under reapplication. The observed absence between teardown and restoration distinguishes the recovery drill from an ordinary redeployment, even if Azure reuses the resource ID. What-if predicts change and may report provider defaults or unresolved expressions. A deployment record plus fresh resource reads and HTTP observations provide evidence of the outcome. [ARM what-if](https://learn.microsoft.com/en-us/azure/azure-resource-manager/templates/deploy-what-if) · [Class demonstration](DEMO_GUIDE.md)

### Application, monitoring and governance

Fieldwork Studio gives the instructor a customer action to test. Pick a catalog item, inspect its details and submit a fictional quote request. A successful submission requires a successful write. The cloud baseline can serve the business site while inquiry persistence is disabled. Keep real contact details out of demonstrations and public evidence.

The operations console ties branch configuration to runtime observations. Treat interactive HTTP checks as samples from the machine making the request. Network latency, app cold starts and browser timing all influence a sample. Process-local counts or recent checks have the lifetime of their process or session. Historical Azure Monitor metrics, independent uptime measurements and alert delivery require their own measurement systems.

The baseline's cost classification comes from the plan SKU. F1 uses shared compute and quotas. A live free-plan SKU does not describe the full subscription bill. Storage capacity, transactions, additional telemetry or other Azure services have separate meters. The project, environment, owner, cost center, manager and business-unit tags support resource attribution. No budget threshold, notification delivery or billing export should be presented as measured unless it has an actual Azure record. [App Service plans](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans)

### Security review

| Boundary | Design control | Verification |
|---|---|---|
| Browser to site | HTTPS and TLS policy in Bicep | Read `httpsOnly` and site configuration in Azure. Request the real HTTPS hostname. |
| Publishing | FTP disabled, basic publishing credentials disabled, CLI-based deployment | Inspect the child policies and retain the authenticated publish outcome. |
| Inquiry data | Server-side validation and a private write path | Submit synthetic input, including an invalid case. Check the result before claiming persistence. |
| Management plane | Cloud operations run in the operator's CLI or an authorized deployment job | Inspect the browser traffic and public evidence. They should contain only intended public fields. |
| Identity | System-assigned identity on the site | Grant only the permissions required on separately approved resources. After recovery, revisit permissions tied to the identity. |
| Resource deletion | Dedicated group, expected inventory, explicit confirmation | Capture preflight inventory, approval context, absence and restoration in one drill. |

These are configuration and verification criteria. The ledger records which controls received an actual Azure readback. [Verification ledger](COMPLIANCE.md) · [Managed identities](https://learn.microsoft.com/en-us/azure/app-service/overview-managed-identity)

### Continuous integration and release

The repository's validation workflow is the repeatable check for a proposed change. Its useful outputs are a validated infrastructure source, a tested application and a release artifact. An authorized deployment job requires a configured GitHub environment and an Entra workload identity trusted for that repository and environment. Scope its Azure permissions to the deployment operations it needs, including subscription-scope deployment and creation of the dedicated group. A successful local workflow-equivalent command does not establish that GitHub executed a workflow. [Workflows](../.github/workflows)

### Recovery measurements

RTO is the longest service interruption the business will accept. RPO is the amount of recent business data it can afford to lose. Measure recovery from the agreed outage start through the first successful end-to-end verification. Preserve the individual provisioning, publication, configuration-update and post-recovery verification timings. Include any retries and explain cold-start delays. Neither business target has been assigned a numerical value for this fictional branch. [Azure recovery guidance](https://learn.microsoft.com/en-us/azure/well-architected/reliability/disaster-recovery)

Bicep recreates hosting and business settings. The ZIP supplies application code. Customer records, external DNS configuration, identity grants outside the group and evidence stored elsewhere each have their own lifecycle. In the local recovery drill, the real API produced two synthetic inquiries. Both were backed up and restored to an isolated destination with matching receipt IDs and SHA-256 hashes. The separate optional Blob drill uses existing private containers and requires storage authorization. [Data recovery procedure and result](DATA_RECOVERY.md)

### Troubleshooting the experiment

| Observation | Next check |
|---|---|
| Validation accepts the files but deployment fails | Inspect the Azure error category and deployment operation. Check provider registration, region restrictions, Linux F1 capacity and quota. Select another allowed F1 location explicitly if needed. |
| What-if predicts unexpected changes | Read the affected resource type and property path. Check provider defaults and template expressions before applying. |
| The web app exists but serves a placeholder or returns 503 | Check the ZIP layout, server entry point, Node runtime, startup output and actual app settings. Allow time for the app to start, then repeat both HTTP and browser checks. |
| The old banner remains visible | Compare the selected parameter file, Azure setting, API response and freshly loaded page, in that order. |
| Deletion encounters unknown resources | Stop the drill and identify their owner. A matching group name alone cannot establish exclusive ownership. |
| Recreation reports a hostname conflict | Verify the old site was deleted, wait for the name to be released and review the deterministic naming inputs. Record any deliberately changed hostname. |

### Results and conclusion

The acceptance decision depends on the evidence available for each of the four instructor requirements. The ledger names the local artifacts and distinguishes a tested application release from a verified Azure lifecycle. Use its current cloud status and timing records when presenting. [Results and compliance](COMPLIANCE.md)

For a larger rollout, a branch configuration registry, authenticated staff workflow, independently retained backups and an external availability probe would address business needs beyond the classroom exercise. BranchLaunch's central result is testable at every boundary. The source declares the intended branch, Azure can report the deployed values, and the actual storefront can show the campaign a customer sees.
