# Standard 07: CI/CD, Terraform & Operations

Fast, deterministic, low-cost delivery pipelines that protect production state and keep every dependency patched automatically.

---

## 1. Path-Filtered Continuous Integration (`ci.yml`)

Reference template: [`templates/github/ci.yml`](../templates/github/ci.yml).

1. **Change Detection**: Inspect `git diff --name-only` between base and head to set boolean outputs (`backend` including `mcp/`, `sdk`, `frontend`, `infra`, `runner`). Run all jobs if `ci.yml` itself changed or if base history is unavailable.
2. **Concurrency Cancellation**: Cancel superseded PR runs (`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`).
3. **Fast Pre-Flight**:
   - `fetch-depth: 1` on build/test jobs.
   - `npm ci --prefer-offline --no-audit --no-fund`.
   - Run `node scripts/check-syntax.mjs`, `npm run typecheck`, `npm test`, and `terraform fmt -check -recursive && terraform init -backend=false && terraform validate`.
   - Verify public site outputs contain non-empty `robots.txt`, `sitemap.xml`, and `llms.txt` (alongside `auditHtmlForSeoAndLlm()` in `npm test`).
   - Cache `TF_PLUGIN_CACHE_DIR=/tmp/terraform-plugin-cache` keyed on `versions.tf` (~400 MB saved per run).
4. **Unified Branch Protection Gate (`CI Status`)**: A final `if: always()` job verifies every upstream job is either `success` or `skipped` and prints a Markdown summary to `$GITHUB_STEP_SUMMARY`.

---

## 2. Smart Component Deployments (`deploy.yml`)

Reference template: [`templates/github/deploy.yml`](../templates/github/deploy.yml).

1. **Never Cancel Live Deploys**: Set `cancel-in-progress: false` on the deploy concurrency group so Terraform never aborts mid-apply and corrupts state.
2. **Last-Successful-Deploy SHA Diffing**:
   - Query GitHub Actions API for the latest `status=success` push run of `deploy.yml` on the target branch and diff `LAST_SUCCESS_SHA..HEAD`.
   - Guarantees changes from a previously failed deploy are never skipped on the next commit.
   - Skip deployment entirely if only docs or tests changed.
3. **Manual Override (`workflow_dispatch`)**: Accept an optional `components` input (`all` or comma-separated subset like `backend,frontend`).
4. **Component-Specific Fast Paths**:
   - **Infra (`infra/*.tf` changed or first bootstrap)**: Auto-create S3 remote state bucket `<service-prefix>-tfstate-<accountId>` (with public access blocked) if absent, run `terraform init -backend-config=...`, and `terraform apply -auto-approve -input=false -parallelism=25`.
   - **Backend-only**: Skip Terraform; update Lambda function code directly in parallel via AWS CLI (`aws lambda update-function-code`).
   - **Frontend / SDK-only**: Skip Terraform; read bucket & CloudFront distribution IDs from remote state, run `aws s3 sync --delete`, upload `llms.txt` and `llms-full.txt` (when present) with `Content-Type: text/markdown; charset=utf-8` per [Standard 09](./09-search-and-llm-optimization.md), and issue a **targeted** CloudFront invalidation for only the changed paths.

---

## 3. Mandatory Terraform Invariants

| Resource | Required Safeguard | Why |
| :--- | :--- | :--- |
| `aws_cloudfront_distribution` | `lifecycle { ignore_changes = [web_acl_id, price_class] }` | AWS CloudFront Free pricing plan attaches a managed WAF ACL and rejects `web_acl_id`/`price_class` updates |
| `aws_cognito_user_pool` | `user_pool_tier = "ESSENTIALS"`, `mfa_configuration` (`ON` admins / `OPTIONAL` or `ON` users), `lifecycle { ignore_changes = [schema] }` + `string_attribute_constraints` (see [`templates/terraform/cognito.tf`](../templates/terraform/cognito.tf)) | Enables 2FA (TOTP/Email/SMS) and protects against in-place schema update rejections |
| `aws_lambda_function_url` (`NONE`) | Both `lambda:InvokeFunctionUrl` AND `lambda:InvokeFunction` permissions | Missing either causes `403 Forbidden` |
| `aws_acm_certificate` (CloudFront) | `provider = aws.us_east_1` + `lifecycle { create_before_destroy = true }` | CloudFront strictly requires certificates in `us-east-1` |
| `aws_s3_bucket_policy` | `DenyInsecureTransport` (`aws:SecureTransport = false`) + OAC `AWS:SourceArn` | Enforces HTTPS-only and blocks direct S3 access |
| `aws_cloudwatch_log_group` | `retention_in_days = 14` (or omit creation if deploy IAM lacks `logs:CreateLogGroup`) | Prevents unbounded log storage bills |

---

## 4. Scoped Deploy IAM & Secrets

- Store only `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` (or OIDC role ARN) in the GitHub `production` environment secrets, with `AWS_REGION` (default `eu-west-2`) and `ENVIRONMENT` as environment variables.
- Attach a least-privilege IAM policy derived from [`templates/terraform/deploy-iam-policy.template.json`](../templates/terraform/deploy-iam-policy.template.json) scoped to `<service-prefix>-*` ARNs (`iam:PassRole` restricted to `lambda.amazonaws.com` and `cognito-idp.amazonaws.com`).

---

## 5. Automated Weekly Security Maintenance

- **Dependabot ([`templates/github/dependabot.yml`](../templates/github/dependabot.yml))**: Weekly Monday `03:00 UTC`, grouped `minor` + `patch` updates, `open-pull-requests-limit: 2`, covering `npm`, `gomod`, `docker`, `terraform`, and `github-actions`.
- **Zero-CVE Sweep ([`templates/github/security-patch.yml`](../templates/github/security-patch.yml))**: Weekly Monday `04:00 UTC` on a single runner — runs `npm audit --audit-level=low`, `govulncheck` (auto-opens a verified patch PR only when a CVE exists), and shared-DB Trivy container image scans (`--exit-code 1`).

---

## 6. Local Docker Deployment Option

For services that also support local workstation deployment without installing Terraform/AWS CLI locally (e.g. `./deploy.sh`):
- Run pinned official images (`node:22-alpine`, `hashicorp/terraform:1.10`, `amazon/aws-cli:2.22.0`).
- Track step content hashes in `.deploy-state` (gitignored) and use `terraform plan -detailed-exitcode` to skip unchanged steps unless `--force` is passed.
