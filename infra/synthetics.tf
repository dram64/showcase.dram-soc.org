# CloudWatch Synthetics canary — probes 3 pages once a day from us-west-2 and
# verifies each returns 200 with the expected marker string. Failure fires
# a CloudWatch alarm → SNS topic (shared with cost alerts).

resource "aws_s3_bucket" "canary_artifacts" {
  bucket        = "${var.domain}-canary"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "canary_artifacts" {
  bucket                  = aws_s3_bucket.canary_artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "canary_artifacts" {
  bucket = aws_s3_bucket.canary_artifacts.id
  rule {
    id     = "expire-old-screenshots"
    status = "Enabled"
    filter {}
    expiration { days = 14 }
  }
}

# aws_synthetics_canary has no source_code_hash and only diffs zip_file as a
# path string, so a script edit under a fixed zip name never reaches AWS.
# Hashing the source into the name gives every edit a new path.
locals {
  canary_src = "${path.module}/lambdas/canary"
  canary_src_hash = sha1(join("", [
    for f in fileset(local.canary_src, "**") : filesha1("${local.canary_src}/${f}")
  ]))
}

data "archive_file" "canary_zip" {
  type        = "zip"
  source_dir  = local.canary_src
  output_path = "${path.module}/build/canary-${substr(local.canary_src_hash, 0, 12)}.zip"
}

resource "aws_iam_role" "canary" {
  name = "${replace(var.domain, ".", "-")}-canary"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "canary" {
  role = aws_iam_role.canary.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:PutObject",
          "s3:GetBucketLocation",
          "s3:ListAllMyBuckets",
        ]
        Resource = [
          aws_s3_bucket.canary_artifacts.arn,
          "${aws_s3_bucket.canary_artifacts.arn}/*",
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:CreateLogGroup", "logs:PutLogEvents"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "cloudwatch:PutMetricData"
        Resource = "*"
        Condition = {
          StringEquals = {
            "cloudwatch:namespace" = "CloudWatchSynthetics"
          }
        }
      },
    ]
  })
}

resource "aws_synthetics_canary" "portfolio" {
  name                 = substr(replace(var.domain, ".", "-"), 0, 21)
  artifact_s3_location = "s3://${aws_s3_bucket.canary_artifacts.bucket}/"
  execution_role_arn   = aws_iam_role.canary.arn
  runtime_version      = "syn-nodejs-puppeteer-9.1"
  handler              = "index.handler"
  zip_file             = data.archive_file.canary_zip.output_path
  start_canary         = true

  # Once a day, 30 min before the 03:00 UTC digest, so /status shows a fresh
  # run. Hourly ran past the 100-runs/month free tier and published metrics
  # every hour (~$2/month for a static site); daily stays near $0.
  schedule {
    expression          = "cron(30 2 * * ? *)"
    duration_in_seconds = 0
  }

  run_config {
    timeout_in_seconds = 60
    memory_in_mb       = 1024
    active_tracing     = true
  }

  success_retention_period = 14
  failure_retention_period = 30
}

# One run a day, so a one-day period, and missing data keeps the last state.
# With "breaching", every window without a run would flip the alarm
# ALARM/OK (and send an email each way); now it changes only when a run
# passes or fails.
resource "aws_cloudwatch_metric_alarm" "canary_failed" {
  alarm_name          = "${replace(var.domain, ".", "-")}-canary-failed"
  alarm_description   = "showcase.dram-soc.org canary failed its latest daily run"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "SuccessPercent"
  namespace           = "CloudWatchSynthetics"
  period              = 86400
  statistic           = "Average"
  threshold           = 100
  treat_missing_data  = "missing"

  dimensions = {
    CanaryName = aws_synthetics_canary.portfolio.name
  }

  alarm_actions = [aws_sns_topic.cost_alerts.arn]
  ok_actions    = [aws_sns_topic.cost_alerts.arn]
}
