#!/bin/bash
# Compare two mount listings: mode/owner/size/name for all, mtime for non-dirs.
norm() { grep -v ' \./$' "$1" | awk '{ if ($1 ~ /^d/) {$4="-"; $5="-"} print }'; }
if diff <(norm "$1") <(norm "$2") > ${TMPDIR:-/tmp}/bkcm-cmp.diff; then echo "LISTINGS MATCH ($(wc -l < "$2") entries)"; else echo "LISTINGS DIFFER: $(grep -c '^[<>]' ${TMPDIR:-/tmp}/bkcm-cmp.diff) lines"; head -6 ${TMPDIR:-/tmp}/bkcm-cmp.diff; fi
