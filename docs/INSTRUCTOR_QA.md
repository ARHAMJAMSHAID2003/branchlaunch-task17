# Instructor Q&A

## Infrastructure

**What is Infrastructure as Code?** The team keeps its infrastructure definition in files that colleagues can review, version and apply. In this project the same Bicep entry point describes the branch resource group and its hosting.

**What is Bicep?** Bicep is Azure's declarative language for defining Resource Manager deployments. The tooling compiles a Bicep file into an ARM JSON template.

**How does it differ from ARM JSON?** Both describe resources for the same deployment engine. Bicep adds shorter syntax, symbolic resource references and modules that make a relationship such as a web app referencing its hosting plan easier to review.

**What does declarative mean?** The author specifies a target state, such as a Linux plan with SKU `F1`. Resource Manager evaluates the requested resources and their dependencies to reach that state.

**Why is Azure Resource Manager involved?** ARM receives the deployment, evaluates permissions and dependencies, and coordinates calls to providers. The `Microsoft.Web` provider handles the hosting plan and site. [Subscription deployments](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deploy-to-subscription)

**What is an App Service plan?** It defines the compute, operating system, location and pricing tier available to its web apps. [App Service plans](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans)

**What is Free F1?** F1 is the Free SKU. Its shared compute and CPU quota suit a classroom exercise. Check the subscription's allowed locations and available capacity before planning the live run. [App Service plans](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans)

**How does a plan differ from a web app?** The plan supplies hosting capacity. The web app owns a hostname, app settings, runtime and deployed application. Its `serverFarmId` identifies its plan.

**What does the resource group do?** It sets a lifecycle boundary around the branch resources. Deleting this dedicated group removes its members. Keeping the Task 6 VM and Logic Apps in their own group makes that boundary important.

## Templates and change management

**Why use modules?** A plan module can enforce F1 once for every branch. A web app module can accept the plan ID and apply the same HTTPS settings each time.

**Why use parameters?** A branch name or campaign belongs to a particular rollout. Parameters let different rollouts share the same hosting definition.

**What are outputs?** They are named results of a deployment. The publisher can read the actual web app name and HTTPS URL, which avoids reconstructing them by hand.

**What is idempotency?** Reapplying the same desired state should converge on the same resources. Compare resource identifiers, inventory, configuration and availability across two consecutive runs. A new deployment history entry is expected each time.

**What is drift?** The live configuration differs from the desired values in source. Changing a project tag in Azure after deployment creates a small, reversible example.

**What does what-if do?** It asks ARM to predict the changes a deployment would make. Provider defaults and unresolved expressions can produce noisy or incomplete results. Verify the relevant fields again after deployment. [ARM what-if](https://learn.microsoft.com/en-us/azure/azure-resource-manager/templates/deploy-what-if)

**What happens during redeployment?** ARM reapplies the supplied resource definition. Changes to supported mutable properties update an existing resource. A stable name and ID allow the class to follow the same app across an update. Incremental deployments can reset omitted properties on resources included in a template. [Deployment modes](https://learn.microsoft.com/en-us/azure/azure-resource-manager/templates/deployment-modes)

**Can Bicep deploy application code?** It can describe mechanisms that arrange code delivery, such as a deployment script. Here the template provisions hosting and the publisher uploads the built application package. [App Service ZIP deployment](https://learn.microsoft.com/en-us/azure/app-service/deploy-zip)

**Which operation provisioned the site and which published the website?** The subscription deployment created the plan and app when a cloud run succeeded. ZIP deployment placed the React build and Node server onto that app. A successful provisioning record alone leaves open which release the hostname serves.

## Recovery and operations

**Why recreate the group?** An update can succeed because an earlier manual step prepared the site. Starting from an absent group tests whether the source and release artifact contain everything the branch needs to come back online.

**How does IaC help disaster recovery?** It provides a reviewable recipe for rebuilding the hosting environment. The artifact repository supplies the release. User records need their own backup and restore procedure.

**What are RTO and RPO?** RTO is the longest acceptable interruption to the business service. RPO is the largest acceptable loss of recent data, measured in time. The elapsed time of a drill measures recovery performance. The business sets the objective. [Azure disaster recovery guidance](https://learn.microsoft.com/en-us/azure/well-architected/reliability/disaster-recovery)

**How does the system handle secrets?** Use an Azure CLI session for local cloud operations and configure GitHub federation for automated deployment. Keep tokens, private evidence and inquiry contents outside the public browser payload. Customer contact details belong only in the submission workflow and its authorized store.

**What is managed identity?** It gives an Azure resource a Microsoft Entra identity. Code can request an access token and use an assigned role to reach another resource. A system-assigned identity follows the life of its app, so a recreated app may need a new role assignment. [App Service managed identities](https://learn.microsoft.com/en-us/azure/app-service/overview-managed-identity)

**What are resource tags?** Tags are key/value metadata. A cost center identifies a budget owner, an environment identifies a rollout, and a project tag helps an operator inspect ownership before teardown. Resource names, expected types and inventory provide additional checks beyond a tag.

**What costs and limits matter on F1?** The baseline uses Free compute with a quota. A storage account, additional monitoring, data transfer or other optional service has its own pricing and usage. A dashboard classification differs from the actual bill in Cost Management. [App Service plans](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans)

**Which parts would change for production?** Establish a traffic and availability target, select a plan against that target, enable durable records with tested restore procedures, authenticate staff, monitor from outside the app and agree a retention policy for inquiry data. Test cold starts, quota behavior and dependency failures before committing to a service objective.

**How could this support 100 branches?** Maintain reviewed branch configuration, validate it in CI and roll out in small batches. Decide whether branches can share hosting capacity based on security boundaries, residency, workload and cost. A hundred sets of parameters do not require a hundred live Free plans.

**What proves the site recovered if Azure gives a recreated resource its old ID?** Capture a verified absence between two successful inventories. Afterward, match the intended plan, group, campaign and version, then open the HTTPS endpoint. Equal IDs by themselves cannot distinguish recreation from continuous operation.
