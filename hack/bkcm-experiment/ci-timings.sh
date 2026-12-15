#!/bin/bash
# Read-only: print step durations and key BuildKit timings of a run attempt.
# Usage: ci-timings.sh <run-id> [attempt] [repo]
set -euo pipefail
run=$1; attempt=${2:-1}; repo=${3:-bk201/rancherd}
job=$(gh api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs" --jq '.jobs[0].id')
gh api "repos/$repo/actions/jobs/$job" --jq '
  def d: (.completed_at|fromdateiso8601) - (.started_at|fromdateiso8601);
  "job \(.conclusion) \(d)s", (.steps[] | "  \(d)s\t\(.name)")'
log=$(mktemp)
gh api "repos/$repo/actions/jobs/$job/logs" > "$log"
echo "-- cache / buildkit lines"
grep -E 'Cache (restored|saved|Size|hit)|Received [0-9]+ of|cache-hit|Cache not found|transferring context: .*done|sending tarball .*done|copying files .*done|^.{29}#[0-9]+ DONE [0-9.]+s|\[(build|test|validate) 1/1\]|\[(stage-0|extract|helper|stage-1) [0-9]/[0-9]\]|exporting to|real\s|took' "$log" \
  | sed -E 's/^[0-9T:.-]+Z //' | grep -vE 'DONE 0\.[0-9]s' | cut -c1-160
echo "-- go: downloading lines: $(grep -c 'go: downloading' "$log" || true)"
rm -f "$log"
