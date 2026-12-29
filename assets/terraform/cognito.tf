# ============================================================================
# Canonical AWS Cognito Dual-Pool Template (Tenant Users + Invite-Only Admins)
# with Two-Factor Authentication (2FA / MFA): Authenticator App (TOTP),
# Email OTP, and SMS OTP.
# Copy into infra/cognito.tf for every service requiring human/MCP authentication.
#
# Cost profile: AWS Cognito Essentials includes 10,000 free MAUs/month per
# pool ($0.00/month at idle and early scale) and unlocks Email MFA + OIDC
# amr/acr claims without Cognito Plus add-on charges.
#   - Authenticator App (TOTP): $0.00/month, enabled by default.
#   - Email OTP: Opt-in via Amazon SES (email_sending_account = "DEVELOPER").
#   - SMS OTP: Opt-in via Amazon SNS; configure an AWS SNS monthly spend limit
#     and API rate limiting to prevent SMS-pumping / toll-fraud charges.
# ============================================================================

variable "enable_admin_pool" {
  description = "Provision an isolated, invite-only Cognito User Pool for platform administrators."
  type        = bool
  default     = true
}

variable "user_mfa_configuration" {
  description = "2FA enforcement for tenant users: OPTIONAL (users can self-enroll in TOTP/Email/SMS) or ON (mandatory 2FA)."
  type        = string
  default     = "OPTIONAL"

  validation {
    condition     = contains(["OPTIONAL", "ON"], var.user_mfa_configuration)
    error_message = "user_mfa_configuration must be OPTIONAL or ON (OFF is prohibited for authenticated services)."
  }
}

variable "admin_mfa_configuration" {
  description = "2FA enforcement for platform administrators (must remain ON)."
  type        = string
  default     = "ON"

  validation {
    condition     = var.admin_mfa_configuration == "ON"
    error_message = "admin_mfa_configuration must remain ON for invite-only administrator pools."
  }
}

variable "enable_totp_mfa" {
  description = "Allow Authenticator App (TOTP) 2FA in the tenant users pool ($0.00/month default)."
  type        = bool
  default     = true
}

variable "enable_email_mfa" {
  description = "Allow Email OTP 2FA in the tenant users pool (requires Cognito Essentials + verified SES identity)."
  type        = bool
  default     = false
}

variable "enable_sms_mfa" {
  description = "Allow SMS OTP 2FA in the tenant users pool (opt-in; provisions Cognito->SNS IAM role with ExternalId)."
  type        = bool
  default     = false
}

variable "enable_admin_totp_mfa" {
  description = "Allow Authenticator App (TOTP) 2FA in the admin pool."
  type        = bool
  default     = true
}

variable "enable_admin_email_mfa" {
  description = "Allow Email OTP 2FA in the admin pool (requires verified SES identity)."
  type        = bool
  default     = false
}

variable "enable_admin_sms_mfa" {
  description = "Allow SMS OTP 2FA in the admin pool (opt-in; provisions Cognito->SNS IAM role with ExternalId)."
  type        = bool
  default     = false
}

variable "ses_source_arn" {
  description = "ARN of the verified Amazon SES identity used when Email MFA is enabled."
  type        = string
  default     = ""
}

variable "ses_from_email_address" {
  description = "Verified sender address (e.g. no-reply@<domain>) used when Email MFA is enabled."
  type        = string
  default     = ""
}

locals {
  enable_any_sms_mfa = var.enable_sms_mfa || (var.enable_admin_pool && var.enable_admin_sms_mfa)
}

# ----------------------------------------------------------------------------
# 0. Optional SNS IAM Role for SMS OTP 2FA (Zero cost when SMS MFA is disabled)
# ----------------------------------------------------------------------------
resource "random_id" "cognito_sms_external_id" {
  count       = local.enable_any_sms_mfa ? 1 : 0
  byte_length = 16
}

resource "aws_iam_role" "cognito_sms" {
  count = local.enable_any_sms_mfa ? 1 : 0
  name  = "${local.name_prefix}-cognito-sms"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "cognito-idp.amazonaws.com"
        }
        Action = "sts:AssumeRole"
        Condition = {
          StringEquals = {
            "sts:ExternalId" = random_id.cognito_sms_external_id[0].hex
          }
        }
      }
    ]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy" "cognito_sms" {
  count = local.enable_any_sms_mfa ? 1 : 0
  name  = "${local.name_prefix}-cognito-sms-publish"
  role  = aws_iam_role.cognito_sms[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = "*"
      }
    ]
  })
}

# ----------------------------------------------------------------------------
# 1. Tenant Users Pool (Self-service signup + mandatory email verification + 2FA)
# ----------------------------------------------------------------------------
resource "aws_cognito_user_pool" "users" {
  name                     = "${local.name_prefix}-users"
  user_pool_tier           = "ESSENTIALS"
  username_attributes      = ["email"]
  auto_verified_attributes = var.enable_sms_mfa ? ["email", "phone_number"] : ["email"]
  deletion_protection      = "ACTIVE"

  mfa_configuration          = var.user_mfa_configuration
  sms_authentication_message = var.enable_sms_mfa ? "Your verification code is {####}" : null

  software_token_mfa_configuration {
    enabled = var.enable_totp_mfa
  }

  dynamic "email_configuration" {
    for_each = var.ses_source_arn != "" ? [1] : []
    content {
      email_sending_account = "DEVELOPER"
      source_arn            = var.ses_source_arn
      from_email_address    = var.ses_from_email_address
    }
  }

  dynamic "email_mfa_configuration" {
    for_each = var.enable_email_mfa ? [1] : []
    content {
      subject = "Your verification code"
      message = "Your verification code is {####}"
    }
  }

  dynamic "sms_configuration" {
    for_each = var.enable_sms_mfa ? [1] : []
    content {
      external_id    = random_id.cognito_sms_external_id[0].hex
      sns_caller_arn = aws_iam_role.cognito_sms[0].arn
      sns_region     = var.aws_region
    }
  }

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 7
  }

  # Cognito forbids verified_email as the sole recovery channel when Email MFA is active.
  account_recovery_setting {
    dynamic "recovery_mechanism" {
      for_each = (
        var.enable_email_mfa && !var.enable_sms_mfa
        ? [{ name = "admin_only", priority = 1 }]
        : (
          var.enable_sms_mfa
          ? [
            { name = "verified_email", priority = 1 },
            { name = "verified_phone_number", priority = 2 }
          ]
          : [{ name = "verified_email", priority = 1 }]
        )
      )
      content {
        name     = recovery_mechanism.value.name
        priority = recovery_mechanism.value.priority
      }
    }
  }

  schema {
    name                     = "email"
    attribute_data_type      = "String"
    mutable                  = true
    required                 = true
    developer_only_attribute = false

    string_attribute_constraints {
      min_length = 3
      max_length = 256
    }
  }

  # Mandatory: Cognito rejects in-place schema modifications on subsequent applies
  lifecycle {
    ignore_changes = [schema]

    precondition {
      condition     = var.enable_totp_mfa || var.enable_email_mfa || var.enable_sms_mfa
      error_message = "At least one 2FA method (TOTP, Email OTP, or SMS OTP) must be enabled on the users pool."
    }

    precondition {
      condition     = !var.enable_email_mfa || (var.ses_source_arn != "" && var.ses_from_email_address != "")
      error_message = "enable_email_mfa requires ses_source_arn and ses_from_email_address (Cognito DEVELOPER SES mode)."
    }
  }

  tags = local.common_tags
}

resource "aws_cognito_user_pool_client" "users" {
  name         = "${local.name_prefix}-web-mcp-client"
  user_pool_id = aws_cognito_user_pool.users.id

  generate_secret               = false
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  explicit_auth_flows = [
    "ALLOW_USER_AUTH",
    "ALLOW_USER_SRP_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH"
  ]

  access_token_validity  = 1
  id_token_validity      = 1
  refresh_token_validity = 30

  token_validity_units {
    access_token  = "hours"
    id_token      = "hours"
    refresh_token = "days"
  }
}

# ----------------------------------------------------------------------------
# 2. Platform Administrators Pool (Isolated, Invite-Only, Mandatory 2FA)
# ----------------------------------------------------------------------------
resource "aws_cognito_user_pool" "admins" {
  count                    = var.enable_admin_pool ? 1 : 0
  name                     = "${local.name_prefix}-admins"
  user_pool_tier           = "ESSENTIALS"
  username_attributes      = ["email"]
  auto_verified_attributes = var.enable_admin_sms_mfa ? ["email", "phone_number"] : ["email"]
  deletion_protection      = "ACTIVE"

  mfa_configuration          = var.admin_mfa_configuration
  sms_authentication_message = var.enable_admin_sms_mfa ? "Your admin verification code is {####}" : null

  software_token_mfa_configuration {
    enabled = var.enable_admin_totp_mfa
  }

  dynamic "email_configuration" {
    for_each = var.ses_source_arn != "" ? [1] : []
    content {
      email_sending_account = "DEVELOPER"
      source_arn            = var.ses_source_arn
      from_email_address    = var.ses_from_email_address
    }
  }

  dynamic "email_mfa_configuration" {
    for_each = var.enable_admin_email_mfa ? [1] : []
    content {
      subject = "Your admin verification code"
      message = "Your admin verification code is {####}"
    }
  }

  dynamic "sms_configuration" {
    for_each = var.enable_admin_sms_mfa ? [1] : []
    content {
      external_id    = random_id.cognito_sms_external_id[0].hex
      sns_caller_arn = aws_iam_role.cognito_sms[0].arn
      sns_region     = var.aws_region
    }
  }

  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  password_policy {
    minimum_length                   = 16
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 3
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "admin_only"
      priority = 1
    }
  }

  schema {
    name                     = "email"
    attribute_data_type      = "String"
    mutable                  = true
    required                 = true
    developer_only_attribute = false

    string_attribute_constraints {
      min_length = 3
      max_length = 256
    }
  }

  lifecycle {
    ignore_changes = [schema]

    precondition {
      condition     = var.enable_admin_totp_mfa || var.enable_admin_email_mfa || var.enable_admin_sms_mfa
      error_message = "At least one 2FA method (TOTP, Email OTP, or SMS OTP) must be enabled on the admins pool."
    }

    precondition {
      condition     = !var.enable_admin_email_mfa || (var.ses_source_arn != "" && var.ses_from_email_address != "")
      error_message = "enable_admin_email_mfa requires ses_source_arn and ses_from_email_address (Cognito DEVELOPER SES mode)."
    }
  }

  tags = local.common_tags
}

resource "aws_cognito_user_pool_client" "admins" {
  count        = var.enable_admin_pool ? 1 : 0
  name         = "${local.name_prefix}-admin-client"
  user_pool_id = aws_cognito_user_pool.admins[0].id

  generate_secret               = false
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  explicit_auth_flows = [
    "ALLOW_USER_AUTH",
    "ALLOW_USER_SRP_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH"
  ]

  access_token_validity  = 1
  id_token_validity      = 1
  refresh_token_validity = 7

  token_validity_units {
    access_token  = "hours"
    id_token      = "hours"
    refresh_token = "days"
  }
}

# Wire into Lambda environment variables & outputs:
#   COGNITO_USER_POOL_ID       = aws_cognito_user_pool.users.id
#   COGNITO_CLIENT_ID          = aws_cognito_user_pool_client.users.id
#   COGNITO_ADMIN_USER_POOL_ID = var.enable_admin_pool ? aws_cognito_user_pool.admins[0].id : ""
#   COGNITO_ADMIN_CLIENT_ID    = var.enable_admin_pool ? aws_cognito_user_pool_client.admins[0].id : ""
#   COGNITO_MFA_METHODS        = join(",", compact([var.enable_totp_mfa ? "totp" : "", var.enable_email_mfa ? "email" : "", var.enable_sms_mfa ? "sms" : ""]))
#   (When SMS MFA is enabled, configure aws_sns_sms_preferences monthly_spend_limit and API rate limiting.)
