#!/usr/bin/env sh
set -eu

# Create the remote Terraform state bucket and initialize this Terraform root.
# Run from any directory after configuring AWS credentials.
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
AWS_REGION=eu-west-2
STATE_BUCKET="s3-capstone-eks12345-eu-west-2"

# Create the bucket only when it is not already accessible in this account.
if aws s3api head-bucket --bucket "$STATE_BUCKET" >/dev/null 2>&1; then
  :
else
  aws s3api create-bucket \
    --bucket "$STATE_BUCKET" \
    --region "$AWS_REGION" \
    --create-bucket-configuration "LocationConstraint=$AWS_REGION"
fi

aws s3api put-bucket-versioning \
  --bucket "$STATE_BUCKET" \
  --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption \
  --bucket "$STATE_BUCKET" \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
aws s3api put-public-access-block \
  --bucket "$STATE_BUCKET" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

terraform -chdir="$SCRIPT_DIR" init -input=false -reconfigure -backend-config=backend.hcl \
  -backend-config="bucket=$STATE_BUCKET"
