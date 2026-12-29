# CI/CD & Terraform Infrastructure (`willitscale/cicd-and-terraform`)

> **Visibility:** Private Skill Silk package (`"visibility": "private"`)

Path-filtered GitHub Actions CI/CD, last-successful-deploy SHA diffing, Terraform remote state auto-bootstrapping, provider binary caching, parallel Lambda updates, CloudFront OAC + Free-plan drift protection, Cognito schema ignore_changes, weekly zero-CVE sweeps, and grouped Dependabot config. Use when editing .github/workflows/ or infra/terraform.

## Contents

- `skill.json` — Skill Silk package manifest
- `SKILL.md` — Primary agent instruction entrypoint
- `references/07-cicd-and-operations.md`
- `assets/github/ci.yml`
- `assets/github/deploy.yml`
- `assets/github/security-patch.yml`
- `assets/github/dependabot.yml`
- `assets/terraform/cognito.tf`
- `assets/terraform/cloudfront-security-headers.tf`
- `assets/terraform/deploy-iam-policy.template.json`
- `assets/terraform/versions.tf`

## Using with Skill Silk

Requires a `SILK_TOKEN` belonging to the owning Skill Silk account:

```bash
SILK_TOKEN=<your-token> silk add willitscale/cicd-and-terraform
```

## Publishing / Syncing

1. Push this repository to a **private** GitHub repository at `https://github.com/willitscale/cicd-and-terraform`.
2. In your Skill Silk dashboard, link the repository with `skillPath: "."`.
3. Trigger **Sync Now** or push/release to publish immutable private archives.
