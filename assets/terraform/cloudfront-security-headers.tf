# ============================================================================
# Canonical CloudFront Security Headers, OAC & Free-Plan Drift Protection
# Copy into infra/cloudfront.tf and adjust origins/CSP allowlists as needed.
# ============================================================================

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "${local.name_prefix}-site-oac"
  description                       = "OAC for private static site S3 bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_response_headers_policy" "security" {
  name    = "${local.name_prefix}-security-headers"
  comment = "Canonical HSTS, CSP, X-Frame-Options, nosniff, and Referrer-Policy"

  security_headers_config {
    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "DENY"
      override     = true
    }

    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }

    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      override                   = true
    }

    content_security_policy {
      content_security_policy = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com data:; img-src 'self' data:; connect-src 'self' https://cognito-idp.${var.aws_region}.amazonaws.com; frame-ancestors 'none'; object-src 'none'; base-uri 'self'; form-action 'self'"
      override                = true
    }
  }
}

# Example CloudFront distribution safeguards:
#
# resource "aws_cloudfront_distribution" "cdn" {
#   enabled             = true
#   is_ipv6_enabled     = true
#   default_root_object = "index.html"
#   price_class         = "PriceClass_100" # Cheapest tier (US, Canada, Europe)
#   http_version        = "http2and3"
#
#   # Mandatory: protects against CloudFront Free pricing plan WAF/price_class drift
#   lifecycle {
#     ignore_changes = [web_acl_id, price_class]
#   }
#
#   # Attach aws_cloudfront_response_headers_policy.security.id to every cache behavior.
# }
#
# Mandatory S3 bucket policy statements:
# 1. DenyInsecureTransport (Effect = "Deny", Condition = { Bool = { "aws:SecureTransport" = "false" } })
# 2. AllowCloudFrontOACRead (Principal = { Service = "cloudfront.amazonaws.com" }, Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.cdn.arn } })
#
# Static Search & LLM Discovery (zero Lambda cost):
# - Serve pre-rendered public HTML, `/robots.txt`, `/sitemap.xml`, `/llms.txt`, and `/llms-full.txt`
#   from the private S3 `site/` bucket via OAC, with real `404` responses on missing paths.
#
# Non-Obvious Admin Path Hardening (when an admin portal is present):
# - Configure a non-obvious `var.admin_path` (e.g. an internal prefix like `/_cp/console` or
#   preferably a high-entropy `random_id` / `random_password` slug — never `/admin`, `/ops`,
#   `/manage`, `/panel`, etc.) and deploy admin assets under `site/<admin-path>/`.
# - Never leave any links or references to admin pages anywhere on the public side of the site
#   (headers, footers, login menus, error pages, public JS bundles, `robots.txt`, `sitemap.xml`, or `llms.txt`).
# - Attach a dedicated admin response headers policy to the `/<admin-path>/*` CloudFront cache behavior:
#   - `referrer_policy = "no-referrer"` (prevents leaking the admin URL on outbound clicks)
#   - custom header `X-Robots-Tag = "noindex, nofollow, noarchive"`
#   - custom header `Cache-Control = "no-store"`
# - Return `404 Not Found` on predictable paths (`/admin`, `/wp-admin`, `/ops`, etc.) — never redirect.
