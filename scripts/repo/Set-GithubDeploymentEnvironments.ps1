<#
.SYNOPSIS
Ensures development exists and production has a required GitHub reviewer.
.DESCRIPTION
Preserves existing production reviewers and protection settings. When production has no
reviewer, the authenticated GitHub user becomes the reviewer. Private repositories need
an eligible GitHub Enterprise plan for required reviewers to be enforced.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Owner,
    [Parameter(Mandatory)][string]$Repo,
    [string[]]$ProductionReviewers = @('goodtocode'),
    [bool]$PreventProductionSelfReview = $false
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$repository = "$Owner/$Repo"

$repositoryJson = gh api "repos/$repository" 2>&1
if ($LASTEXITCODE -ne 0) { throw "Cannot inspect GitHub repository $repository." }
$repositoryInfo = $repositoryJson | ConvertFrom-Json

if ($repositoryInfo.private) {
    if ($repositoryInfo.owner.type -eq 'Organization') {
        $accountJson = gh api "orgs/$Owner" 2>&1
    }
    else {
        $accountJson = gh api user 2>&1
    }
    if ($LASTEXITCODE -ne 0) { throw "Cannot verify the GitHub plan for $Owner; production approval may not be enforced." }
    $account = $accountJson | ConvertFrom-Json
    if ($repositoryInfo.owner.type -ne 'Organization' -and $account.login -ne $Owner) {
        throw "Cannot verify the GitHub plan for $Owner using the authenticated account."
    }
    if (-not $account.PSObject.Properties['plan'] -or -not $account.plan -or -not $account.plan.PSObject.Properties['name']) {
        throw "Cannot verify the GitHub plan for $Owner; production approval may not be enforced."
    }
    if ($account.plan.name -notin @('enterprise', 'business_plus')) {
        throw "Private repository $repository requires a GitHub Enterprise plan for production required reviewers."
    }
}

$pagesJson = gh api "repos/$repository/environments?per_page=100" --paginate --slurp 2>&1
if ($LASTEXITCODE -ne 0) { throw "Cannot list GitHub environments for $repository; existing protection settings were not changed." }
$environments = @(($pagesJson | ConvertFrom-Json) | ForEach-Object { $_.environments })
$development = $environments | Where-Object { $_.name -eq 'development' } | Select-Object -First 1
$production = $environments | Where-Object { $_.name -eq 'production' } | Select-Object -First 1

if (-not $development) {
    gh api --method PUT "repos/$repository/environments/development" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Cannot create the development environment for $repository." }
    Write-Host "Created development environment for $repository."
}
else {
    Write-Host "Development environment already exists for $repository."
}

$normalizedReviewers = @($ProductionReviewers |
    ForEach-Object { $_.Trim().TrimStart('@') } |
    Where-Object { $_ } |
    Select-Object -Unique)
if ($normalizedReviewers.Count -eq 0) {
    throw 'At least one production reviewer is required.'
}

if ($production) {
    $unsupportedRules = @($production.protection_rules | Where-Object { $_.type -notin @('wait_timer', 'required_reviewers') })
    if ($unsupportedRules.Count -gt 0) {
        throw "Production has additional protection rules; configure required reviewers in GitHub without changing those rules."
    }
}

$reviewers = @(
    foreach ($reviewerLogin in $normalizedReviewers) {
        $reviewerJson = gh api "users/$reviewerLogin" 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Cannot resolve production reviewer '$reviewerLogin'." }
        $reviewer = $reviewerJson | ConvertFrom-Json
        if (-not $reviewer.PSObject.Properties['id'] -or -not $reviewer.id) {
            throw "GitHub did not return an ID for production reviewer '$reviewerLogin'."
        }
        @{ type = 'User'; id = $reviewer.id }
    }
)

$deploymentBranchPolicy = @{
    protected_branches = $false
    custom_branch_policies = $true
}

$body = @{
    reviewers = $reviewers
    prevent_self_review = $PreventProductionSelfReview
    deployment_branch_policy = $deploymentBranchPolicy
}
if ($production) {
    $timer = $production.protection_rules | Where-Object { $_.type -eq 'wait_timer' } | Select-Object -First 1
    if ($timer) { $body.wait_timer = $timer.wait_timer }
}
$resultJson = ($body | ConvertTo-Json -Depth 10 -Compress) | gh api --method PUT "repos/$repository/environments/production" --input - 2>&1
if ($LASTEXITCODE -ne 0) { throw "Cannot configure required production reviewers for $repository." }
$result = $resultJson | ConvertFrom-Json
$resultReviewerIds = @($result.protection_rules |
    Where-Object { $_.type -eq 'required_reviewers' } |
    ForEach-Object { $_.reviewers } |
    Where-Object { $_.type -eq 'User' } |
    ForEach-Object { [int]$_.reviewer.id })
$missingReviewers = @($reviewers.id | Where-Object { $_ -notin $resultReviewerIds })
if ($missingReviewers.Count -gt 0) {
    throw "GitHub did not confirm all required production reviewers for $repository."
}
if ($result.deployment_branch_policy.custom_branch_policies -ne $true) {
    throw "GitHub did not enable custom production deployment branch policies for $repository."
}
if ($production) {
    $resultTimer = $result.protection_rules | Where-Object { $_.type -eq 'wait_timer' } | Select-Object -First 1
    if ($timer -and (-not $resultTimer -or $resultTimer.wait_timer -ne $timer.wait_timer)) {
        throw 'GitHub did not preserve the production wait timer; review environment settings.'
    }
    if ($production.PSObject.Properties['can_admins_bypass'] -and
        (-not $result.PSObject.Properties['can_admins_bypass'] -or $result.can_admins_bypass -ne $production.can_admins_bypass)) {
        throw 'GitHub did not preserve the production administrator bypass setting; review environment settings.'
    }
}

$existingPoliciesJson = gh api "repos/$repository/environments/production/deployment-branch-policies" 2>&1
if ($LASTEXITCODE -ne 0) { throw "Cannot list production deployment branch policies for $repository." }
$existingPolicies = (($existingPoliciesJson | ConvertFrom-Json).branch_policies | ForEach-Object { $_.name })
if ($existingPolicies -notcontains '*') {
    $policyJson = (@{ name = '*' } | ConvertTo-Json -Compress) |
        gh api --method POST "repos/$repository/environments/production/deployment-branch-policies" --input - 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Cannot allow approved feature-branch previews for $repository." }
}

Write-Host "Production requires approval from $($normalizedReviewers -join ', ') for $repository. Approved preview deployments are permitted from all branches. GitHub administrators may bypass protection if that environment permits it."
