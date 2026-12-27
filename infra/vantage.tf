# vantage.desiramirez.com: the VANTAGE web app. Static files from a private
# bucket, plus a cached, read-only relay to the public feeds it shows
# (/feed/<name>/*), because the app expects them on its own origin and the
# publishers ask for caching. The router function admits only the exact
# requests the app makes. Upload with scripts/deploy-vantage.sh.
# DNS is in Cloudflare; see the vantage_* outputs.

locals {
  vantage_host = "vantage.${var.site_domain}"

  # ttl is a floor: CloudFront caches this long even where the feed says
  # no-store. shield funnels every edge through one cache, for the two
  # publishers with strict request limits.
  vantage_feeds = {
    adsblol   = { host = "api.adsb.lol", ttl = 60, shield = true }             # 500 requests a day
    celestrak = { host = "celestrak.org", ttl = 7200, shield = true }          # one download per 2 h update
    donki     = { host = "ccmc.gsfc.nasa.gov", ttl = 900, shield = false }     # NASA solar storms
    swpc      = { host = "services.swpc.noaa.gov", ttl = 300, shield = false } # NOAA solar wind
    spdf      = { host = "spdf.gsfc.nasa.gov", ttl = 604800, shield = false }  # Voyager history, fixed
  }
}

resource "aws_s3_bucket" "vantage" {
  bucket = local.vantage_host
}

resource "aws_s3_bucket_public_access_block" "vantage" {
  bucket                  = aws_s3_bucket.vantage.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "vantage" {
  bucket = aws_s3_bucket.vantage.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

data "aws_iam_policy_document" "vantage_bucket" {
  statement {
    sid       = "AllowCloudFrontRead"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.vantage.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.vantage.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "vantage" {
  bucket = aws_s3_bucket.vantage.id
  policy = data.aws_iam_policy_document.vantage_bucket.json
}

resource "aws_acm_certificate" "vantage" {
  provider          = aws.us_east_1
  domain_name       = local.vantage_host
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Same flow as site_domain.tf: apply waits here until the CNAME from the
# vantage_acm_validation_records output is in Cloudflare.
resource "aws_acm_certificate_validation" "vantage" {
  provider        = aws.us_east_1
  certificate_arn = aws_acm_certificate.vantage.arn

  timeouts {
    create = "45m"
  }
}

resource "aws_cloudfront_function" "vantage_router" {
  name    = "${replace(local.vantage_host, ".", "-")}-router"
  runtime = "cloudfront-js-2.0"
  publish = true
  comment = "Feed allowlist and index.html for ${local.vantage_host}."
  code    = file("${path.module}/functions/vantage-router.js")
}

resource "aws_cloudfront_cache_policy" "vantage_feed" {
  for_each    = local.vantage_feeds
  name        = "${replace(local.vantage_host, ".", "-")}-${each.key}"
  comment     = "${each.value.host}: at most one request per ${each.value.ttl} s per cache"
  min_ttl     = each.value.ttl
  default_ttl = each.value.ttl
  max_ttl     = each.value.ttl

  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_brotli = true
    enable_accept_encoding_gzip   = true
    cookies_config { cookie_behavior = "none" }
    headers_config { header_behavior = "none" }
    query_strings_config { query_string_behavior = "all" }
  }
}

resource "aws_cloudfront_response_headers_policy" "vantage" {
  name    = "${replace(local.vantage_host, ".", "-")}-headers"
  comment = "Security headers for ${local.vantage_host}"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 63072000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }
    # scripts/serve-vantage.mjs reads this block, so local tests use the same rules.
    content_security_policy {
      content_security_policy = join(" ", [
        "default-src 'self';",
        "script-src 'self' 'wasm-unsafe-eval';",
        "worker-src 'self' blob:;",
        "connect-src 'self' data: blob: https://tiles.openfreemap.org https://tiles.mapterhorn.com;",
        "img-src 'self' data: blob:;",
        "style-src 'self' 'unsafe-inline';",
        "font-src 'self' data:;",
        "object-src 'none';",
        "base-uri 'self';",
        "form-action 'self';",
        "frame-ancestors 'none'",
      ])
      override = true
    }
    content_type_options { override = true }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
  }

  custom_headers_config {
    items {
      header   = "Permissions-Policy"
      value    = "geolocation=(), microphone=(), camera=(), payment=()"
      override = true
    }
  }
}

resource "aws_cloudfront_distribution" "vantage" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "${local.vantage_host}: VANTAGE app and its feed relay"
  default_root_object = "index.html"
  price_class         = var.price_class
  aliases             = [local.vantage_host]

  origin {
    domain_name              = aws_s3_bucket.vantage.bucket_regional_domain_name
    origin_id                = "s3-vantage"
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  dynamic "origin" {
    for_each = local.vantage_feeds
    content {
      domain_name = origin.value.host
      origin_id   = "feed-${origin.key}"
      custom_origin_config {
        http_port              = 80
        https_port             = 443
        origin_protocol_policy = "https-only"
        origin_ssl_protocols   = ["TLSv1.2"]
      }
      dynamic "origin_shield" {
        for_each = origin.value.shield ? [1] : []
        content {
          enabled              = true
          origin_shield_region = "us-west-2"
        }
      }
    }
  }

  default_cache_behavior {
    target_origin_id       = "s3-vantage"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id            = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized
    response_headers_policy_id = aws_cloudfront_response_headers_policy.vantage.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.vantage_router.arn
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.vantage_feeds
    iterator = feed
    content {
      path_pattern           = "/feed/${feed.key}/*"
      target_origin_id       = "feed-${feed.key}"
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true

      cache_policy_id            = aws_cloudfront_cache_policy.vantage_feed[feed.key].id
      response_headers_policy_id = aws_cloudfront_response_headers_policy.vantage.id

      function_association {
        event_type   = "viewer-request"
        function_arn = aws_cloudfront_function.vantage_router.arn
      }
    }
  }

  # CelesTrak asks callers to stop for at least 15 minutes after a 5xx, so a
  # failing feed is not asked again until then. The app shows a labelled
  # fallback meanwhile.
  dynamic "custom_error_response" {
    for_each = [500, 502, 503, 504]
    content {
      error_code            = custom_error_response.value
      error_caching_min_ttl = 900
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.vantage.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

output "vantage_acm_validation_records" {
  description = "CNAME to add in the site_domain Cloudflare zone (unproxied) to validate the VANTAGE cert."
  value = [
    for dvo in aws_acm_certificate.vantage.domain_validation_options : {
      name  = dvo.resource_record_name
      value = dvo.resource_record_value
      type  = dvo.resource_record_type
    }
  ]
}

output "vantage_distribution_id" {
  description = "CloudFront distribution for VANTAGE."
  value       = aws_cloudfront_distribution.vantage.id
}

output "vantage_cname_instruction" {
  description = "Cloudflare record for the app."
  value       = "In the ${var.site_domain} Cloudflare zone: CNAME 'vantage' -> '${aws_cloudfront_distribution.vantage.domain_name}' with PROXY OFF (grey cloud)."
}
