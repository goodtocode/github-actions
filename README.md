## GitHub Actions Templates for Azure CI/CD

This repository provides ready-to-use GitHub Actions YAML templates and PowerShell scripts for automating CI/CD pipelines for .NET web APIs, Blazor apps, Bicep-based infrastructure-as-code (IaC), Azure Static Web Apps, and NuGet package publishing.

The workflows and generated bootstrap workflows use Node.js 24-compatible actions: checkout v7, Azure login/CLI v3, and CodeQL v4. Self-hosted runners must support Node.js 24 (runner v2.327.1 or later); authenticated Git commands inside Docker container actions require v2.329.0 or later. GitHub-hosted runners are managed by GitHub.

## Overview

These templates help you:
- Build, test, and deploy .NET web APIs and Blazor applications to Azure
- Deploy Azure infrastructure using Bicep (IaC)
- Build and publish NuGet packages
- Deploy Azure Static Web Apps
- Use best practices for secure, automated, and repeatable deployments

## Repository Structure

### Workflows (`/workflows`)

Workflows are named after the `.azure` templates they deploy: `{platform|workload-<archetype>|package}-{capability}[-{variant}].yml`. Mode, environment and components are variables, not separate files.

| File | Purpose |
|------|---------|
| `workload-digitalproduct-iac.yml` | Deploy a digital product (any mode: standalone, shared, network, zerotrust), development then production |
| `workload-digitalproduct-app.yml` | Build, test and deploy web, API and SQL migrations using Entra or SQL credentials; components switched by `HAS_WEB`, `HAS_API`, `HAS_SQL`, `HAS_E2E`; exact deployment outputs select app/monitoring/database targets |
| `platform-shared-edge-iac.yml` | Phase 2 platform edge (Front Door) in the platform subscription |
| `platform-shared-edge-staged-iac.yml` | Staged shared Front Door, redirects, WAF and DNS publication |
| `platform-shared-mgmt-iac.yml` | Phase 2 shared management, development then production |
| `platform-shared-ai-iac.yml` | Azure AI (Foundry or Ollama) in the product's resource group; `AI_VARIANT` picks the template |
| `platform-hub-iac.yml`, `platform-spoke-iac.yml` | Phase 3 and 4 hub and spoke network |
| `package-nuget.yml` | Build, test, and publish NuGet packages |

Consumer repos rename `workload-digitalproduct-*` to the product name, for example `example-iac.yml` and `example-app.yml`.

### Staged shared Front Door

Copy the staged workflow and the `azure-arm` Bicep modules, templates and matching
parameter files to the paths configured in the workflow. Set the platform environment's
`AZURE_RESOURCE_GROUP_NAME` variable and OIDC secrets; the resource group, Azure DNS
zones and existing origins must be accessible to that identity. Configure owned domains
and origins in `platform-shared-edge-staged-plat.bicepparam`; it defaults to no origins.
Use manual dispatch with `runcd=false` for what-if or `true` to deploy. Deployments
require an explicit manual dispatch even on the default branch.

Run `dns-prepare`, migrate and verify DNS separately, then run `prepare`; wait for
domain approval before `route`. To add redirects later without redeploying existing
origins and certificates, run `redirect-prepare`, wait for approval, then
`redirect-route`. This reconciles the shared WAF association list and rejects
unexpected existing protected domains. After routes propagate, `publish` verifies
domain approvals, WAF association, HTTPS health and redirect target/path/query before
deploying only CNAMEs. Review the what-if and test authentication separately. Direct
origins remain accessible until each workload implements its own restrictions.

For a Standard Static Web App, add the following step **before** its existing site
upload action, after copying `scripts/` to `.github/scripts/`. Set the environment
variables explicitly: keep `FRONT_DOOR_ENFORCEMENT=disabled` until the public route
is verified; then set it to `enabled` and redeploy. The ID is the profile's Front Door
ID, not its Azure resource ID. A disabled deployment uses the checked-in site
configuration; an enabled deployment rejects direct-origin traffic. Verify every
required hostname before enabling it.

```yaml
- name: Configure Static Web App Front Door access
  shell: pwsh
  env:
    FRONT_DOOR_ENFORCEMENT: ${{ vars.FRONT_DOOR_ENFORCEMENT }}
    FRONT_DOOR_ID: ${{ vars.FRONT_DOOR_ID }}
    PUBLIC_WEB_HOSTNAME: ${{ vars.PUBLIC_WEB_HOSTNAME }}
  run: >-
    ./.github/scripts/cd/Set-StaticWebAppFrontDoor.ps1
    -ConfigurationPath ./src/staticwebapp.config.json
    -Enforcement $env:FRONT_DOOR_ENFORCEMENT
    -FrontDoorId $env:FRONT_DOOR_ID
    -PublicHostName $env:PUBLIC_WEB_HOSTNAME
```

Separately migrate application, setup and test callers to the public API routes, test
interactive authentication, and implement App Service `AzureFrontDoor.Backend` plus
`X-Azure-FDID` restrictions while keeping SCM access independently managed. The staged
workflow does not implement these workload controls or apex DNS/certificate renewal.

### Root Setup

Copy [Initialize-Installation.ps1](Initialize-Installation.ps1) to the consuming product root.
Copy `scripts/` into the consumer's `.github/scripts/` and rename the digital-product workflows
under `.github/workflows/` to the product's `*-iac.yml` and `*-app.yml` names.
From `azure-arm`, copy `bicep/modules`, `bicep/types`, `bicep/templates`, and the selected
`bicep/variables` into matching `.azure/` folders, and `scripts/` into `.azure/scripts/`.
Keep the transitive modules/types/scripts together; copying only the top-level templates is insufficient.

The root launcher delegates to [scripts/setup/Initialize-Product.ps1](scripts/setup/Initialize-Product.ps1).
`SignInInstanceUrl` defaults to `https://login.microsoftonline.com/`. For External ID
or another custom authority, pass `-SignInInstanceUrl` explicitly on every Local,
Cloud Prepare and Cloud Complete run; the default takes precedence over saved values.
Local mode reconciles sign-in registrations,
user-secrets and existing local migrations. Cloud Prepare ensures federation/environment/secrets,
then exits so the operator can review/publish and run product IaC. Cloud Complete verifies the named
deployment, adds hosted redirects, refreshes local telemetry and runs Entra SQL user provisioning
as the authorized signed-in administrator. SQL-auth access is provisioned by the pipelines.
Cloud setup selects and verifies the requested or saved subscription on every run, starts
Azure sign-in if no subscriptions are available, and starts GitHub sign-in when needed. It
selects an unspecified subscription only when exactly one matches the workload tenant;
otherwise supply `-SubscriptionId`. This changes the Azure CLI subscription shared with
other processes. Complete requires a successful Prepare for the same tenant and subscription.
Existing client secrets are reused; missing or mismatched registration credentials are repaired
additively and affected GitHub secrets updated. Unrelated existing GitHub secrets are preserved.
Setup state is stored in a dedicated local user-secrets store through the IaC checkpoint and on
failure. Successful Local Prepare or Cloud Complete removes only the active session's entries.
Existing `Setup:*` entries in application stores are left untouched for manual cleanup. Runtime
credentials remain in their owning project stores; user-secrets are unencrypted and must not be
printed or committed.
The generic initializer does not copy E2E credentials into arbitrary `Setup.*` projects;
configure authentication explicitly for each setup process that needs it.
Its Cloud path remains the confidential-client path; it does not yet orchestrate hosted
managed-identity onboarding. Do not treat Cloud Complete as managed-identity setup.
Cloud Prepare and `scripts/repo/New-GithubRepoBootstrap.ps1` ensure development and production
exist. Production is reconciled with the configured required reviewers (default `goodtocode`) and
an approved all-branches preview policy. Self-review is disabled only when explicitly requested;
the default permits the initiating maintainer to approve. Existing wait timers and administrator
bypass settings are preserved, while unsupported custom protection rules fail closed. Private
repositories require GitHub Enterprise for required reviewers. Setup performs no commits, pushes,
or destructive resets.

Use the bootstrap parameters for a different approval model:

```powershell
.\scripts\repo\New-GithubRepoBootstrap.ps1 `
  -Owner goodtocode `
  -Repo my-repo `
  -ProductionReviewers @('goodtocode', 'release-manager') `
  -PreventProductionSelfReview $true
```
The setup-selected `SQL_SERVER_AUTHENTICATION` secret selects owned-server creation policy without
allowing conversions, and the explicit administrator-group secret takes precedence over YAML.
For Entra-only, Prepare validates that the specified group exists and is security-enabled in the
workload tenant. IaC reconciles it on existing workload-owned servers, potentially replacing the
current administrator; review what-if. Referenced servers are not modified.

```powershell
./Initialize-Installation.ps1 -CompanyName Contoso -ProductName Example -Mode Local
./Initialize-Installation.ps1 -CompanyName Contoso -ProductName Example -Mode Cloud -SqlAuthentication SqlAuth
# Review and run the product IaC workflow, then resume:
./Initialize-Installation.ps1 -CompanyName Contoso -ProductName Example -Mode Cloud -Stage Complete
```

The optional `scripts/setup/Initialize-Development.ps1` retains advanced local-only
options for deployment-name overrides, telemetry and an explicit local connection string.
It is copied to `.github/scripts/setup/`; the installation launcher remains the primary entry point.
Both company and product names are required. The installer expects a solution named
`Company.Product.slnx` or `Company.Product.*.slnx` and the documented project layout;
other layouts must adapt discovery. Local database naming uses the product name.

### Digital-product SQL/identity contract

Both workflow files use `IAC_DEPLOYMENT_NAME` (default `workload-digitalproduct`); IaC must successfully deploy that name before app CD. Set the environment variable `AZURE_RESOURCE_GROUP_NAME` to override the example RG naming slots in both workflows. For a web-only deployment, supply `BACKEND_API_BASE_URL` and the external API client ID. PR IaC checks compile offline and do not create resource groups or sign in to Azure.

### Optional hosted runtime federation

The existing workflow defaults to `ClientSecret`, including External ID deployments. To opt
into workforce Entra managed identity, the consuming application must support Microsoft
Identity Web's `SignedAssertionFromManagedIdentity` credentials and the
`EntraExternalId:Authentication` option. Set environment variable
`RUNTIME_AUTHENTICATION=ManagedIdentity` only after completing trust. Both hosted development
and production use the same mechanism. Local debugging can retain its confidential secret.

1. Reconcile hosted registrations in the workload workforce tenant using
   `New-EntraDotnetSolution.ps1 -SkipProjectConfiguration -PassThru`. Reconcile hosted
   redirect URIs after IaC using the actual `webEndpoint`. If the API calls a downstream API
   on behalf of a user, provide `-DownstreamApiClientId` and `-DownstreamApiScopes` and
   obtain authorized admin consent.
2. Deploy IaC with `web.userAssignedIdentityName` and, for downstream API calls,
   `api.userAssignedIdentityName`. Use the deployment outputs and run
   `Set-HostedManagedIdentityFederation.ps1` as an authorized administrator:

   ```powershell
   .\.azure\scripts\entra\Set-HostedManagedIdentityFederation.ps1 `
     -TenantId '<workload-tenant-id>' -SubscriptionId '<subscription-id>' `
     -ResourceGroupName '<resource-group>' -WebAppName '<webAppName>' `
     -WebApplicationClientId '<web-registration-client-id>' `
     -WebIdentityPrincipalId '<webPrincipalId>' -WebIdentityClientId '<webManagedIdentityClientId>' `
     -ApiAppName '<apiAppName>' -ApiApplicationClientId '<api-registration-client-id>' `
     -ApiIdentityPrincipalId '<apiPrincipalId>' -ApiIdentityClientId '<apiManagedIdentityClientId>'
   ```

   Omit the four API arguments if the API does not acquire downstream tokens. Registration,
   UAMIs and the selected Azure CLI tenant must match. The helper does not change GitHub
   OIDC deployment federation or delete prior credentials.
3. Configure the existing `EEID_INSTANCE`, `EEID_TENANT_ID`, `WEB_CLIENT_ID`, and
   `API_CLIENT_ID` environment secrets for the workforce registrations. Set
   `API_DELEGATED_DOWNSTREAM=true` only when the API supports delegated downstream calls;
   supply its downstream URL, client ID and scope through the consuming product's own
   options and configuration. Configure any independent E2E/automation credentials and
   SQL authorization separately.
4. Run application CD and verify sign-in, audience, delegated user and tenant context,
   authorization and a live downstream call. The reference workflow sets MI credential
   options but cannot implement OBO in an application that lacks it. It does not remove
   old App Service settings or credentials; review mode transitions explicitly. Azure
   OpenAI keys and automation or SQL credentials are independent of this runtime setting.

Set the environment secret `SQL_ENTRA_ADMIN_GROUP_OBJECT_ID` to an existing workload-tenant administrator group. The secret takes precedence over the YAML `env` fallback. Non-secret RG overrides and web-only backend URLs are YAML settings; no GitHub Variables are required. `AZURE_TENANT_ID` comes from the existing OIDC login configuration. Example parameter GUID placeholders are accepted only for compilation; deployment validates non-placeholder administrator IDs before creating resources.

After the Entra-only database exists, an already authorized SQL administrator must run `azure-arm/scripts/sql/Set-AzureSqlManagedIdentityUsers.ps1` once to grant the API UAMI client ID runtime DML and the GitHub OIDC application client ID migration DML/DDL. Repeat bootstrap safely when needed. This does not grant Azure RBAC, create directory objects, or automatically authorize the GitHub principal as SQL administrator.

IaC supports creation-time `EntraOnly` and `SqlAuth` choices. For `SqlAuth`, configure four GitHub
environment secrets: `SQL_ADMIN_USER`, `SQL_ADMIN_PASSWORD`, `SQL_MIGRATION_USER`, and
`SQL_MIGRATION_PASSWORD`. The administrator username overrides `sql.server.administratorLogin`.
Never place a password inside the component configuration. Run IaC, then app CD; both pipelines
automatically ensure database access with `Set-AzureSqlPasswordUsers.ps1`. `Get-WorkloadSqlCreateMode.ps1` uses read-only
lookups to select creation versus ordinary updates. Updates omit creation-only authentication
settings; mode or immutable SQL-login mismatches require operator-managed replacement.
No pipeline converts authentication modes or deletes resources. Referenced servers must already
match `sql.server.authentication` (default `EntraOnly`); the workflow never modifies them.
Verify real SQL-backed operations, sign-in, wrong-identity rejection, least
privilege and redeployment; `/health` is not SQL proof. The migration principal must not be a
member of the administrator group. The deployment owner selects the administrator group in
its own workload tenant; customer installations do not implicitly authorize publisher access.

Newer runs cancel older runs of the same workflow. IaC and app deployment jobs use separate environment concurrency groups and may overlap; coordinate changes that require IaC to finish before app CD, and bootstrap before the first migration. Cancellation does not roll back changes or guarantee that an Azure operation has stopped; verify the target before retrying, particularly after an interrupted migration. Rebootstrap replacement identities/new databases. Administrator preparation is deliberately not a CI secret or automatic privilege escalation.

`Get-WorkloadDeployment.ps1` requires a successful named deployment and reads explicit app/monitoring/SQL/identity outputs. `Invoke-AzureSqlMigration.ps1` uses the already logged-in Azure CLI identity or an explicit SQL migration credential with SqlServer module 22+. SQL-auth provisioning uses the administrator only to ensure a contained migration user with DML/DDL and a separate runtime user with DML. Runtime passwords are generated cryptographically, stored in the API's `DefaultConnection` App Service connection string, and reused on later deployments. No `SQL_RUNTIME_*` secrets, Key Vault, interactive prompts, or manual SQL user creation are required for this path. Conflicting users, elevated permissions, or unrelated existing connection strings fail closed rather than being silently adopted. Entra app CD uses the explicitly selected API UAMI. Both paths require encrypted, certificate-validated connections.

Migration execution rejects `db_owner` and a principal lacking `db_ddladmin`; product-specific grants require administrator review. External ID Instance/ValidateAuthority settings are retained in both app configurations. Never print configuration responses containing the remaining AI/web secrets.

The app workflow consumes the selected SQL authentication contract and requires an explicit API UAMI client ID when using managed identity. An existing server must already authorize the chosen identities or SQL users and runner connectivity. Adopting an existing database requires a separate owner-approved review. Product-specific migrations may need reviewed additional migration permissions. Normal CD never wipes databases; any cloud reset is a separate explicitly targeted, confirmed operation, never an implicit extension of a local reset.

AI test credentials are process environment variables, not substituted into published appsettings. AI runtime keys and External ID web credentials are deliberately unchanged in this slice; they require separate authentication work. Local clone/debug setup does not acquire managed identities or change LocalDB authentication.

### Maturity roadmap pipelines

Each phase adds to the previous one. Pick the phase that fits and copy only its pipelines. Resource groups follow `{product}-{env}-{region}-{instance}-rg`, set in the naming slots at the top of each workflow.

| Phase | Subscriptions | Pipelines | GitHub environments |
| --- | --- | --- | --- |
| 1. Cloud native startup | 1 | `workload-digitalproduct-iac.yml` (`MODE: standalone`), `workload-digitalproduct-app.yml` | `development` |
| 2. Subscription segmentation | platform, development, production | `platform-shared-edge-iac.yml`, `platform-shared-mgmt-iac.yml`, `workload-digitalproduct-iac.yml` (`MODE: shared`), `workload-digitalproduct-app.yml`, optional `platform-shared-ai-iac.yml` | `platform`, `development`, `production` |
| 3. Enterprise network foundation | same | Phase 2 plus `platform-hub-iac.yml`, `platform-spoke-iac.yml` | same |
| 4. Zero trust private services | same | Phase 3 with the zero-trust templates | same |

When both environments are selected, production waits for development to succeed before requesting approval from the `production` environment. A manual production-only run skips development. Reuse one Azure identity per repository with `scripts/cd/New-Github-Azure-Federation.ps1`, adding an environment credential and subscription permissions for each environment.

### Triggers
Manual dispatch uses an **Environment to run** dropdown and a **Run CD pipeline** checkbox (unchecked by default). Choose one supported environment or `all`; single-environment platform and NuGet pipelines interpret `all` as their only deployment target. Package selection and clean-install controls remain separate. Production deployments and package publication retain their environment approval gates.

All workflow YAML files in this repo are designed to:
- **Trigger CI**: On any Pull Request (PR) to any branch (runs build/test/validate only)
- **Trigger CD**: On push to the `main` branch (runs full deployment)

A newer pull request run cancels the superseded one. Pushes to `main` queue instead, so a running deployment is never cancelled.

| Workflow File                        | Purpose                                                                                 | CI Trigger (PR)         | CD Trigger (Push to main) |
|--------------------------------------|-----------------------------------------------------------------------------------------|-------------------------|---------------------------|
| `workload-digitalproduct-app.yml` | Build, test and deploy web, API and SQL migrations                                 | Yes                    | Yes                      |
| `workload-digitalproduct-iac.yml` | Deploy a digital product with Bicep                                                | Yes (what-if)          | Yes                      |
| `package-nuget.yml`          | Build, test, and publish NuGet packages                                                 | Yes                    | Yes                      |

### GitHub to Azure federation

Pipelines log in with OpenID Connect, so no secret is stored. Use one app registration per repository, named `github-<repo>`, and run `scripts/cd/New-Github-Azure-Federation.ps1` once per environment with the same `-PrincipalName`. Each run signs in to that environment's subscription, grants the app Contributor there, and appends a federated credential for that environment to the same app registration. Run it as an administrator, after `gh auth login` (the script asks the repo for its OIDC subject prefix, which is `repo:owner/repo` or the immutable `repo:owner@ownerId/repo@repoId` form depending on the repo).

Product setup defaults to `github-<product>` and accepts `-GitHubPrincipalName` to reuse an existing registration. Matching issuer, subject, and audience credentials are reused without deleting unrelated credentials.

```powershell
.\New-Github-Azure-Federation.ps1 -TenantId <tenant-guid> -SubscriptionId <platform-subscription-guid> `
  -PrincipalName github-<repo> -Organization <org> -Repository <repo> -Environment platform

.\New-Github-Azure-Federation.ps1 -TenantId <tenant-guid> -SubscriptionId <development-subscription-guid> `
  -PrincipalName github-<repo> -Organization <org> -Repository <repo> -Environment development
```

| Repo | Run | `-Environment` | `-SubscriptionId` | `-PrincipalName` |
| --- | --- | --- | --- | --- |
| platform | 1 | `platform` | platform | `github-platform-azure` |
| platform | 2 | `development` | development | `github-platform-azure` |
| platform | 3 | `production` | production | `github-platform-azure` |
| product | 1 | `development` | development | `github-<product>` |
| product | 2 | `production` | production | `github-<product>` |

- `-Environment` is the GitHub environment name and must exist in the repository. It accepts a list, but each run must use the subscription of its environments. Pipelines that set `environment:` present a subject for that environment, and the script adds one credential named `<PrincipalName>-env-<environment>` per environment. Rerunning is safe.
- Use a different `-PrincipalName` for each repository. Two repositories sharing one app registration would share its credentials and roles.
- `-Organization` can be an organization or a personal account. Rerunning replaces a credential whose subject is wrong. To switch GitHub accounts use `gh auth switch`. The Azure side switches to a saved context for the `-TenantId` and `-SubscriptionId`, or signs in to that tenant.
- The app registration is the same across environments, so `AZURE_CLIENT_ID` and `AZURE_TENANT_ID` are the same value everywhere. `AZURE_SUBSCRIPTION_ID` differs. Because the app has Contributor on every subscription you ran it for, a workflow that can log in as the app could target any of them. Protect `production` with required reviewers and restrict who can edit workflows, or use a separate app registration per environment if you need a hard boundary.
- The script also adds `main` and `pull_request` credentials. Those do not go through environment protection, so remove them if every job sets `environment:`.
- It prints `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` and `AZURE_CLIENT_ID`. Save them as secrets on the matching GitHub environment, not on the repository.

### Scripts (`/scripts`)

Scripts are organized by function:
- `ci/` - Versioning, build, and test helpers (e.g., `Get-Version.ps1`, `Set-Version.ps1`)
- `cd/` - Managed identity and NuGet package management
- `repo/` - GitHub repo and secret automation
- `System.psm1` - Common PowerShell functions

## How to Use

1. **Copy the relevant workflow YAML(s) from `/workflows` into your repo's `.github/workflows/` directory.**
2. **Update placeholder values** (e.g., `COMPANY`, `PRODUCT`, resource names, paths) to match your project.
3. **Add required secrets** to your GitHub repository (Azure credentials, API keys, etc.). See each workflow for required secrets.
4. **(Optional) Customize scripts** in `/scripts` for your environment or extend as needed.
5. **Push changes to trigger the workflows.**

### Example: Deploying a .NET Web API to Azure
- Use `workload-digitalproduct-app.yml` and set `HAS_WEB`, `HAS_API` and `HAS_SQL` for the components you have. Set the same `IAC_DEPLOYMENT_NAME` as the IaC workflow, and `HAS_E2E` to `true` to run an end-to-end test project against the deployed API.
- Ensure your repo contains a `.sln` and project files in the expected structure.
- Configure OIDC identifiers `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, plus YAML `SQL_ENTRA_ADMIN_GROUP_OBJECT_ID` for owned SQL (or an environment secret when YAML is empty). Provision contained database users before app CD; no SQL-password secrets are required.
- The workflow will build, test, publish, and deploy your app to Azure App Service, and (if using SQL) run EF Core migrations.

### Example: Deploying Infrastructure with Bicep
- Use `workload-digitalproduct-iac.yml` and set `MODE`.
- Place your Bicep templates and parameter files in the `.azure/` directory.
- Add Azure credentials as secrets.
- The workflow will create/validate/deploy resource groups and Bicep templates.

### Example: Publishing a NuGet Package
- Use `PRODUCT-nuget.yml`.
- Add your NuGet API key as a secret (`NUGET_API_KEY`).
- The workflow will build, test, pack, and publish your package to NuGet.org.
- Newer runs cancel older runs on the same ref. A canceled publication may be partial or skipped; check NuGet.org and rerun publication for any missing packages.

# Github Actions for Azure IaC and CI/CD

## Setting up GitHub Actions to Deploy to Azure

Follow these steps to configure your environment for GitHub Actions CI/CD and Azure deployment:

**Step 1: Create EEID Web and API App Registrations**

Use the provided PowerShell script to create both the Web and API app registrations in your Entra External ID (EEID) tenant. Replace the placeholders with your actual values:

```powershell
pwsh -File ./.azure/scripts/New-EntraDotnetSolution.ps1 \
	-EntraInstanceUrl "https://<your-tenant-name>.ciamlogin.com" \
	-TenantId "<your-tenant-id>" \
	-WebAppRegistrationName "<web-app-registration-name>" \
	-ApiAppRegistrationName "<api-app-registration-name>" \
	-WebProjectPath "./src/Presentation.Blazor" \
	-ApiProjectPath "./src/Presentation.WebApi" \
	-GenerateSecrets
```

This script will output the required IDs and URIs for your environment.

**Step 2: Set GitHub Environment Secrets**

Set the required secrets in your GitHub repository for the deployment workflows. You can use the provided script, replacing the placeholders with your actual values:

```powershell
$secrets = @{
	API_CLIENT_ID        = "<api-app-client-id>"
	AZURE_CLIENT_ID      = "<azure-client-id>"
	AZURE_OPENAI_APIKEY  = "<azure-openai-api-key>"
	AZURE_OPENAI_ENDPOINT = "<azure-openai-endpoint>"
	AZURE_SUBSCRIPTION_ID= "<azure-subscription-id>"
	AZURE_TENANT_ID      = "<azure-tenant-id>"
	E2E_CLIENT_ID        = "<e2e-app-client-id>"
	E2E_CLIENT_SECRET    = "<e2e-app-client-secret>"
	EEID_INSTANCE        = "<eeid-instance-url>"
	EEID_TENANT_ID       = "<eeid-tenant-id>"
	WEB_CLIENT_ID        = "<web-app-client-id>"
	WEB_CLIENT_SECRET    = "<web-app-client-secret>"
}

$secrets.GetEnumerator() | ForEach-Object {
	./.github/scripts/repo/New-GithubSecret.ps1 \
		-Owner <github-org-or-user> \
		-Repo <repo-name> \
		-Environment <environment-name> \
		-SecretName $_.Key \
		-SecretValue $_.Value
}
```

To upsert one secret across several repos or every repo of an owner (existing values are overwritten), use `-Repo a,b` or `-AllRepos`, add `-Environment development,production` for environment secrets, and preview with `-WhatIf`:

The uploader rejects empty values and fails if authentication, any target lookup, or any upload
fails. Skipped repositories/environments are reported as failures, not successful setup.
Values are passed to GitHub CLI through stdin rather than command-line arguments.

```powershell
./.github/scripts/repo/New-GithubSecret.ps1 -Owner <github-org-or-user> -AllRepos -Environment development,production -SecretName AZURE_OPENAI_APIKEY -SecretValue "<value>" -WhatIf
```

If you are using a hub-and-spoke topology, also set:

```powershell
PLATFORM_SUBSCRIPTION_ID="<platform-subscription-id>"
```

**Step 3: Federate Azure Subscription and GitHub Repo**

Run the following script to federate your Azure subscription with your GitHub repository. Replace the placeholders with your actual values:

```powershell
pwsh -File ./.github/scripts/repo/New-Github-Azure-Federation.ps1 \
	-TenantId "<azure-tenant-id>" \
	-SubscriptionId "<azure-subscription-id>" \
	-PrincipalName "<federated-identity-name>" \
	-Organization "<github-org-or-user>" \
	-Repository "<repo-name>" \
	-Environment "<environment-name>"
```

---

This setup ensures your GitHub Actions workflows can securely deploy to Azure using federated credentials and the required secrets.


# Best Practices & Recommendations
- **Keep secrets secure:** Use GitHub Secrets for all credentials and sensitive values.
- **Branch protection:** Enable branch protection and require PRs for main branch deployments.
- **Code scanning:** Enable CodeQL and secret scanning for security.
- **Environment separation:** Use GitHub Environments for dev/prod and restrict deployments appropriately.
- **Dependabot:** Enable Dependabot for dependency and security updates.
- **Customize as needed:** These templates are a starting point—adapt them for your org/project.

# Additional Resources
- [GitHub Actions for Azure](https://docs.microsoft.com/en-us/azure/developer/github/github-actions)
- [Azure Bicep Documentation](https://docs.microsoft.com/en-us/azure/azure-resource-manager/bicep/overview)
- [GitHub Actions Documentation](https://docs.github.com/en/actions)

---
