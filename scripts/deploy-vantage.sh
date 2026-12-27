#!/usr/bin/env bash
# Upload a VANTAGE build to vantage.desiramirez.com and refresh CloudFront.
#   scripts/deploy-vantage.sh <build folder> [--dry-run]
# Make the build with vantage-public.config.mjs (command at the top of that file).
set -euo pipefail
export MSYS_NO_PATHCONV=1
dir="${1:?build folder}"; dry=""; [[ "${2:-}" == "--dry-run" ]] && dry="--dryrun"
bucket="vantage.desiramirez.com"; region="us-west-2"
[[ -f "$dir/index.html" ]] || { echo "no index.html in $dir" >&2; exit 1; }
if grep -rqE "Ask the data \(AI\)|adsb\.fi,adsb\.lol" "$dir/assets"; then
  echo "not a public build; use vantage-public.config.mjs" >&2; exit 1
fi

# Hashed files first, the page last, so nobody gets a page whose files are missing.
aws s3 sync "$dir/assets/" "s3://$bucket/assets/" $dry --region $region --only-show-errors \
  --cache-control "public, max-age=31536000, immutable"
aws s3 sync "$dir/" "s3://$bucket/" $dry --region $region --only-show-errors --exclude "assets/*" --exclude "index.html" \
  --cache-control "public, max-age=86400"
aws s3 cp "$dir/index.html" "s3://$bucket/index.html" $dry --region $region --only-show-errors \
  --cache-control "public, max-age=0, must-revalidate" --content-type "text/html; charset=utf-8"
[[ -n "$dry" ]] && exit 0
id=$(aws cloudfront list-distributions --query "DistributionList.Items[?Aliases.Items != null && contains(Aliases.Items, '$bucket')].Id | [0]" --output text)
aws cloudfront create-invalidation --distribution-id "$id" --paths "/*" --query Invalidation.Status --output text
