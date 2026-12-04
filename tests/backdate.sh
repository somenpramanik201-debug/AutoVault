#!/usr/bin/env bash
# =============================================================================
#  tests/backdate.sh - DEMO/TEST helper: make a catalogued backup look N days old
# =============================================================================
#  Usage:  bash tests/backdate.sh ID DAYS [path/to/catalogue.db]
#  Why:    retention cleanup decides by the creation time stored in the
#          catalogue, so to demonstrate cleanup without waiting a week we
#          rewrite that one field (field 4 = epoch seconds).
#  Only edit a catalogue of TEST backups.
# =============================================================================
set -u
id="${1:-}" days="${2:-}"
cat_file="${3:-$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)/backups/catalogue.db}"
if [[ ! "$id" =~ ^[0-9]+$ || ! "$days" =~ ^[0-9]+$ || ! -f "$cat_file" ]]; then
    echo "Usage: bash tests/backdate.sh ID DAYS [catalogue.db]" >&2
    exit 2
fi
old=$(($(date +%s) - days * 86400 - 60))
tmp="$cat_file.bd.$$"
awk -F'|' -v OFS='|' -v id="$id" -v e="$old" '!/^#/ && $1 == id { $4 = e; found = 1 } { print } END { exit !found }' "$cat_file" > "$tmp" || {
    rm -f -- "$tmp"; echo "Backup ID $id not found in $cat_file" >&2; exit 6; }
mv -- "$tmp" "$cat_file"
echo "Backup #$id now looks $days day(s) old."
