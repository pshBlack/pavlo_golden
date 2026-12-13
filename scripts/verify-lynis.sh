#!/usr/bin/env bash
# Phase 3 verification helper: SSH into an instance launched from the built
# AMI, run lynis, and pull the report back locally.
#
# Usage: ./scripts/verify-lynis.sh <instance-public-ip-or-dns> <ssh-key-path>
set -euo pipefail

HOST="${1:?usage: verify-lynis.sh <host> <ssh-key-path>}"
KEY="${2:?usage: verify-lynis.sh <host> <ssh-key-path>}"
OUT="lynis-report-$(date +%Y%m%d-%H%M%S).dat"

ssh -o StrictHostKeyChecking=accept-new -i "$KEY" ubuntu@"$HOST" '
  set -e
  sudo apt-get update -qq
  sudo apt-get install -y -qq lynis
  sudo lynis audit system --quiet
'

scp -o StrictHostKeyChecking=accept-new -i "$KEY" ubuntu@"$HOST":/var/log/lynis-report.dat "./$OUT"

echo "Report saved to $OUT"
grep -E '^(hardening_index|warning\[\])' "$OUT" || true
