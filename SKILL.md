---
name: cicd-and-terraform
description: >-
  Path-filtered GitHub Actions CI/CD, last-successful-deploy SHA diffing,
  Terraform remote state auto-bootstrapping, provider binary caching,
  parallel Lambda updates, CloudFront OAC + Free-plan drift protection,
  Cognito schema ignore_changes, weekly zero-CVE sweeps, and grouped
  Dependabot config. Use when editing .github/workflows/ or infra/terraform.
---

# CI/CD & Terraform Infrastructure Skill

## 1. GitHub Actions CI (`ci.yml`)
- **Path-Based Change Detection**: Detect changed components (`backend` including `mcp/`, `sdk`, `frontend`, `infra`, `runner`) and skip unaffected jobs completely. Force all components when `ci.yml` itself changes.
- **Concurrency**: `cancel-in-progress: ${{ github.event_name == 'pull_request' }}`.
- **Unified Gate Job (`CI Status`)**: Aggregate all component jobs (`if: always()`) into a single required branch-protection check and write a Markdown table to `$GITHUB_STEP_SUMMARY`.
- **Caching & Speed**: Shallow checkout (`fetch-depth: 1` for build jobs), `npm ci --prefer-offline --no-audit --no-fund`, and cache `TF_PLUGIN_CACHE_DIR=/tmp/terraform-plugin-cache` keyed on `versions.tf`.
- **Public SEO & LLM Artifact Gate**: In `frontend-checks`, verify non-empty `robots.txt`, `sitemap.xml`, and `llms.txt` in the built/static site output (alongside `auditHtmlForSeoAndLlm()` in `npm test`).

## 2. Smart Component Deploy (`deploy.yml`)
- **Never Cancel Live Deploys**: Set `concurrency: { group: deploy-${{ github.ref }}, cancel-in-progress: false }` so Terraform state locks are never corrupted mid-apply.
- **Last-Successful-Deploy SHA Diffing**: Query the GitHub Actions API for the last successful push run on the branch and diff `LAST_SUCCESS_SHA..HEAD` so unshipped changes from a failed deploy are never silently skipped.
- **Skip Unnecessary Terraform Runs**:
  - Only run `terraform apply -auto-approve -input=false -parallelism=25` when `infra/*.tf` changed, on first-time bootstrap, or via `workflow_dispatch`.
  - For backend-only deploys, update Lambda functions directly in parallel via AWS CLI (`aws lambda update-function-code`).
  - For frontend/SDK-only deploys, read bucket & distribution outputs from remote state, sync to S3 (`--delete`), upload `llms.txt` and `llms-full.txt` (when present) with `--content-type "text/markdown; charset=utf-8"` (since `aws s3 sync` defaults `.txt` to `text/plain`), and trigger **targeted** CloudFront invalidations only for updated paths.
- **Auto-Bootstrapped Remote State**: Check if `<service-prefix>-tfstate-${ACCOUNT_ID}` exists; if missing, create it with versioning + public access block before `terraform init -backend-config`.
- **Scoped Deploy IAM Policy**: Attach a least-privilege `deploy-iam-policy.json` scoped to `<service-prefix>-*` ARNs with `iam:PassRole` restricted to `lambda.amazonaws.com` and `cognito-idp.amazonaws.com`.

## 3. Mandatory Terraform Gotchas & Invariants
1. **CloudFront Free-Plan Drift Protection**:
   Always include `lifecycle { ignore_changes = [web_acl_id, price_class] }` on `aws_cloudfront_distribution` so AWS-attached Free-plan WAF ACLs never cause `InvalidArgument` failures on update.
2. **Cognito Schema Immutability, Essentials Tier & 2FA Provisioning**:
   Use `templates/terraform/cognito.tf` for every service needing auth (`user_pool_tier = "ESSENTIALS"`, `mfa_configuration = "ON"` for admins and `"OPTIONAL"`/`"ON"` for users, TOTP enabled by default plus opt-in SES Email OTP with channel-separated `account_recovery_setting` and opt-in SNS SMS OTP with `ExternalId`), and always include `lifecycle { ignore_changes = [schema] }` and `string_attribute_constraints` on `aws_cognito_user_pool` because Cognito rejects in-place schema modifications.
3. **Lambda Function URL Dual Permissions**:
   When using `authorization_type = "NONE"`, attach **both** `lambda:InvokeFunctionUrl` (`function_url_auth_type = "NONE"`) AND `lambda:InvokeFunction` (`principal = "*"`) to prevent `403 Forbidden` responses.
4. **Non-Obvious Admin Path Provisioning**:
   When a service includes an admin page/portal, configure a non-obvious `var.admin_path` (e.g. an internal prefix like `/_cp/console` or preferably a high-entropy `random_id` / `random_password` slug — never `/admin*` or predictable top-level slugs), deploy admin static assets to `site/<admin-path>/` (never `site/admin/`), attach `Referrer-Policy: no-referrer` + `X-Robots-Tag: noindex, nofollow, noarchive`, and leave zero links or references to the admin path anywhere in the public site, `robots.txt`, or public bundles.
5. **ACM Certificate Region**:
   Provision CloudFront ACM certificates via `provider = aws.us_east_1` with `lifecycle { create_before_destroy = true }` and DNS validation in Route 53.
6. **Formatting Gate**: Always pass `terraform fmt -check -recursive && terraform init -backend=false && terraform validate`.

## 4. Automated Security Maintenance
- **Weekly Grouped Dependabot (`.github/dependabot.yml`)**: Schedule Monday `03:00 UTC`, group `minor` + `patch` updates, `open-pull-requests-limit: 2` across `npm`, `gomod`, `docker`, `terraform`, and `github-actions`.
- **Weekly Security Sweep (`.github/workflows/security-patch.yml`)**: Schedule Monday `04:00 UTC` on a single VM — runs `npm audit --audit-level=low`, `govulncheck` (with auto-PR only when a CVE is found), and shared-DB Trivy zero-CVE scans for container images.
