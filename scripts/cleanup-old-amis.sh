#!/usr/bin/env bash
# Phase 4 AMI deprecation policy: keep the last N golden AMIs per
# architecture, deregister anything older and delete their backing
# snapshots so stale images don't pile up.
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
KEEP_LAST_N="${KEEP_LAST_N:-3}"

for ARCH in amd64 arm64; do
  IMAGE_IDS=$(aws ec2 describe-images \
    --owners self \
    --region "$REGION" \
    --filters "Name=tag:Type,Values=golden-ami" "Name=tag:Architecture,Values=$ARCH" \
    --query "reverse(sort_by(Images, &CreationDate))[${KEEP_LAST_N}:].ImageId" \
    --output text)

  for IMAGE_ID in $IMAGE_IDS; do
    [ -z "$IMAGE_ID" ] && continue
    SNAPSHOT_IDS=$(aws ec2 describe-images --region "$REGION" --image-ids "$IMAGE_ID" \
      --query "Images[0].BlockDeviceMappings[].Ebs.SnapshotId" --output text)

    echo "Deregistering $IMAGE_ID ($ARCH)"
    aws ec2 deregister-image --region "$REGION" --image-id "$IMAGE_ID"

    for SNAP in $SNAPSHOT_IDS; do
      [ -z "$SNAP" ] && continue
      echo "  deleting snapshot $SNAP"
      aws ec2 delete-snapshot --region "$REGION" --snapshot-id "$SNAP"
    done
  done
done
