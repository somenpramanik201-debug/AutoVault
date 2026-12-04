#!/usr/bin/env bash
# =============================================================================
#  tests/run_tests.sh - automated test suite for AutoVault
# =============================================================================
#  Usage:   bash tests/run_tests.sh [--keep] [--real-cron]
#             --keep       do not delete the temporary sandbox afterwards
#             --real-cron  also test against your REAL crontab (it is saved first,
#                          only the AutoVault line is added/removed, and the table
#                          is compared with the saved copy at the end)
#
#  SAFETY: every test runs in a throw-away sandbox under $TMPDIR (default /tmp)
#  with its own configuration (via $AUTOVAULT_CONF).  Your Documents folder and
#  your real AutoVault config/backups are never touched.  The default cron tests
#  use a harmless stand-in "crontab" program.
#
#  Each test prints: objective, procedure, expected result, then PASS/FAIL
#  lines.  The script exits 0 only if every check passed.
# =============================================================================
# shellcheck disable=SC2016,SC2012,SC2010  # test code: single-quoted "bash -c" snippets are intentional; names here are plain ASCII
set -u

ROOT="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
KEEP=0; REAL_CRON=0
for a in "$@"; do
    case "$a" in --keep) KEEP=1 ;; --real-cron) REAL_CRON=1 ;; *) echo "unknown option $a"; exit 2 ;; esac
done

SB=$(mktemp -d "${TMPDIR:-/tmp}/autovault-tests.XXXXXX") || exit 1
chmod 755 "$SB"
cp -a "$ROOT" "$SB/proj"                       # copy used for the permission tests
chmod -R a+rX "$SB/proj"
AV="$ROOT/autovault.sh"
export NO_COLOR=1
unset AUTOVAULT_CONF

PASS=0; FAIL=0; SKIP=0; TESTNO=0
OUT=""; RC=0; E=""

finish() {
    chmod -R u+rwX "$SB" 2> /dev/null
    [[ "$KEEP" -eq 1 ]] && { echo "Sandbox kept: $SB"; return; }
    rm -rf -- "$SB"
}
trap finish EXIT

# ---------------------------------------------------------------- helpers ----
t_start() {   # title objective procedure expected
    TESTNO=$((TESTNO + 1))
    printf '\n=== TEST %02d: %s\n' "$TESTNO" "$1"
    printf '    Objective : %s\n    Procedure : %s\n    Expected  : %s\n' "$2" "$3" "$4"
}
ok()  { printf '    [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
bad() {
    printf '    [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1))
    [[ -n "$OUT" ]] && printf '%s\n' "$OUT" | tail -n 10 | sed 's/^/           | /'
}
skip() { printf '    [SKIP] %s\n' "$1"; SKIP=$((SKIP + 1)); }
check() { local d="$1"; shift; if "$@" > /dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

run()  { OUT=$("$@" 2>&1); RC=$?; }                 # capture output + exit code
rc_is()   { [[ "$RC" -eq "$1" ]]; }
out_has() { [[ "$OUT" == *"$1"* ]]; }
out_not() { [[ "$OUT" != *"$1"* ]]; }
exists()  { [[ -e "$1" ]]; }
absent()  { [[ ! -e "$1" ]]; }
same_tree() { diff -r -- "$1" "$2"; }
log_has() { grep -qF -- "$1" "$E/out/logs/autovault.log"; }
count_cat() { awk -F'|' '!/^#/ && NF >= 11' "$E/out/backups/catalogue.db" | wc -l; }
field() { awk -F'|' -v id="$1" -v n="$2" '!/^#/ && $1 == id { print $n }' "$E/out/backups/catalogue.db"; }

write_conf() {   # dir [retention] [source]
    cat > "$1/test.conf" << EOF
SOURCE_DIR="${3:-$1/data}"
BACKUP_DIR="$1/out/backups"
CHECKSUM_DIR="$1/out/checksums"
RESTORE_DIR="$1/out/restore"
LOG_FILE="$1/out/logs/autovault.log"
CRON_LOG="$1/out/logs/cron.log"
RETENTION_DAYS=${2:-7}
COMPRESSION="gzip"
CRON_SCHEDULE="0 20 * * *"
SCHEDULED_BACKUP_TYPE="full"
AUTO_CLEANUP="yes"
EOF
}
new_env() {      # name [retention]  -> sets E, exports AUTOVAULT_CONF
    E="$SB/$1"; rm -rf "$E"; mkdir -p "$E/data"
    write_conf "$E" "${2:-7}"
    chmod 644 "$E/test.conf"
    export AUTOVAULT_CONF="$E/test.conf"
}
make_data() {
    local d="$1"
    mkdir -p "$d/docs" "$d/src"
    printf 'Quarterly report v1\n' > "$d/docs/report.txt"
    seq 1 2000 > "$d/docs/numbers.txt"
    printf '#!/bin/sh\necho hi\n' > "$d/src/run.sh"; chmod 755 "$d/src/run.sh"
    printf 'file name with spaces\n' > "$d/docs/file with spaces.txt"
    head -c 20000 /dev/urandom > "$d/docs/random.bin"
    ln -s docs/report.txt "$d/link-to-report"
}
backdate() {     # ID DAYS : pretend a backup was created DAYS ago (simulates old backups)
    local old=$(($(date +%s) - $2 * 86400 - 60)) tmp="$E/out/backups/catalogue.db.bd"
    awk -F'|' -v OFS='|' -v id="$1" -v e="$old" '!/^#/ && $1 == id { $4 = e } { print }' "$E/out/backups/catalogue.db" > "$tmp"
    mv "$tmp" "$E/out/backups/catalogue.db"
}
restored_dir() { ls -d "$E/out/restore/restore_${1}_"* 2> /dev/null | tail -n 1; }
as_user() {      # run as an unprivileged user (needed because root ignores permissions)
    if ((EUID == 0)); then setpriv --reuid=65534 --regid=65534 --clear-groups env HOME="$SB" "$@"; else "$@"; fi
}

# Stand-in crontab (file backed) so tests never touch a real crontab by default
SHIM="$SB/shim"; mkdir -p "$SHIM"
cat > "$SHIM/crontab" << 'EOF'
#!/bin/bash
F="${SHIM_TABLE:?}"
case "${1:-}" in
    -l) if [[ -f "$F" ]]; then cat "$F"; else echo "no crontab for $(id -un)" >&2; exit 1; fi ;;
    -r) rm -f "$F" ;;
    *)  cp -- "$1" "$F" ;;
esac
EOF
chmod +x "$SHIM/crontab"

echo "AutoVault test suite   ($(date '+%Y-%m-%d %H:%M:%S'))   sandbox: $SB"
echo "Running as: $(id -un) (uid $EUID)"

# =============================================================================
#  Main lifecycle environment (tests 1-10)
# =============================================================================
new_env main
make_data "$E/data"

t_start "Successful full backup" \
    "A full tar.gz backup is created, checksummed, catalogued and logged." \
    "./autovault.sh --full" \
    "exit 0; backup_*.tar.gz + .sha256 exist; catalogue has 1 FULL; log has [SUCCESS]"
run "$AV" --full
check "exit code 0" rc_is 0
ARCH=$(ls "$E"/out/backups/backup_*.tar.gz 2> /dev/null | head -n 1)
check "archive created: ${ARCH##*/}" exists "$ARCH"
check "checksum file created" exists "$E/out/checksums/${ARCH##*/}.sha256"
check "catalogue has exactly one FULL entry" test "$(field 1 2)" = FULL -a "$(count_cat)" -eq 1
check "log contains [SUCCESS] Backup created" log_has "[SUCCESS] Backup created: ID=1"
check "new backup was auto-verified" out_has "VERIFIED"
check "no temp files left behind" test -z "$(find "$E/out" -name '.tmp_*')"
cp -a "$E/data" "$E/state_full"

t_start "Successful incremental backup (baseline)" \
    "The first incremental run creates the baseline snapshot of a new chain." \
    "./autovault.sh --incremental" \
    "exit 0; incr_* directory exists; says baseline; every file copied"
run "$AV" --incremental
check "exit code 0" rc_is 0
check "reported as baseline" out_has "baseline"
SNAP2=$E/out/backups/$(field 2 3)
check "snapshot directory exists" test -d "$SNAP2"
check "snapshot content equals source" same_tree "$E/data" "$SNAP2"
check "manifest exists in checksums/" exists "$E/out/checksums/$(field 2 3).sha256"
check "catalogue: INCR with parent '-'" test "$(field 2 2)" = INCR -a "$(field 2 8)" = "-"
cp -a "$E/data" "$E/state_base"

t_start "New file detection" \
    "A file created after the previous snapshot is stored by the next incremental run." \
    "echo ... > data/newfile.txt ; ./autovault.sh --incremental" \
    "output lists '+ new newfile.txt'; 1 new; unchanged files are hard links"
printf 'brand new file\n' > "$E/data/newfile.txt"
run "$AV" --incremental
check "exit code 0" rc_is 0
check "newfile.txt reported as new" out_has "+ new       newfile.txt"
check "summary says 1 new, 0 modified, 0 deleted" out_has "1 new, 0 modified, 0 deleted"
SNAP3=$E/out/backups/$(field 3 3)
check "snapshot contains newfile.txt" exists "$SNAP3/newfile.txt"
check "parent of #3 is #2" test "$(field 3 8)" = 2
check "unchanged file is a HARD LINK to previous snapshot (no extra space)" test "$SNAP3/docs/random.bin" -ef "$SNAP2/docs/random.bin"
check "new data stored is far smaller than the snapshot" test "$(field 3 7)" -lt "$(field 3 6)"
cp -a "$E/data" "$E/state3"

t_start "Modified file detection" \
    "A changed file is stored again; the older snapshot keeps the OLD version." \
    "echo 'v2' >> data/docs/report.txt ; ./autovault.sh --incremental" \
    "output lists '~ modified docs/report.txt'; old snapshot unchanged"
printf 'Quarterly report v2 - revised\n' >> "$E/data/docs/report.txt"
run "$AV" --incremental
check "exit code 0" rc_is 0
check "report.txt reported as modified" out_has "~ modified  docs/report.txt"
SNAP4=$E/out/backups/$(field 4 3)
check "new snapshot has the new text" grep -q 'revised' "$SNAP4/docs/report.txt"
check "previous snapshot still has the OLD text (not corrupted)" bash -c '! grep -q revised "$1"' _ "$SNAP3/docs/report.txt"
check "previous snapshot still verifies" bash -c '"$0" --verify 3 >/dev/null' "$AV"
cp -a "$E/data" "$E/state4"

t_start "Deleted file handling" \
    "A file deleted from the source is absent from the new snapshot but still present in older ones." \
    "rm data/docs/numbers.txt ; ./autovault.sh --incremental" \
    "output lists '- deleted docs/numbers.txt'; snapshot #5 lacks it; #4 keeps it"
rm "$E/data/docs/numbers.txt"
run "$AV" --incremental
check "exit code 0" rc_is 0
check "numbers.txt reported as deleted" out_has "- deleted   docs/numbers.txt"
SNAP5=$E/out/backups/$(field 5 3)
check "absent from the newest snapshot" absent "$SNAP5/docs/numbers.txt"
check "still present in the previous snapshot (history kept)" exists "$SNAP4/docs/numbers.txt"
cp -a "$E/data" "$E/state5"

t_start "Backup listing" \
    "The catalogue-based list shows ID, name, type, time, size and integrity." \
    "./autovault.sh --list" \
    "5 rows: 1 Full, 1 Incr (baseline), 3 Incr (after #n); status VERIFIED"
run "$AV" --list
check "exit code 0" rc_is 0
check "header has all columns" bash -c '[[ "$1" == *ID*TYPE*CREATED*SIZE*STATUS* ]]' _ "$OUT"
check "shows the full backup" out_has "Full"
check "shows baseline" out_has "Incr (baseline)"
check "shows chain link 'after #4'" out_has "Incr (after #4)"
check "five backups reported" out_has "5 backups catalogued"
check "integrity column shows VERIFIED" out_has "VERIFIED"

t_start "Successful SHA-256 verification" \
    "Verification passes for untouched backups and matches a manual sha256sum." \
    "./autovault.sh --verify 1 ; ./autovault.sh --verify all ; sha256sum -c <file>" \
    "[ VERIFIED ], exit 0 everywhere"
run "$AV" --verify 1
check "full backup: exit 0 and VERIFIED" bash -c '[[ $1 -eq 0 && $2 == *"VERIFIED"* ]]' _ "$RC" "$OUT"
run "$AV" --verify all
check "verify all: exit 0, 5 verified, 0 failed" bash -c '[[ $1 -eq 0 && $2 == *"5 verified, 0 failed"* ]]' _ "$RC" "$OUT"
check "manual 'sha256sum -c' agrees" bash -c 'cd "$1" && sha256sum -c --status "$2"' _ "$E/out/backups" "$E/out/checksums/${ARCH##*/}.sha256"
check "log has [VERIFY] Integrity verified" log_has "[VERIFY] Integrity verified: ID=1"

t_start "Corrupted backup detection" \
    "Any change to a TEST backup (archive or snapshot) makes verification FAIL." \
    "append bytes to a TEST archive; edit / add / delete files in a snapshot; ./autovault.sh --verify ID" \
    "[ FAILED ], exit 5, status FAILED in listing, restore refused; repaired copy verifies again"
run "$AV" --full                                   # ID 6 = the TEST backup
T6=$E/out/backups/$(field 6 3)
cp -- "$T6" "$E/test6.good"
printf 'tampered' >> "$T6"
run "$AV" --verify 6
check "tampered archive: exit code 5" rc_is 5
check "tampered archive: FAILED message" out_has "FAILED"
run "$AV" --list
check "listing marks it FAILED" out_has "FAILED"
run "$AV" --restore 6
check "restore of corrupted backup refused (exit 5)" rc_is 5
check "nothing was extracted" test -z "$(restored_dir 6)"
cp -f -- "$E/test6.good" "$T6"
run "$AV" --verify 6
check "repaired archive verifies again" rc_is 0
# --- snapshot: modified file
chmod u+w "$SNAP5/docs/report.txt"; cp -- "$SNAP5/docs/report.txt" "$E/report.good"
printf 'evil' >> "$SNAP5/docs/report.txt"
run "$AV" --verify 5
check "modified snapshot file detected (exit 5)" rc_is 5
check "(shared hard link: older snapshot #4 is also flagged)" bash -c '"$0" --verify 4 >/dev/null 2>&1; [[ $? -eq 5 ]]' "$AV"
cat "$E/report.good" > "$SNAP5/docs/report.txt"
# --- snapshot: added file
printf 'x' > "$SNAP5/intruder.txt"
run "$AV" --verify 5
check "added file detected (exit 5)" rc_is 5
rm -f "$SNAP5/intruder.txt"
# --- missing checksum file
mv "$E/out/checksums/$(field 5 3).sha256" "$E/manifest.bak"
run "$AV" --verify 5
check "missing checksum file detected (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *"checksum file is missing"* ]]' _ "$RC" "$OUT"
mv "$E/manifest.bak" "$E/out/checksums/$(field 5 3).sha256"
run "$AV" --verify all
check "after repairs everything verifies again" bash -c '[[ $1 -eq 0 && $2 == *"6 verified, 0 failed"* ]]' _ "$RC" "$OUT"

t_start "Successful restoration (full backup)" \
    "A full backup is verified, validated and restored into a NEW folder with permissions kept." \
    "./autovault.sh --restore 1" \
    "exit 0; restore_1_*/data identical to the source as it was at backup time"
run "$AV" --restore 1
check "exit code 0" rc_is 0
R1=$(restored_dir 1)
check "restore folder created under RESTORE_DIR" test -n "$R1"
check "restored tree == source at backup time" same_tree "$E/state_full" "$R1/data"
check "executable permission preserved (755)" test "$(stat -c %a "$R1/data/src/run.sh")" = 755
check "file name with spaces restored" exists "$R1/data/docs/file with spaces.txt"
check "symbolic link restored as a link" test -L "$R1/data/link-to-report"
check "original source untouched (numbers.txt still deleted)" absent "$E/data/docs/numbers.txt"
check "log has [RESTORE] Restoration completed" log_has "[RESTORE] Restoration completed: ID=1"

t_start "Incremental chain restoration" \
    "Every snapshot of the chain restores to exactly the state the source had at that time." \
    "./autovault.sh --restore 2 / 3 / 4 / 5" \
    "each restore equals the saved state; output shows chain '#2 -> #3 -> #4 -> #5'"
run "$AV" --restore 5
check "restore #5: exit 0" rc_is 0
check "chain explained in output" out_has "#2 -> #3 -> #4 -> #5"
check "restored #5 == state after deletion" same_tree "$E/state5" "$(restored_dir 5)/data"
run "$AV" --restore 4;  check "restored #4 == state after modification" same_tree "$E/state4" "$(restored_dir 4)/data"
run "$AV" --restore 3;  check "restored #3 == state after new file"     same_tree "$E/state3" "$(restored_dir 3)/data"
run "$AV" --restore 2;  check "restored #2 == baseline state"           same_tree "$E/state_base" "$(restored_dir 2)/data"
check "deleted file is back when restoring the older snapshot #4" exists "$(restored_dir 4)/data/docs/numbers.txt"
check "permissions preserved in snapshot restore" test "$(stat -c %a "$(restored_dir 5)/data/src/run.sh")" = 755

# =============================================================================
t_start "At least 10 backup sets can be created and catalogued" \
    "Proposal objective: create and catalogue at least 10 timestamped backup sets." \
    "run --full / --incremental alternately until 10+ sets exist" \
    "catalogue holds >= 10 entries, all names unique, all verify"
for i in 1 2 3 4; do "$AV" --full > /dev/null 2>&1; "$AV" --incremental > /dev/null 2>&1; done
N=$(count_cat)
check "catalogue now holds $N backup sets (>= 10)" test "$N" -ge 10
check "all backup names are unique" test "$(awk -F'|' '!/^#/ {print $3}' "$E/out/backups/catalogue.db" | sort | uniq -d | wc -l)" -eq 0
run "$AV" --verify all
check "all sets verify" bash -c '[[ $1 -eq 0 ]]' _ "$RC"

# =============================================================================
t_start "Retention cleanup (incl. chain protection)" \
    "Expired sets are removed with their checksums; sets that newer backups depend on are kept; the newest copy of a type is never deleted." \
    "back-date catalogue entries, then ./autovault.sh --cleanup (answer n), then --cleanup --yes" \
    "old FULL sets deleted; old chain kept while its newest member is young; decoy files untouched"
new_env ret 7
make_data "$E/data"
for i in 1 2 3; do "$AV" --full > /dev/null 2>&1; done           # F1 F2 F3
for i in 1 2 3; do printf 'x%s\n' "$i" >> "$E/data/docs/report.txt"; "$AV" --incremental > /dev/null 2>&1; done   # I4 I5 I6
printf 'precious\n' > "$E/outside.txt"                           # must never be deleted
backdate 1 10; backdate 2 9; backdate 4 12; backdate 5 11        # F3 (new), I6 (new) stay young
N1=$(field 1 3); N2=$(field 2 3)
run "$AV" --cleanup < <(echo n)
check "manual cleanup lists eligible sets" bash -c '[[ $1 == *"ELIGIBLE FOR DELETION"* && $1 == *"backup_"* ]]' _ "$OUT"
check "answering 'n' deletes nothing (5+ sets still catalogued)" test "$(count_cat)" -eq 6
check "expired but needed old chain members are reported as KEPT" out_has "required by newer backup"
run "$AV" --cleanup --yes
check "cleanup exit 0" rc_is 0
check "expired FULL #1 and #2 deleted from disk" bash -c '[[ ! -e "$1/$2" && ! -e "$1/$3" ]]' _ "$E/out/backups" "$N1" "$N2"
check "catalogue no longer lists #1 and #2" test -z "$(field 1 1)$(field 2 1)"
check "their checksum files were removed too" test "$(ls "$E/out/checksums" | grep -c '^backup_')" -eq 1
check "old incremental #4 and #5 KEPT (snapshot #6 depends on them)" test -n "$(field 4 3)" -a -n "$(field 5 3)"
check "young backups kept" test -n "$(field 3 3)" -a -n "$(field 6 3)"
check "log has [CLEANUP] Deleted entries" log_has "[CLEANUP] Deleted backup set: ID=1"
check "file outside the backup store untouched" exists "$E/outside.txt"
# every backup expired -> newest of each type must survive
backdate 4 40; backdate 5 35; backdate 6 30; backdate 3 30   # everything expired; #6 is still the NEWEST incremental
run "$AV" --cleanup --yes
check "newest FULL (#3) and newest INCR (#6) are never deleted" test -n "$(field 3 3)" -a -n "$(field 6 3)"
check "chain still restorable after cleanup" bash -c '"$0" --restore 6 >/dev/null 2>&1' "$AV"
# a manual --full must NOT trigger retention; --backup (cron path) must
backdate 3 40
run "$AV" --full
check "manual --full never deletes anything (expired #3 still catalogued)" test -n "$(field 3 3)"
run "$AV" --backup
check "scheduled --backup applies retention (expired #3 replaced by newer FULLs)" test -z "$(field 3 3)"
# tampered catalogue must not make cleanup delete outside files
printf '99|FULL|../../outside.txt|1000|2000-01-01 00:00:00|1|1|-|/x|NOT_VERIFIED|-\n' >> "$E/out/backups/catalogue.db"
run "$AV" --cleanup --yes
check "tampered catalogue entry refused" out_has "invalid name"
check "outside.txt still exists" exists "$E/outside.txt"

# =============================================================================
t_start "Cron scheduling" \
    "AutoVault installs, shows, de-duplicates and removes its OWN cron line only; the installed command works in cron's minimal environment." \
    "./autovault.sh --install-cron '*/5 * * * *' ; --show-cron ; run the cron command with env -i ; --remove-cron" \
    "one tagged line with absolute paths and >> cron.log 2>&1; other jobs preserved; scheduled run creates a backup"
new_env cron
make_data "$E/data"
export SHIM_TABLE="$E/crontab.txt"
OLDPATH=$PATH; export PATH="$SHIM:$PATH"
printf '0 1 * * * /usr/bin/true # keep-me\n' > "$SHIM_TABLE"
run "$AV" --install-cron "*/5 * * * *"
check "install: exit 0" rc_is 0
TAB=$(crontab -l)
check "AutoVault line present (tagged)" bash -c '[[ $1 == *"# AUTOVAULT"* ]]' _ "$TAB"
check "unrelated cron job preserved" bash -c '[[ $1 == *"keep-me"* ]]' _ "$TAB"
check "absolute script path used" bash -c '[[ $1 == *"$2"* ]]' _ "$TAB" "'$ROOT/autovault.sh'"
check "output redirected to cron.log (>> ... 2>&1)" bash -c '[[ $1 == *">> "*"cron.log"*" 2>&1"* ]]' _ "$TAB"
run "$AV" --install-cron "*/5 * * * *"
check "installing twice does NOT duplicate the entry" test "$(crontab -l | grep -c '# AUTOVAULT')" -eq 1
run "$AV" --install-cron "0 20 * * *"
check "changing the schedule replaces the old line" bash -c '[[ $(crontab -l | grep -c "# AUTOVAULT") -eq 1 && $(crontab -l) == *"0 20 * * *"* ]]'
run "$AV" --show-cron
check "--show-cron displays the entry" out_has "autovault.sh"
# run EXACTLY the command cron would run, with cron's minimal environment
CMD=$(crontab -l | awk '/# AUTOVAULT/ { $1=$2=$3=$4=$5=""; sub(/ # AUTOVAULT$/, ""); sub(/^ +/, ""); print }')
env -i PATH=/usr/bin:/bin HOME="$SB" SHIM_TABLE="$SHIM_TABLE" AUTOVAULT_CONF="$AUTOVAULT_CONF" sh -c "$CMD"
check "scheduled (non-interactive) run created a backup" test "$(count_cat)" -ge 1
check "cron.log received the output" grep -q 'finished with exit code 0' "$E/out/logs/cron.log"
run "$AV" --remove-cron
check "remove: exit 0" rc_is 0
check "AutoVault line gone" test "$(crontab -l | grep -c '# AUTOVAULT')" -eq 0
check "unrelated job still there" bash -c 'crontab -l | grep -q keep-me'
run "$AV" --install-cron "* * * *"
check "invalid expression (4 fields) rejected, exit 2" rc_is 2
run "$AV" --install-cron "* * * * * ; rm -rf /"
check "injection attempt rejected, exit 2" rc_is 2
rm -f "$SHIM_TABLE"
run "$AV" --show-cron
check "empty crontab handled gracefully" bash -c '[[ $1 -eq 0 && $2 == *"No AutoVault schedule"* ]]' _ "$RC" "$OUT"
export PATH=$OLDPATH

if ((REAL_CRON)); then
    echo "    -- real crontab check (--real-cron) --"
    BEFORE=$(crontab -l 2> /dev/null || true)
    run "$AV" --install-cron "17 3 * * *"
    check "real crontab: install exit 0" rc_is 0
    check "real crontab: entry visible" bash -c 'crontab -l | grep -q "# AUTOVAULT"'
    run "$AV" --remove-cron
    AFTER=$(crontab -l 2> /dev/null || true)
    check "real crontab: restored to exactly the previous content" test "$BEFORE" = "$AFTER"
fi

# =============================================================================
t_start "Invalid source directory" \
    "A missing or non-directory source is rejected cleanly: no archive, no catalogue entry." \
    "./autovault.sh --source /nonexistent --full ; --source <a file> --full" \
    "exit 6 (not found) / 2 (not a directory); clear message; ERROR logged"
new_env bad
run "$AV" --source "$E/does-not-exist" --full
check "missing dir: exit code 6" rc_is 6
check "missing dir: clear message" out_has "Source directory does not exist"
check "no archive created" test -z "$(ls "$E/out/backups" 2> /dev/null | grep '^backup_')"
check "nothing catalogued" test "$(count_cat)" -eq 0
check "error written to the log" log_has "[ERROR] Backup failed: source directory does not exist"
printf 'x' > "$E/afile"
run "$AV" --source "$E/afile" --full
check "file instead of directory: exit 2" rc_is 2
run "$AV" --source / --full
check "filesystem root refused" bash -c '[[ $1 -eq 2 && $2 == *"Refusing"* ]]' _ "$RC" "$OUT"
mkdir -p "$E/data/in"
write_conf "$E" 7 "$E"          # source contains the backup directory
run "$AV" --full
check "backup directory inside the source is refused" bash -c '[[ $1 -eq 2 && $2 == *"inside SOURCE_DIR"* ]]' _ "$RC" "$OUT"

# =============================================================================
t_start "Insufficient permissions" \
    "Unreadable source, unwritable destination and unreadable files fail safely (run as an unprivileged user)." \
    "as nobody: unreadable source dir; unwritable backup dir; a file inside the source with mode 000" \
    "exit 4 (permission) or 1; clear message; nothing registered as a successful backup"
if ((EUID == 0)) && ! command -v setpriv > /dev/null; then
    skip "running as root and setpriv is missing - cannot drop privileges"
else
    PAV="$SB/proj/autovault.sh"
    # (a) unreadable source
    prep_perm() { mkdir -p "$E/out"; ((EUID == 0)) && chown -R 65534:65534 "$E/out"; return 0; }
    new_env perm; make_data "$E/data"; chmod 000 "$E/data"; prep_perm
    run as_user "$PAV" --full
    check "unreadable source: exit 4" rc_is 4
    check "message mentions permission" out_has "No permission"
    chmod 755 "$E/data"
    # (b) unwritable destination
    new_env perm2; make_data "$E/data"; prep_perm; mkdir -p "$E/ro"; chmod 555 "$E/ro"
    sed -i "s|^BACKUP_DIR=.*|BACKUP_DIR=\"$E/ro/backups\"|" "$E/test.conf"
    run as_user "$PAV" --full
    check "unwritable backup directory: exit 4" rc_is 4
    check "message says cannot create directory" out_has "Cannot create directory"
    chmod 755 "$E/ro"
    # (c) one unreadable file inside the source
    new_env perm3; make_data "$E/data"; printf 'secret\n' > "$E/data/secret.txt"; chmod 000 "$E/data/secret.txt"; prep_perm
    run as_user "$PAV" --full
    check "unreadable file: backup fails (exit 1)" rc_is 1
    check "failed backup is NOT catalogued" test "$(count_cat)" -eq 0
    check "no half-written archive left" test -z "$(find "$E/out/backups" -name 'backup_*' -o -name '.tmp_*' 2> /dev/null)"
    check "failure logged as ERROR" log_has "[ERROR] Full backup failed"
fi

# =============================================================================
t_start "Missing dependency" \
    "AutoVault checks for required programs at start-up and explains how to install them." \
    "run with a PATH that has every tool except rsync (and one without crontab)" \
    "exit 3; message 'Missing required command(s): rsync' + apt hint"
new_env dep; make_data "$E/data"
FB="$SB/fakebin"; mkdir -p "$FB"
for c in tar gzip rsync sha256sum find xargs awk sed sort grep date df du stat mktemp flock realpath diff wc mv rm mkdir cat head tail tr cut chmod ls sleep touch id; do
    p=$(command -v "$c") && ln -sf "$p" "$FB/$c"
done
rm -f "$FB/rsync"
run env PATH="$FB" "$(command -v bash)" "$AV" --full
check "exit code 3" rc_is 3
check "names the missing command" out_has "Missing required command(s): rsync"
check "gives an apt install hint" out_has "sudo apt update && sudo apt install -y rsync"
ln -sf "$(command -v rsync)" "$FB/rsync"
run env PATH="$FB" "$(command -v bash)" "$AV" --show-cron
check "missing crontab: exit 3 with hint for package 'cron'" bash -c '[[ $1 -eq 3 && $2 == *"crontab"* && $2 == *"install -y cron"* ]]' _ "$RC" "$OUT"

# =============================================================================
t_start "Invalid menu input" \
    "The interactive menu rejects bad choices, never crashes and exits cleanly on end-of-input." \
    "printf 'abc\\n10\\n\\n-1\\n0\\n' | ./autovault.sh ; ./autovault.sh < /dev/null" \
    "an error message per bad choice, menu keeps running, then 'Goodbye', exit 0"
new_env menu; make_data "$E/data"
OUT=$(printf 'abc\n10\n\n-1\n1.5\n0\n' | "$AV" 2>&1); RC=$?
check "exit code 0" rc_is 0
check "'abc' rejected" out_has "Invalid selection 'abc'"
check "'0' is Exit, not an error" bash -c '[[ "$1" != *"Invalid selection '"'"'0'"'"'"* ]]' _ "$OUT"
check "'10' rejected"  out_has "Invalid selection '10'"
check "'-1' rejected"  out_has "Invalid selection '-1'"
check "'1.5' rejected" out_has "Invalid selection '1.5'"
check "empty input rejected" out_has "Please choose a number from 0 to 9"
check "clean goodbye" out_has "Goodbye"
check "no backup was created by invalid input" test "$(count_cat)" -eq 0
OUT=$("$AV" < /dev/null 2>&1); RC=$?
check "end-of-input (Ctrl+D) exits cleanly with 0" rc_is 0
run "$AV" --bogus
check "unknown command-line option: exit 2 + hint" bash -c '[[ $1 -eq 2 && $2 == *"--help"* ]]' _ "$RC" "$OUT"
run "$AV" --restore 999
check "unknown backup ID: exit 6" rc_is 6
run "$AV" --restore abc
check "non-numeric backup ID: exit 6" rc_is 6

# =============================================================================
t_start "All nine menu options work together" \
    "Drive every menu entry through the real interactive loop." \
    "printf '1 2 3 4/latest 5/latest/(Enter)/y 6 7/6/9 8/1/7 9/3/5 0' | ./autovault.sh" \
    "each module's heading appears; final 'Goodbye'; exit 0"
new_env menu9; make_data "$E/data"
export SHIM_TABLE="$E/crontab.txt"; OLDPATH=$PATH; export PATH="$SHIM:$PATH"
OUT=$(printf '1\n2\n3\n4\nlatest\n5\nlatest\n\ny\n6\n7\n6\n9\n8\n1\n7\n9\n3\n5\n0\n' | "$AV" 2>&1); RC=$?
export PATH=$OLDPATH
check "exit code 0" rc_is 0
check "1) full backup ran"          out_has "BACKUP COMPLETED"
check "2) incremental backup ran"   out_has "Snapshot  "
check "3) listing shown"            out_has "AVAILABLE BACKUPS"
check "4) verification ran"         out_has "VERIFIED  Backup #"
check "5) restore completed"        out_has "RESTORE COMPLETED"
check "6) cleanup ran"              out_has "RETENTION CLEANUP"
check "7) scheduler menu shown"     out_has "SCHEDULE AUTOMATIC BACKUP"
check "8) log viewer shown"         out_has "ACTIVITY LOGS"
check "9) remote copy and alerts menu" out_has "REMOTE COPY & ALERTS"
check "0) exit"                     out_has "Goodbye"

# =============================================================================
t_start "Security: malicious archives are refused" \
    "A genuine-looking (correct checksum) archive that tries path traversal or writes through a symlink must not be extracted." \
    "hand-craft tar files with an absolute path, a '../' path and a symlink escape; register them; --restore" \
    "restore refused with 'UNSAFE ARCHIVE'; victim directory stays empty"
new_env evil; make_data "$E/data"; "$AV" --full > /dev/null 2>&1
mkdir -p "$E/victim" "$E/w/a" "$E/w/b"
register_evil() {   # ID archive-file name
    cp -- "$2" "$E/out/backups/$3"
    (cd "$E/out/backups" && sha256sum -- "$3") > "$E/out/checksums/$3.sha256"
    printf '%s|FULL|%s|%s|2026-01-01 00:00:00|1|1|-|%s|NOT_VERIFIED|-\n' "$1" "$3" "$(date +%s)" "$E/data" >> "$E/out/backups/catalogue.db"
}
echo pwn > "$E/w/pwn.txt"
tar -cPf "$E/evil1.tar" "$E/w/pwn.txt" 2> /dev/null                       # absolute member name
(cd "$E/w" && tar --transform 's,^,../,' -cf "$E/evil2.tar" pwn.txt)      # ../ member name
(cd "$E/w/a" && ln -s "$E/victim" link && tar -cf "$E/evil3.tar" link)    # symlink -> victim ...
(cd "$E/w/b" && mkdir link && echo pwn > link/pwned.txt && tar -rf "$E/evil3.tar" link/pwned.txt)  # ... then write through it
register_evil 71 "$E/evil1.tar" backup_2026-01-01_00-00-01.tar
register_evil 72 "$E/evil2.tar" backup_2026-01-01_00-00-02.tar
register_evil 73 "$E/evil3.tar" backup_2026-01-01_00-00-03.tar
run "$AV" --restore 71
check "absolute path member: refused (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *"UNSAFE ARCHIVE"* ]]' _ "$RC" "$OUT"
run "$AV" --restore 72
check "'../' member: refused (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *"UNSAFE ARCHIVE"* ]]' _ "$RC" "$OUT"
run "$AV" --restore 73
check "write-through-symlink: refused (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *"symbolic link"* ]]' _ "$RC" "$OUT"
check "victim directory is still empty" test -z "$(ls -A "$E/victim")"
check "nothing was written next to the sandbox either" absent "$E/pwn.txt"
check "refusals are logged" log_has "Restore refused"

# =============================================================================
t_start "Security: configuration is parsed, never executed" \
    "A malicious value in the config file cannot run commands; bad values are rejected." \
    "config with SOURCE_DIR=\"\$(touch pwned)\", an unknown key, RETENTION_DAYS=abc" \
    "no command runs; exit 2 for invalid settings"
new_env cfg; make_data "$E/data"
write_conf "$E"; echo "COMPRESSION_LEVEL=\"\$(touch $E/pwned)\"" >> "$E/test.conf"
run "$AV" --list
check "command substitution is NOT executed" absent "$E/pwned"
check "value rejected (exit 2)" rc_is 2
write_conf "$E"; echo 'EVIL_KEY="1"' >> "$E/test.conf"
run "$AV" --list
check "unknown key rejected (exit 2)" bash -c '[[ $1 -eq 2 && $2 == *"unknown setting"* ]]' _ "$RC" "$OUT"
write_conf "$E" abc
run "$AV" --list
check "RETENTION_DAYS=abc rejected (exit 2)" bash -c '[[ $1 -eq 2 && $2 == *"RETENTION_DAYS"* ]]' _ "$RC" "$OUT"
write_conf "$E"; echo 'this is not a setting' >> "$E/test.conf"
run "$AV" --list
check "garbage line rejected (exit 2)" rc_is 2
run "$AV" --config "$E/missing.conf" --list
check "missing config file: exit 6" rc_is 6

# =============================================================================
t_start "Robustness: paths with spaces, concurrency, Ctrl+C" \
    "Quoting is correct everywhere; two operations cannot run at once; Ctrl+C leaves no junk." \
    "source dir 'my data'; hold the lock and start a second backup; send SIGINT to the menu" \
    "backup/restore work; second run refused; exit 130 and no temp files"
new_env "sp ace"
mkdir -p "$E/my data/sub dir"; printf 'hello\n' > "$E/my data/sub dir/a b.txt"
write_conf "$E" 7 "$E/my data"
run "$AV" --full;        check "full backup of a path with spaces" rc_is 0
run "$AV" --incremental; check "incremental backup of a path with spaces" rc_is 0
run "$AV" --restore 1;   check "restore of a path with spaces" bash -c '[[ $1 -eq 0 ]]' _ "$RC"
check "restored file with spaces in name" exists "$(restored_dir 1)/my data/sub dir/a b.txt"
( exec 9> "$E/out/backups/.autovault.lock"; flock 9; sleep 4 ) &
LOCKPID=$!; sleep 1
run "$AV" --full
check "second operation refused while the lock is held" bash -c '[[ $1 -ne 0 && $2 == *"already running"* ]]' _ "$RC" "$OUT"
kill "$LOCKPID" 2> /dev/null; wait "$LOCKPID" 2> /dev/null
OUT=$(timeout --preserve-status -s INT 2 "$AV" < <(sleep 6) 2>&1); RC=$?
check "Ctrl+C (SIGINT) in the menu: exit code 130" rc_is 130
check "Ctrl+C message shown" out_has "Interrupted"
check "no temp files left" test -z "$(find "$E/out" -name '.tmp_*')"

# =============================================================================
t_start "UI: Swiss minimal dashboard and styling" \
    "The home screen is a dashboard with live values; colours obey the redirect/NO_COLOR rules; no cyan; narrow and ASCII terminals work." \
    "pipe '9' into the menu; repeat with AUTOVAULT_COLOR=always, COLUMNS=50, LANG=C, a different RETENTION_DAYS" \
    "logo, SYSTEM, OPERATIONS 1-9, footer; no ANSI when redirected; ANSI (no cyan) when forced; no non-ASCII bytes under LANG=C"
new_env ui 9; make_data "$E/data"; "$AV" --full > /dev/null 2>&1
OUT=$(printf '0\n' | COLUMNS=80 LANG=C.UTF-8 "$AV" 2>&1); RC=$?
check "exit code 0" rc_is 0
check "logo and version" out_has "A U T O V A U L T"
check "SYSTEM block with live source path (shown as ~ under HOME)" out_has "/ui/data"
check "SYSTEM block shows the real backup count (1 available)" out_has "1 available"
check "retention comes from the config (9 days)" out_has "9 days"
check "OPERATIONS block lists all nine entries" bash -c '[[ "$1" == *"1  Create Full Backup"* && "$1" == *"8  View Activity Logs"* && "$1" == *"0  Exit"* ]]' _ "$OUT"
check "footer names course and university" bash -c '[[ "$1" == *CSET-213* && "$1" == *"Bennett University"* ]]' _ "$OUT"
check "no ANSI escape codes when output is redirected" bash -c '[[ "$1" != *$'"'"'\033'"'"'* ]]' _ "$OUT"
OUT=$(printf '0\n' | AUTOVAULT_COLOR=always LANG=C.UTF-8 TERM=xterm-256color "$AV" 2>&1)
check "AUTOVAULT_COLOR=always forces colour" bash -c '[[ "$1" == *$'"'"'\033['"'"'* ]]' _ "$OUT"
check "palette contains no cyan" bash -c '! grep -qE $'"'"'\033\\[(1;)?36m|38;5;(14|45|51|87)m'"'"' <<< "$1"' _ "$OUT"
OUT=$(printf '0\n' | AUTOVAULT_COLOR=always NO_COLOR=1 TERM=dumb "$AV" 2>&1)
check "AUTOVAULT_COLOR=always overrides" bash -c '[[ "$1" == *$'"'"'\033['"'"'* ]]' _ "$OUT"
OUT=$(printf '0\n' | COLUMNS=50 LANG=C.UTF-8 "$AV" 2>&1)
check "COLUMNS=50: compact layout still shows all nine entries" bash -c '[[ "$1" == *"0  Exit"* && "$1" == *"1  Create Full Backup"* ]]' _ "$OUT"
OUT50=$(printf '0\n' | COLUMNS=50 LANG=C LC_ALL=C "$AV" 2>&1)
check "COLUMNS=50: separator lines fit the terminal" bash -c '! awk "length(\$0) > 50 && /^-+\$/ { f=1 } END { exit !f }" <<< "$1"' _ "$OUT50"
OUT=$(printf '3\n\n0\n' | COLUMNS=80 LANG=C LC_ALL=C "$AV" 2>&1)
check "LANG=C: output is pure ASCII" bash -c 'LC_ALL=C; [[ ! "$1" =~ [^[:print:][:space:]] ]]' _ "$OUT"
check "LANG=C: listing still readable" out_has "AVAILABLE BACKUPS"
OUT=$(printf 'x\n-\n\n0\n' | "$AV" 2>&1); RC=$?
check "invalid input is explained and the menu stays alive" bash -c '[[ "$1" == *"Invalid selection '"'"'x'"'"'"* && "$1" == *"Invalid selection '"'"'-'"'"'"* && "$1" == *Goodbye* ]]' _ "$OUT"
check "invalid input is not reported twice" bash -c '[[ $(grep -c "Invalid selection .x." <<< "$1") -eq 1 ]]' _ "$OUT"

# =============================================================================
t_start "UI: real progress bar and per-operation Ctrl+C (pseudo-terminal)" \
    "On a real terminal the backup shows a progress bar driven by real counts; Ctrl+C cancels only the running operation." \
    "run the menu under 'script' (a pty): backup, then a second backup interrupted with SIGINT to the whole process group" \
    "bar reaches 100% with true file count; after Ctrl+C: 'Cancelled', menu continues, exit 0, no temp files"
if command -v script > /dev/null 2>&1; then
    new_env pty; make_data "$E/data"
    OUT=$( (printf '1\n'; sleep 3; printf '\n0\n') | LANG=C.UTF-8 script -qec "$AV" /dev/null 2>&1 | tr '\r' '\n'); RC=$?
    check "progress line is shown on a TTY" out_has "Progress"
    check "progress ends at 100% with the real file count" bash -c '[[ "$1" == *"100%"* && "$1" == *"Files processed"* ]]' _ "$OUT"
    nfiles=$(find "$E/data" -mindepth 1 -not -type d | wc -l)   # files + symlinks: what tar lists
    check "reported file count equals the real file count ($nfiles)" out_has "/ $nfiles files"
    new_env ptyc; head -c 250000000 /dev/urandom > "$E/data/big.bin" 2> /dev/null || { mkdir -p "$E/data"; head -c 250000000 /dev/urandom > "$E/data/big.bin"; }
    # \003 written to the pty master is a genuine Ctrl+C keypress (SIGINT to the foreground group)
    (printf '1\n'; sleep 2; printf '\003'; sleep 1.5; printf '\n0\n') | LANG=C.UTF-8 script -qec "$AV" /dev/null > "$E/pty.out" 2>&1
    OUT=$(tr '\r' '\n' < "$E/pty.out")
    check "Ctrl+C: operation reports 'Cancelled'" out_has "Cancelled"
    check "Ctrl+C: application kept running and exited normally" out_has "Goodbye"
    check "Ctrl+C: no temporary files left" bash -c '[[ -z $(find "$1/out" -name ".tmp_*" 2>/dev/null) ]]' _ "$E"
    check "Ctrl+C: cancellation logged" log_has "Operation cancelled by user"
else
    skip "script (util-linux) not installed"
fi

# =============================================================================
t_start "Restore a single file or folder (--path)" \
    "Only the requested item is extracted, from full archives and from incremental snapshots; unsafe or unknown paths are refused." \
    "backup, change the source, ./autovault.sh --restore ID --path docs/report.txt | docs | ../x | /etc/passwd | nothere" \
    "exactly the old file/folder is restored into a *_partial folder; nothing else; exit 2 for unsafe, 6 for unknown"
new_env part; make_data "$E/data"
"$AV" --full > /dev/null 2>&1                          # backup 1 (full)
printf 'changed after backup\n' > "$E/data/docs/report.txt"
sleep 1; "$AV" --incremental > /dev/null 2>&1          # backup 2 (snapshot, has the changed file)
run "$AV" --restore 1 --path docs/report.txt
check "full: exit code 0" rc_is 0
PD=$(ls -d "$E"/out/restore/restore_1_*_partial 2> /dev/null | tail -n 1)
check "full: restored into a *_partial folder" test -n "$PD"
check "full: the file has its ORIGINAL content" grep -qx 'Quarterly report v1' "$PD/data/docs/report.txt"
check "full: nothing else was extracted" bash -c '[[ $(find "$1" -type f | wc -l) -eq 1 ]]' _ "$PD"
check "full: summary names the path" out_has "docs/report.txt"
check "full: log records only=" log_has "only=docs/report.txt"
sleep 1; run "$AV" --restore 1 --path docs
PD=$(ls -d "$E"/out/restore/restore_1_*_partial 2> /dev/null | tail -n 1)
check "full: a folder can be restored" exists "$PD/data/docs/numbers.txt"
check "full: file names with spaces survive" exists "$PD/data/docs/file with spaces.txt"
check "full: other folders are NOT restored" absent "$PD/data/src"
sleep 1; run "$AV" --restore 1 --path "data/src/run.sh"
check "full: path may start with the source folder name" rc_is 0
run "$AV" --restore 2 --path docs/report.txt
check "incremental: exit code 0" rc_is 0
PD=$(ls -d "$E"/out/restore/restore_2_*_partial 2> /dev/null | tail -n 1)
check "incremental: file has the snapshot's content" grep -qx 'changed after backup' "$PD/data/docs/report.txt"
check "incremental: nothing else was restored" bash -c '[[ $(find "$1" -type f | wc -l) -eq 1 ]]' _ "$PD"
sleep 1; run "$AV" --restore 2 --path "docs/file with spaces.txt"
check "incremental: file with spaces" rc_is 0
before=$(ls "$E/out/restore" | wc -l)
for bad in "../etc/passwd" "/etc/passwd" "docs/../../x" "docs/.."; do
    run "$AV" --restore 1 --path "$bad"
    check "unsafe path '$bad': refused (exit 2)" rc_is 2
done
check "unsafe paths created no restore folder" bash -c '[[ $(ls "$1/out/restore" | wc -l) -eq $2 ]]' _ "$E" "$before"
run "$AV" --restore 1 --path docs/nothere.txt;  check "unknown path in a full backup: exit 6" rc_is 6
run "$AV" --restore 2 --path docs/nothere.txt;  check "unknown path in a snapshot: exit 6" rc_is 6
S2=$(field 2 3)
ln -s /etc "$E/out/backups/$S2/escape" 2> /dev/null
run "$AV" --restore 2 --path escape/passwd
check "snapshot symlink pointing outside: nothing outside is restored (exit 5 or 6)" bash -c '[[ $1 -eq 5 || $1 -eq 6 ]] && [[ -z $(find "$2/out/restore" -name passwd 2> /dev/null) ]]' _ "$RC" "$E"
rm -f "$E/out/backups/$S2/escape"
T1=$(field 1 3); printf 'x' >> "$E/out/backups/$T1"
run "$AV" --restore 1 --path docs/report.txt
check "corrupted backup: single-file restore refused (exit 5)" rc_is 5

# =============================================================================
t_start "Restore by date (--date)" \
    "--restore --date picks the newest backup made at or before a date." \
    "three backups dated 10, 5 and 0 days ago; ask for several dates, bad dates and bad option mixes" \
    "right backup chosen; exit 6 if nothing that old; exit 2 for bad input"
new_env bydate; make_data "$E/data"
for i in 1 2 3; do "$AV" --full > /dev/null 2>&1; sleep 1; done
backdate 1 10; backdate 2 5
D7=$(date -d '7 days ago' +%F); D3=$(date -d '3 days ago' +%F); D20=$(date -d '20 days ago' +%F); D0=$(date +%F)
run "$AV" --restore --date "$D7" --dry-run
check "7 days ago -> backup #1" out_has "Nearest backup at or before $D7: #1"
run "$AV" --restore --date "$D3" --dry-run
check "3 days ago -> backup #2" out_has "Nearest backup at or before $D3: #2"
run "$AV" --restore --date "$D0" --dry-run
check "today (end of day) -> newest backup #3" out_has ": #3"
run "$AV" --restore --date "$D20";            check "older than every backup: exit 6" rc_is 6
run "$AV" --restore --date "yesterday";       check "bad date text: exit 2" rc_is 2
run "$AV" --restore --date "2026-13-45";      check "impossible date: exit 2" rc_is 2
run "$AV" --restore 1 --date "$D0";           check "ID and --date together: exit 2" rc_is 2
run "$AV" --restore;                          check "--restore with nothing: exit 2" rc_is 2
run "$AV" --list --date "$D0";                check "--date without --restore: exit 2" rc_is 2
run "$AV" --list --path docs;                 check "--path without --restore: exit 2" rc_is 2
run "$AV" --restore --date "$D7"
check "real restore by date works (exit 0)" rc_is 0
check "restored backup #1" exists "$(restored_dir 1)/data/docs/report.txt"
run "$AV" --restore --date "$(date -d '7 days ago' +%F) 23:59" --path docs/report.txt
check "date with time + --path together" rc_is 0
OUT=$(printf '5\ndate\n%s\ndocs/report.txt\ny\n0\n' "$D3" | "$AV" 2>&1); RC=$?
check "menu: 'date' option picks #2" out_has "Nearest backup at or before $D3: #2"
check "menu: single-file prompt works" bash -c '[[ "$1" == *"RESTORE COMPLETED"* && "$1" == *"Only              docs/report.txt"* ]]' _ "$OUT"
OUT=$(printf '5\ndate\nnonsense\n0\n' | "$AV" 2>&1)
check "menu: bad date explained, menu survives" bash -c '[[ "$1" == *"Not a valid date"* && "$1" == *Goodbye* ]]' _ "$OUT"

# =============================================================================
t_start "Dry run (--dry-run)" \
    "Every dry run shows the real plan and changes nothing." \
    "--full / --incremental / --backup / --restore / --cleanup with --dry-run; compare folders before and after" \
    "plan printed; no new backup, restore folder or deletion; bad combinations rejected"
new_env dry 7; make_data "$E/data"
"$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --incremental > /dev/null 2>&1
snap() { (cd "$E/out" && find backups checksums restore -mindepth 1 | LC_ALL=C sort; awk -F'|' '{print $1,$2,$3,$6}' backups/catalogue.db) | sha256sum; }
S0=$(snap)
run "$AV" --full --dry-run
check "full: exit 0 and says nothing was created" bash -c '[[ $1 -eq 0 && $2 == *"NOTHING WAS CREATED"* && $2 == *"Would create"* ]]' _ "$RC" "$OUT"
check "full: reports the real file count" out_has "Files to archive  6"
printf 'more\n' > "$E/data/new.txt"; printf 'edited\n' >> "$E/data/docs/report.txt"; rm "$E/data/docs/numbers.txt"
run "$AV" --incremental --dry-run
check "incremental: lists the new file" out_has "+ new       new.txt"
check "incremental: lists the modified file" out_has "~ modified  docs/report.txt"
check "incremental: lists the deleted file" out_has "- deleted   docs/numbers.txt"
check "incremental: counts 1 new, 1 modified, 1 deleted" out_has "1 new, 1 modified, 1 deleted"
run "$AV" --restore 1 --dry-run
check "restore: exit 0, nothing restored" bash -c '[[ $1 -eq 0 && $2 == *"NOTHING WAS RESTORED"* ]]' _ "$RC" "$OUT"
run "$AV" --restore 2 --path docs --dry-run
check "restore of a folder from a snapshot: plan only" out_has "NOTHING WAS RESTORED"
run "$AV" --backup --dry-run
check "scheduled-style run: exit 0" rc_is 0
check "scheduled-style run: previews retention too" out_has "RETENTION CLEANUP"
check "nothing at all changed on disk (backups, checksums, restore, catalogue)" bash -c '[[ "$1" == "$2" ]]' _ "$(snap)" "$S0"
backdate 1 30; backdate 2 29; "$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --full > /dev/null 2>&1
n=$(count_cat); S1=$(snap)
run "$AV" --cleanup --dry-run
check "cleanup: lists backups eligible for deletion" out_has "ELIGIBLE FOR DELETION"
check "cleanup: says nothing was deleted" out_has "NOTHING WAS DELETED"
S1b=$(snap)
check "cleanup: nothing deleted (catalogue and files identical)" bash -c '[[ "$1" == "$2" && $3 -eq $4 ]]' _ "$S1b" "$S1" "$(count_cat)" "$n"
run "$AV" --cleanup --yes
check "the same cleanup without --dry-run does delete" bash -c '[[ $(count_cat) -lt $1 ]]' _ "$n"
run "$AV" --install-cron --dry-run;  check "--dry-run with --install-cron: exit 2" rc_is 2
OUT=$(printf '0\n' | "$AV" --dry-run 2>&1); RC=$?
check "--dry-run with the interactive menu: exit 2" rc_is 2
new_env dryfail; make_data "$E/data"
run "$AV" --full --dry-run --source "$E/does-not-exist"
check "dry run still validates the source (exit 6)" rc_is 6

# =============================================================================
t_start "Remote copy (--sync-remote)" \
    "Backups and checksums are copied to a second location, verified by checksum, never deleted there; bad targets are refused." \
    "local target dir, damaged remote copy, unwritable / overlapping / missing target, ssh-style target with a stand-in rsync, REMOTE_SYNC=yes" \
    "identical copy; repair of damaged copy; exit 4/2/3 for bad targets; automatic copy only after --backup"
new_env rem; make_data "$E/data"; RT="$SB/remote-target"; rm -rf "$RT"
printf 'REMOTE_TARGET="%s"\n' "$RT" >> "$E/test.conf"
"$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --incremental > /dev/null 2>&1
touch "$E/out/backups/.tmp_leftover"
run "$AV" --sync-remote --dry-run
check "dry run: exit 0, plan lists files" bash -c '[[ $1 -eq 0 && $2 == *"+ backups/"* && $2 == *"Nothing was transferred"* ]]' _ "$RC" "$OUT"
check "dry run: target folder was not created" absent "$RT"
run "$AV" --sync-remote
check "sync: exit 0" rc_is 0
check "sync: verified" out_has "VERIFIED (checksum comparison)"
check "sync: backups are identical on the target" bash -c 'diff -r -x ".tmp_*" -x ".autovault.lock" "$1/out/backups" "$2/backups"' _ "$E" "$RT"
check "sync: checksums are identical on the target" same_tree "$E/out/checksums" "$RT/checksums"
check "sync: temporary files are not copied" absent "$RT/backups/.tmp_leftover"
check "sync: logged" log_has "[SUCCESS] Remote copy completed"
run "$AV" --sync-remote
check "second sync sends nothing" out_has "Files copied      0"
printf 'damage' >> "$RT/backups/$(field 1 3)"
run "$AV" --sync-remote
check "a damaged remote copy is repaired" bash -c '[[ $1 -eq 0 ]] && cmp -s "$2/out/backups/$3" "$4/backups/$3"' _ "$RC" "$E" "$(field 1 3)" "$RT"
touch "$RT/backups/extra-file-on-target"
run "$AV" --sync-remote
check "nothing is ever deleted on the target" exists "$RT/backups/extra-file-on-target"
check "the remote archive matches its remote SHA-256 file" bash -c '[[ $(sha256sum < "$1/backups/$2" | cut -d" " -f1) == $(cut -d" " -f1 "$1/checksums/$2.sha256") ]]' _ "$RT" "$(field 1 3)"
sed -i '/^REMOTE_TARGET/d' "$E/test.conf"; run "$AV" --sync-remote
check "no REMOTE_TARGET: exit 2" rc_is 2
printf 'REMOTE_TARGET="/proc/nope/x"\n' >> "$E/test.conf"; run "$AV" --sync-remote
check "unwritable target: exit 4" rc_is 4
check "unwritable target: alert recorded" bash -c 'grep -q "Remote copy failed" "$1/out/logs/alerts.log"' _ "$E"
sed -i '/^REMOTE_TARGET/d' "$E/test.conf"; printf 'REMOTE_TARGET="%s/out/backups/inside"\n' "$E" >> "$E/test.conf"; run "$AV" --sync-remote
check "target inside the backup folder: refused (exit 2)" rc_is 2
for bad in 'REMOTE_TARGET="-oProxyCommand=evil"' 'REMOTE_TARGET="a;b"' 'REMOTE_SYNC="maybe"' 'REMOTE_SYNC="yes"' 'REMOTE_SSH_PORT="70000"'; do
    sed -i '/^REMOTE_/d' "$E/test.conf"; printf '%s\n' "$bad" >> "$E/test.conf"; run "$AV" --list
    check "config $bad: rejected (exit 2)" rc_is 2
done
# ssh-style target: a stand-in rsync/ssh record the command line (no network is used)
mkdir -p "$SB/shim-ssh"; : > "$SB/rsync.args"
printf '#!/bin/bash\nif [[ "$1" == --help ]]; then echo "  --mkpath"; exit 0; fi\necho "$*" >> "%s/rsync.args"\nexit 0\n' "$SB" > "$SB/shim-ssh/rsync"
printf '#!/bin/bash\nexit 0\n' > "$SB/shim-ssh/ssh"; chmod +x "$SB/shim-ssh/rsync" "$SB/shim-ssh/ssh"
sed -i '/^REMOTE_/d' "$E/test.conf"; printf 'REMOTE_TARGET="backup@nas.local:/srv/av"\nREMOTE_SSH_PORT=2222\n' >> "$E/test.conf"
run env PATH="$SB/shim-ssh:$PATH" "$AV" --sync-remote
check "ssh target: command uses BatchMode and the chosen port" bash -c 'grep -q -- "-e ssh -o BatchMode=yes -o ConnectTimeout=15 -p 2222" "$1"' _ "$SB/rsync.args"
check "ssh target: destination is host:path/backups/" bash -c 'grep -q -- "backup@nas.local:/srv/av/backups/" "$1" && grep -q -- "backup@nas.local:/srv/av/checksums/" "$1"' _ "$SB/rsync.args"
check "ssh target: no --delete anywhere" bash -c '! grep -q -- "--delete" "$1"' _ "$SB/rsync.args"
# automatic copy after the unattended --backup, but not after a manual --full
new_env remauto; make_data "$E/data"; RT2="$SB/remote-auto"; rm -rf "$RT2"
printf 'REMOTE_TARGET="%s"\nREMOTE_SYNC="yes"\n' "$RT2" >> "$E/test.conf"
run "$AV" --full
check "manual --full does NOT copy remotely" absent "$RT2"
run "$AV" --backup
check "--backup copies remotely (exit 0)" bash -c '[[ $1 -eq 0 && -s "$2/checksums/$(ls "$2/checksums" | head -n 1)" ]]' _ "$RC" "$RT2"
check "the new backup is on the target" exists "$RT2/backups/$(field 2 3)"

# =============================================================================
t_start "Alerts (--test-alert and failure alerts)" \
    "Unattended failures raise an alert (file, e-mail, desktop); successes only with ALERT_ON=always; never from manual runs, the menu or a dry run." \
    "stand-in 'mail' program; failing --backup, --verify on a corrupted backup, ALERT_ON=never/always, failing mail" \
    "alerts.log lines and one mail per event; backup exit codes unchanged; alert problems never fail a backup"
new_env alr; make_data "$E/data"; ML="$SB/mail.out"; mkdir -p "$SB/shim-mail"
printf '#!/bin/bash\n{ echo "ARGS: $*"; cat; } > "%s"\n' "$ML" > "$SB/shim-mail/mail"; chmod +x "$SB/shim-mail/mail"
printf 'ALERT_EMAIL="ops@example.com"\n' >> "$E/test.conf"; AL="$E/out/logs/alerts.log"
rm -f "$ML"; run env PATH="$SB/shim-mail:$PATH" "$AV" --test-alert
check "test alert: exit 0" rc_is 0
check "test alert: written to alerts.log" bash -c 'grep -q "\[TEST\].*Test alert" "$1"' _ "$AL"
check "test alert: e-mail handed to mail with the address" bash -c 'grep -q "^ARGS: -s .*Test alert.* ops@example.com$" "$1"' _ "$ML"
check "test alert: e-mail body names the event" bash -c 'grep -q "AutoVault alert" "$1"' _ "$ML"
run "$AV" --test-alert --dry-run
check "test alert with --dry-run sends nothing" out_has "no test alert was sent"
rm -f "$ML"; run env PATH="$SB/shim-mail:$PATH" "$AV" --backup --source "$E/does-not-exist"
check "failing --backup keeps its exit code (6)" rc_is 6
check "failing --backup: FAIL alert recorded" bash -c 'tail -n 1 "$1" | grep -q "\[FAIL\].*Scheduled full backup failed"' _ "$AL"
check "failing --backup: e-mail sent" exists "$ML"
n2=$(wc -l < "$AL")
run env PATH="$SB/shim-mail:$PATH" "$AV" --full --source "$E/does-not-exist"
check "manual --full failure: no alert" bash -c '[[ $(wc -l < "$1") -eq $2 ]]' _ "$AL" "$n2"
run "$AV" --backup --dry-run --source "$E/does-not-exist"
check "dry run failure: no alert" bash -c '[[ $(wc -l < "$1") -eq $2 ]]' _ "$AL" "$n2"
run "$AV" --backup
check "successful --backup with ALERT_ON=failure: no alert" bash -c '[[ $(wc -l < "$1") -eq $2 ]]' _ "$AL" "$n2"
T1=$(field 1 3); printf 'x' >> "$E/out/backups/$T1"; rm -f "$ML"
run env PATH="$SB/shim-mail:$PATH" "$AV" --verify 1
check "corrupted backup: --verify exit 5" rc_is 5
check "corrupted backup: alert raised" bash -c 'tail -n 1 "$1" | grep -q "failed its integrity check"' _ "$AL"
n3=$(wc -l < "$AL")
OUT=$(printf '4\n1\n0\n' | "$AV" 2>&1)
check "verification failure inside the menu: no alert (you are looking at it)" bash -c '[[ $(wc -l < "$1") -eq $2 ]]' _ "$AL" "$n3"
sed -i '/^ALERT_/d' "$E/test.conf"; printf 'ALERT_ON="always"\n' >> "$E/test.conf"; "$AV" --full > /dev/null 2>&1
run "$AV" --backup
check "ALERT_ON=always: success alert" bash -c 'tail -n 1 "$1" | grep -q "\[OK\].*completed"' _ "$AL"
sed -i '/^ALERT_/d' "$E/test.conf"; printf 'ALERT_ON="never"\n' >> "$E/test.conf"; n5=$(wc -l < "$AL")
run "$AV" --backup --source "$E/does-not-exist"
check "ALERT_ON=never: nothing recorded" bash -c '[[ $(wc -l < "$1") -eq $2 ]]' _ "$AL" "$n5"
sed -i '/^ALERT_/d' "$E/test.conf"; printf 'ALERT_EMAIL="ops@example.com"\n' >> "$E/test.conf"
printf '#!/bin/bash\nexit 1\n' > "$SB/shim-mail/mail"
run env PATH="$SB/shim-mail:$PATH" "$AV" --backup
check "a failing mail program never fails the backup" rc_is 0
sed -i '/^ALERT_/d' "$E/test.conf"; printf 'ALERT_EMAIL="not-an-address"\n' >> "$E/test.conf"; run "$AV" --list
check "invalid ALERT_EMAIL: exit 2" rc_is 2
sed -i '/^ALERT_/d' "$E/test.conf"; printf 'ALERT_ON="sometimes"\n' >> "$E/test.conf"; run "$AV" --list
check "invalid ALERT_ON: exit 2" rc_is 2

# =============================================================================
t_start "Menu: new entries (9 Remote Copy & Alerts, 0 Exit) and dashboard" \
    "The dashboard shows remote/alert status; menu 9 reaches every sub-entry; 0 exits." \
    "pipe choices into the menu" \
    "rows present; sub-menu actions run; clean goodbye"
new_env menunew; make_data "$E/data"; RT3="$SB/remote-menu"; rm -rf "$RT3"
printf 'REMOTE_TARGET="%s"\n' "$RT3" >> "$E/test.conf"
"$AV" --full > /dev/null 2>&1
OUT=$(printf '9\n3\n2\n1\n4\n5\n6\n7\n0\n' | "$AV" 2>&1); RC=$?
check "exit code 0" rc_is 0
check "dashboard has a Remote copy row" bash -c '[[ "$1" == *"Remote copy"*"$2"* ]]' _ "$OUT" "$RT3"
check "dashboard has an Alerts row" out_has "Alerts            failure"
check "menu lists 9 Remote Copy & Alerts and 0 Exit" bash -c '[[ "$1" == *"9  Remote Copy & Alerts"* && "$1" == *"0  Exit"* ]]' _ "$OUT"
check "sub-menu 3 shows the settings" out_has "ALERTS"
check "sub-menu 2 previews the copy" out_has "DRY RUN - REMOTE COPY PLAN"
check "sub-menu 1 copies" out_has "REMOTE COPY COMPLETED"
check "sub-menu 4 sends a test alert" out_has "Test alert recorded"
check "sub-menu 5 rebuilds the rescue kit" out_has "Rescue kit written"
check "sub-menu 6 searches for backups" out_has "FIND BACKUPS"
check "dashboard shows the Health row" out_has "Health"
check "dashboard shows ledger and drill rows" bash -c '[[ "$1" == *"History"*"ledger entries"* && "$1" == *"Last drill"* ]]' _ "$OUT"
check "the copy really happened" exists "$RT3/checksums"
check "clean goodbye" out_has "Goodbye"

# =============================================================================
t_start "History ledger and --audit (tamper-evident hash chain)" \
    "Every backup and every retention deletion is chained to the previous event; --audit detects edits, removals, truncation, a deleted ledger, altered backups and catalogue changes." \
    "make backups, audit, then tamper with the ledger / catalogue / archives in turn (restoring the state between attempts)" \
    "clean audit exit 0; every kind of tampering exits 5 and names the problem; legitimate cleanup keeps the audit green"
new_env led 7; make_data "$E/data"
"$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --incremental > /dev/null 2>&1; sleep 1; "$AV" --full > /dev/null 2>&1
LF="$E/out/backups/ledger.chain"; HF="$E/out/checksums/ledger.head"
check "ledger has one CREATE line per backup" bash -c '[[ $(grep -c "|CREATE|" "$1") -eq 3 ]]' _ "$LF"
check "first entry points to the genesis hash" bash -c 'cut -d"|" -f7 <(head -n 1 "$1") | grep -qx "0\{64\}"' _ "$LF"
check "every entry points to the hash of the previous one" bash -c '[[ $(cut -d"|" -f8 "$1" | head -n 2 | paste -sd" ") == "$(cut -d"|" -f7 "$1" | tail -n 2 | paste -sd" ")" ]]' _ "$LF"
check "head file records the newest entry" bash -c '[[ "$(cut -d" " -f1 "$1")" == 3 && "$(cut -d" " -f2 "$1")" == "$(tail -n 1 "$2" | cut -d"|" -f8)" ]]' _ "$HF" "$LF"
run "$AV" --audit
check "clean audit: exit 0" rc_is 0
check "clean audit: says AUDIT PASSED" out_has "AUDIT PASSED"
check "clean audit: shows the chain head" out_has "Chain head"
run "$AV" --audit quick
check "quick audit: passes and skips the disk check" bash -c '[[ $1 -eq 0 && $2 == *"skipped (quick audit)"* ]]' _ "$RC" "$OUT"
cp -a "$E/out" "$E/pristine"
tamper() { rm -rf "$E/out"; cp -a "$E/pristine" "$E/out"; "$@" > /dev/null 2>&1; run "$AV" --audit; }
tamper sed -i '2s/incr_20/incr_19/' "$LF";                          check "edited ledger line: BROKEN (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *BROKEN* && $2 == *edited* ]]' _ "$RC" "$OUT"
tamper sed -i '2d' "$LF";                                           check "removed ledger line: BROKEN (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *"entry removed or inserted"* ]]' _ "$RC" "$OUT"
tamper sed -i '$d' "$LF";                                           check "truncated ledger: TRUNCATED (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *TRUNCATED* ]]' _ "$RC" "$OUT"
tamper rm -f "$LF";                                                 check "deleted ledger: DELETED (exit 5), not silently rebuilt" bash -c '[[ $1 -eq 5 && $2 == *DELETED* ]]' _ "$RC" "$OUT"
tamper sed -i '/^2|INCR/d' "$E/out/backups/catalogue.db";           check "catalogue line removed: MISSING (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *MISSING* && $2 == *"catalogue entry is gone"* ]]' _ "$RC" "$OUT"
tamper bash -c "cat >> '$E/out/backups/catalogue.db' <<< '9|FULL|backup_2026-01-01_00-00-00.tar.gz|1|x|1|1|-|/x|NOT_VERIFIED|-'"
check "catalogue line added: UNRECORDED (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *UNRECORDED* ]]' _ "$RC" "$OUT"
N1=$(field 1 3)
tamper bash -c "rm -f '$E/out/backups/$N1'; sed -i '/^1|FULL/d' '$E/out/backups/catalogue.db'"
check "backup deleted behind AutoVault's back: exit 5" bash -c '[[ $1 -eq 5 && $2 == *MISSING* ]]' _ "$RC" "$OUT"
N3=$(field 3 3)
tamper bash -c "printf x >> '$E/out/backups/$N3'; sha256sum < '$E/out/backups/$N3' | sed 's/ .*//; s/\$/  $N3/' > '$E/out/checksums/$N3.sha256'"
check "archive AND its checksum file altered together: ALTERED (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *ALTERED* ]]' _ "$RC" "$OUT"
check "  (plain --verify cannot see that: it trusts the checksum file)" bash -c 'cd "$1" && ./autovault.sh --config "$2" --verify 3 > /dev/null 2>&1' _ "$ROOT" "$E/test.conf"
tamper mkdir "$E/out/backups/incr_9999-01-01_00-00-00"
check "unknown backup folder: warning only (exit 0)" bash -c '[[ $1 -eq 0 && $2 == *"not in the ledger"* ]]' _ "$RC" "$OUT"
tamper true
check "restored pristine state audits clean again" rc_is 0
log_has "[ERROR] Audit FAILED" || true
rm -rf "$E/pristine"
# retention deletes are recorded and keep the audit green
backdate 1 30; backdate 2 29
run "$AV" --cleanup --yes
check "cleanup deleted old backups" out_has "CLEANUP COMPLETED"
check "ledger records the deletions (DELETE lines)" bash -c '[[ $(grep -c "|DELETE|" "$1") -ge 1 ]]' _ "$LF"
run "$AV" --audit
check "audit is still green after a legitimate cleanup" rc_is 0
# adoption of a vault that existed before the ledger
new_env ledold 7; make_data "$E/data"; "$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --full > /dev/null 2>&1
rm -f "$E/out/backups/ledger.chain" "$E/out/checksums/ledger.head"
run "$AV" --audit
check "old vault without a ledger: existing backups ADOPTED, audit passes" bash -c '[[ $1 -eq 0 && $2 == *ADOPTED* && $(grep -c "|ADOPT|" "$3") -eq 2 ]]' _ "$RC" "$OUT" "$E/out/backups/ledger.chain"
run "$AV" --audit --dry-run
check "audit with --dry-run changes nothing when there is no ledger" bash -c 'rm -f "$1"/out/backups/ledger.chain "$1"/out/checksums/ledger.head; cd "$2" && ./autovault.sh --config "$1/test.conf" --audit --dry-run > /dev/null 2>&1; [[ ! -e "$1/out/backups/ledger.chain" ]]' _ "$E" "$ROOT"
# the scheduled run refuses to delete anything when the history is damaged
new_env ledsched 7; make_data "$E/data"; "$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --full > /dev/null 2>&1
backdate 1 30; sed -i '2d' "$E/out/backups/ledger.chain"
n=$(count_cat); run "$AV" --backup
check "scheduled run with a damaged ledger: exit 5" rc_is 5
check "scheduled run: retention cleanup was skipped" out_has "Retention cleanup was SKIPPED"
check "scheduled run: nothing was deleted (count only grew by the new backup)" bash -c '[[ $(awk -F"|" "!/^#/ && NF >= 11" "$1/out/backups/catalogue.db" | wc -l) -eq $2 ]]' _ "$E" "$((n + 1))"
check "scheduled run: alert recorded" bash -c 'grep -q "history audit failed" "$1/out/logs/alerts.log"' _ "$E"

# =============================================================================
t_start "Restore drill (--drill)" \
    "A random sample of files is really restored into a temporary folder and compared; failures are reported honestly." \
    "drill a full backup and a snapshot, dry run, damaged / missing backup, a source file that no longer matches" \
    "PASSED with the right proof counts; exit 5 for damage, 6 for missing; nothing left behind"
new_env drl; make_data "$E/data"
"$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --incremental > /dev/null 2>&1
nrest=$(ls -A "$E/out/restore" | wc -l)
run "$AV" --drill 1
check "full backup: drill passes (exit 0)" bash -c '[[ $1 -eq 0 && $2 == *"DRILL PASSED"* ]]' _ "$RC" "$OUT"
check "full backup: all sampled files restored" out_has "Files restored    5 of 5"
check "full backup: files compared with the unchanged live source" out_has "Byte-exact proof  5 file(s)"
run "$AV" --drill 2
check "snapshot: drill passes (exit 0)" rc_is 0
check "snapshot: SHA-256 proof from the manifest" out_has "(SHA-256 from the manifest)"
check "no temporary drill folder is left behind" bash -c '[[ $(ls -A "$1/out/restore" | wc -l) -eq $2 ]]' _ "$E" "$nrest"
check "result remembered for the dashboard" bash -c 'grep -q "|PASSED|" "$1/out/logs/last_drill.txt"' _ "$E"
check "drill logged" log_has "Restore drill passed"
run "$AV" --drill all
check "drill all: every backup tested (exit 0)" bash -c '[[ $1 -eq 0 && $(grep -c "DRILL PASSED" <<< "$2") -eq 2 ]]' _ "$RC" "$OUT"
printf 'DRILL_FILES=2\n' >> "$E/test.conf"; run "$AV" --drill 1
check "DRILL_FILES=2 samples 2 files" out_has "2 of "
sed -i '/^DRILL_FILES/d' "$E/test.conf"
run "$AV" --drill 1 --dry-run
check "dry run: shows the sample, restores nothing" bash -c '[[ $1 -eq 0 && $2 == *"NOTHING WAS RESTORED"* ]]' _ "$RC" "$OUT"
printf 'ZZZZ' | dd of="$E/data/docs/numbers.txt" bs=1 seek=100 conv=notrunc 2> /dev/null; touch -d '2001-01-01' "$E/data/docs/numbers.txt"
# (same size, old date, other content: cannot be explained by "changed since the backup")
for i in 1 2 3 4 5 6; do run "$AV" --drill 1; ((RC != 0)) && break; done
check "an archive file that disagrees with an old-dated live file is caught (exit 5)" bash -c '[[ $1 -eq 5 && $2 == *DIFFERENT* ]]' _ "$RC" "$OUT"
check "failed drill is logged as an error" log_has "[ERROR] Restore drill FAILED"
check "failed drill is remembered" bash -c 'grep -q "|FAILED|" "$1/out/logs/last_drill.txt"' _ "$E"
N1=$(field 1 3); cp "$E/out/backups/$N1" "$E/keep.gz"; printf x >> "$E/out/backups/$N1"
run "$AV" --drill 1
check "damaged archive: drill stops with exit 5" bash -c '[[ $1 -eq 5 && $2 == *"fails its integrity check"* ]]' _ "$RC" "$OUT"
cp "$E/keep.gz" "$E/out/backups/$N1"; rm -f "$E/out/backups/$N1"
run "$AV" --drill 1
check "missing archive: exit 6" bash -c '[[ $1 -eq 6 && $2 == *MISSING* ]]' _ "$RC" "$OUT"
run "$AV" --drill 99;                       check "unknown backup: exit 6" rc_is 6
new_env drlempty; make_data "$E/data"; run "$AV" --drill; check "no backups yet: exit 6" rc_is 6
new_env drlsched; make_data "$E/data"; printf 'DRILL_AFTER_BACKUP="yes"\n' >> "$E/test.conf"
run "$AV" --backup
check "DRILL_AFTER_BACKUP=yes: scheduled run drills the new backup" bash -c '[[ $1 -eq 0 && $2 == *"DRILL PASSED"* ]]' _ "$RC" "$OUT"
printf 'DRILL_FILES=0\n' >> "$E/test.conf"; run "$AV" --list;  check "DRILL_FILES=0 rejected (exit 2)" rc_is 2
sed -i '/^DRILL_FILES/d' "$E/test.conf"; printf 'DRILL_AFTER_BACKUP="maybe"\n' >> "$E/test.conf"; run "$AV" --list; check "DRILL_AFTER_BACKUP=maybe rejected (exit 2)" rc_is 2

# =============================================================================
t_start "Rescue kit (recover.sh) and drive finder" \
    "The backup folder carries a standalone recover.sh, instructions and an index, so data can be recovered with no AutoVault installed." \
    "copy backups+checksums to a 'USB' folder, run recover.sh with an empty environment: list / verify / restore / single file / damaged backup / find" \
    "restore works from the copy alone; damaged backup refused; unsafe paths refused; --find-backups finds a catalogue"
new_env rsc; make_data "$E/data"
"$AV" --full > /dev/null 2>&1; sleep 1; printf 'newer\n' > "$E/data/docs/report.txt"; "$AV" --incremental > /dev/null 2>&1
RK="$E/out/backups/RESCUE"
check "kit files exist" bash -c '[[ -x "$1/recover.sh" && -s "$1/README_RECOVERY.txt" && -s "$1/BACKUP_INDEX.txt" ]]' _ "$RK"
check "index lists every backup with its SHA-256" bash -c '[[ $(grep -c "sha256 " "$1/BACKUP_INDEX.txt") -eq 2 ]]' _ "$RK"
check "README mentions recover.sh and the original source" bash -c 'grep -q "recover.sh" "$1/README_RECOVERY.txt" && grep -q "$2" "$1/README_RECOVERY.txt"' _ "$RK" "$E/data"
if command -v shellcheck > /dev/null; then check "recover.sh itself is ShellCheck-clean" shellcheck -x "$RK/recover.sh"; fi
USB="$SB/usb-rsc"; rm -rf "$USB"; mkdir -p "$USB"; cp -a "$E/out/backups" "$USB/backups"; cp -a "$E/out/checksums" "$USB/checksums"
RC2() { (cd "$USB/backups/RESCUE" && env -i PATH=/usr/bin:/bin ./recover.sh "$@" 2>&1); }
OUT=$(RC2 list);                           check "recover.sh list (empty environment, no AutoVault)" bash -c '[[ $1 == *FULL* && $1 == *INCR* ]]' _ "$OUT"
OUT=$(RC2 verify all); RC=$?;              check "recover.sh verify all: intact" bash -c '[[ $1 -eq 0 && $2 == *"All checked backups are intact"* ]]' _ "$RC" "$OUT"
rm -rf "$SB/rec"; OUT=$(RC2 restore 1 "$SB/rec"); RC=$?
check "recover.sh restore of a FULL backup" bash -c '[[ $1 -eq 0 ]] && grep -qx "Quarterly report v1" "$(ls -d "$2"/rec/restore_1_*)/data/docs/report.txt"' _ "$RC" "$SB"
OUT=$(RC2 restore latest "$SB/rec");       check "recover.sh restore latest (snapshot)" bash -c 'grep -qx newer "$(ls -d "$1"/rec/restore_2_*)/data/docs/report.txt"' _ "$SB"
sleep 1; OUT=$(RC2 restore 1 "$SB/rec" "data/docs/numbers.txt")
check "recover.sh single-file restore (path with the source folder name)" bash -c '[[ $(find "$(ls -dt "$1"/rec/restore_1_* | head -n 1)" -type f | wc -l) -eq 1 ]]' _ "$SB"
sleep 1; OUT=$(RC2 restore 2 "$SB/rec" "docs/file with spaces.txt");  check "recover.sh single file from a snapshot (spaces)" bash -c '[[ $1 == *Restored* ]]' _ "$OUT"
for bad in "../x" "/etc/passwd" "docs/.."; do OUT=$(RC2 restore 1 "$SB/rec" "$bad"); check "recover.sh refuses unsafe path '$bad'" bash -c '[[ $1 == *"must be relative"* ]]' _ "$OUT"; done
cmp -s "$USB/backups/$(field 1 3)" "$E/out/backups/$(field 1 3)" && printf x >> "$USB/backups/$(field 1 3)"
OUT=$(RC2 restore 1 "$SB/rec2"); RC=$?
check "recover.sh refuses to restore a damaged backup" bash -c '[[ $1 -ne 0 && $2 == *DAMAGED* && $2 == *refused* && ! -d "$3/rec2" ]]' _ "$RC" "$OUT" "$SB"
OUT=$(RC2 verify all); RC=$?;              check "recover.sh verify all reports the damage (non-zero)" bash -c '[[ $1 -ne 0 && $2 == *"FAILED"* ]]' _ "$RC" "$OUT"
FD="/tmp/avfind-$$"; mkdir -p "$FD/backups"; cp "$E/out/backups/catalogue.db" "$FD/backups/"
run "$AV" --find-backups
check "--find-backups finds an AutoVault catalogue on a mounted drive" out_has "$FD/backups"
OUT=$(RC2 find);                           check "recover.sh find does the same" bash -c '[[ $1 == *"$2/backups"* ]]' _ "$OUT" "$FD"
rm -rf "$FD"
rm -rf "$RK"; run "$AV" --rescue-kit
check "--rescue-kit rewrites a deleted kit" bash -c '[[ $1 -eq 0 && -x "$2/recover.sh" ]]' _ "$RC" "$RK"
run "$AV" --rescue-kit --dry-run;           check "--rescue-kit --dry-run says what it would do" out_has "would write recover.sh"
rm -rf "$RK"; printf 'RESCUE_KIT="no"\n' >> "$E/test.conf"; "$AV" --full > /dev/null 2>&1
check "RESCUE_KIT=no: no kit is written" absent "$RK"
sed -i '/^RESCUE_KIT/d' "$E/test.conf"; printf 'RESCUE_KIT="maybe"\n' >> "$E/test.conf"; run "$AV" --list; check "RESCUE_KIT=maybe rejected (exit 2)" rc_is 2
new_env rsc2; make_data "$E/data"; "$AV" --full > /dev/null 2>&1; RT9="$SB/remote-rsc"; rm -rf "$RT9"; printf 'REMOTE_TARGET="%s"\n' "$RT9" >> "$E/test.conf"
"$AV" --sync-remote > /dev/null 2>&1
check "the rescue kit travels with the remote copy" bash -c '[[ -x "$1/backups/RESCUE/recover.sh" && -f "$1/backups/ledger.chain" && -f "$1/checksums/ledger.head" ]]' _ "$RT9"

# =============================================================================
t_start "Vault Health score (--health)" \
    "One 0-100 score built from observed evidence (freshness, integrity, restore proof, history, second copy, schedule, rescue kit); critical findings force AT RISK and exit 5; the command never writes anything." \
    "score an empty vault, then a vault that gains a drill, a second copy and a cron entry; age a backup; corrupt an archive; tamper with the history; fake a failed drill" \
    "exact point totals at every stage; exit 0 unless a critical finding exists; no file is changed by --health"
FB="$SB/fakebin"; mkdir -p "$FB"; FC="$SB/fake.cron"; : > "$FC"
printf '#!/bin/sh\n[ "$1" = "-l" ] || exit 1\nif [ -s "%s" ]; then cat "%s"; else echo "no crontab for test" >&2; exit 1; fi\n' "$FC" "$FC" > "$FB/crontab"; chmod 755 "$FB/crontab"
hrun() { run env PATH="$FB:$PATH" "$AV" --health "$@"; }
new_env hl 7; make_data "$E/data"
hrun
check "empty vault: 0 / 100 AT RISK, exit 0 (nothing is damaged yet)" bash -c '[[ $1 -eq 0 && $2 == *"0 / 100  AT RISK"* && $2 == *"no backup exists yet"* ]]' _ "$RC" "$OUT"
"$AV" --full > /dev/null 2>&1
snapshot() { (cd "$E" && find out -type f -exec sha256sum {} + | sort; find out -type f ! -name autovault.log -printf '%p %T@\n' | sort); }   # start-up itself touches the log file's mtime
snapshot > "$E/before.txt"; hrun; snapshot > "$E/after.txt"
check "full backup only: 65 / 100 FAIR (freshness 25 + integrity 20 + history 15 + rescue kit 5)" bash -c '[[ $1 -eq 0 && $2 == *"65 / 100  FAIR"* ]]' _ "$RC" "$OUT"
check "breakdown lists all seven categories" bash -c 'for k in Freshness Integrity "Restore proof" History "Second copy" Schedule "Rescue kit"; do [[ $1 == *"$k"* ]] || exit 1; done' _ "$OUT"
check "--health changed nothing (no file content, no timestamp, no log line)" cmp -s "$E/before.txt" "$E/after.txt"
check "advice is listed for what is missing" bash -c '[[ $1 == *"HOW TO IMPROVE"* && $1 == *"--drill"* && $1 == *REMOTE_TARGET* ]]' _ "$OUT"
"$AV" --drill > /dev/null 2>&1; hrun
check "after a passed drill: 80 / 100" bash -c '[[ $2 == *"80 / 100"* && $2 == *"drill passed"* ]]' _ "$RC" "$OUT"
RTH="$SB/remote-hl"; rm -rf "$RTH"; printf 'REMOTE_TARGET="%s"\n' "$RTH" >> "$E/test.conf"; hrun
check "second copy configured but not yet copied: 85 / 100" bash -c '[[ $2 == *"85 / 100"* && $2 == *"configured, no proof"* ]]' _ "$RC" "$OUT"
"$AV" --sync-remote > /dev/null 2>&1; hrun
check "after --sync-remote: 95 / 100 EXCELLENT (newest backup present at the target)" bash -c '[[ $2 == *"95 / 100  EXCELLENT"* && $2 == *"present at the target"* ]]' _ "$RC" "$OUT"
printf '0 2 * * * /x/autovault.sh --backup # AUTOVAULT\n' > "$FC"; hrun
check "with the cron entry: 100 / 100 EXCELLENT, no advice section" bash -c '[[ $2 == *"100 / 100  EXCELLENT"* && $2 != *"HOW TO IMPROVE"* ]]' _ "$RC" "$OUT"
printf '# 0 2 * * * x # AUTOVAULT\n' > "$FC"; hrun
check "a commented-out cron line does not count" bash -c '[[ $1 == *"95 / 100"* ]]' _ "$OUT"
printf '0 2 * * * /x/autovault.sh --backup # AUTOVAULT\n' > "$FC"
backdate 1 5; hrun
check "newest backup 5 days old: freshness 10 / 25 (total 85)" bash -c '[[ $1 == *"85 / 100"* && $1 == *"5 days old"* ]]' _ "$OUT"
backdate 1 40; hrun
check "40 days old: freshness 0 / 25 (total 75)" bash -c '[[ $1 == *"75 / 100"* && $1 == *"40 days old"* ]]' _ "$OUT"
backdate 1 0
printf '%s|x|PASSED|5|5|1\n' "$(($(date +%s) - 40 * 86400))" > "$E/out/logs/last_drill.txt"; hrun
check "a drill older than 30 days earns only 8 / 15" bash -c '[[ $1 == *" 8 / 15"* && $1 == *"days old"* ]]' _ "$OUT"
printf '%s|x|FAILED|3|5|1\n' "$(date +%s)" > "$E/out/logs/last_drill.txt"; hrun
check "a failed drill is CRITICAL: AT RISK and exit 5 whatever the number" bash -c '[[ $1 -eq 5 && $2 == *"AT RISK"* && $2 == *CRITICAL* && $2 == *"drill failed"* ]]' _ "$RC" "$OUT"
printf '%s|x|PASSED|5|5|1\n' "$(date +%s)" > "$E/out/logs/last_drill.txt"
OUT2=$(printf '0\n' | env PATH="$FB:$PATH" "$AV" 2>&1)
check "dashboard shows a Health row" bash -c '[[ $1 == *"Health"*"/ 100"* ]]' _ "$OUT2"
OUT2=$(printf '4\nhealth\n\n0\n' | env PATH="$FB:$PATH" "$AV" 2>&1)
check "verify menu accepts the word 'health'" bash -c '[[ $1 == *"VAULT HEALTH"* && $1 == *"BREAKDOWN"* ]]' _ "$OUT2"
# rescue kit out of date
sed -i '/backup_/d' "$E/out/backups/RESCUE/BACKUP_INDEX.txt"; hrun
check "rescue kit whose index misses the newest backup: 3 / 5" bash -c '[[ $1 == *"index out of date"* ]]' _ "$OUT"
"$AV" --rescue-kit > /dev/null 2>&1
# integrity failure -> critical
new_env hl2 7; make_data "$E/data"; "$AV" --full > /dev/null 2>&1
N1=$(field 1 3); printf x >> "$E/out/backups/$N1"; "$AV" --verify 1 > /dev/null 2>&1; hrun
check "a backup that failed its SHA-256 check: integrity 0 / 20, CRITICAL, exit 5" bash -c '[[ $1 -eq 5 && $2 == *"FAILED their SHA-256 check"* && $2 == *"AT RISK"* ]]' _ "$RC" "$OUT"
# history tampering -> critical
new_env hl3 7; make_data "$E/data"; "$AV" --full > /dev/null 2>&1; sleep 1; "$AV" --full > /dev/null 2>&1
sed -i '1s/|CREATE|1|/|CREATE|9|/' "$E/out/backups/ledger.chain"; hrun
check "edited history: CRITICAL, exit 5, History 0 / 15" bash -c '[[ $1 -eq 5 && $2 == *"TAMPERING"* && $2 == *"history is damaged"* ]]' _ "$RC" "$OUT"
hrun --dry-run
check "--health with --dry-run is accepted" bash -c '[[ $1 -eq 5 ]]' _ "$RC"
new_env hl4 7; make_data "$E/data"; "$AV" --full > /dev/null 2>&1
rm -f "$E/out/backups/ledger.chain" "$E/out/checksums/ledger.head"; hrun
check "backups but no history yet: History 0 / 15 with advice, not critical (exit 0)" bash -c '[[ $1 -eq 0 && $2 == *"not recorded yet"* && $2 == *"--audit"* ]]' _ "$RC" "$OUT"
check "  and --health did not create the history behind your back" absent "$E/out/backups/ledger.chain"
printf 'REMOTE_TARGET="nobody@192.0.2.1:/srv/av"\n' >> "$E/test.conf"
S0=$SECONDS; hrun
check "ssh target: never connects (finishes at once), 5 / 15 'configured'" bash -c '(( $2 - $3 < 5 )) && [[ $1 == *"configured, no proof"* ]]' _ "$OUT" "$SECONDS" "$S0"

# =============================================================================
t_start "Static analysis" \
    "Every script passes 'bash -n'; ShellCheck is clean when installed." \
    "bash -n <file> ; shellcheck -x <files>" \
    "no syntax errors; no ShellCheck findings"
for f in "$ROOT"/autovault.sh "$ROOT"/modules/*.sh "$ROOT"/tests/run_tests.sh; do
    check "bash -n ${f#"$ROOT"/}" bash -n "$f"
done
if command -v shellcheck > /dev/null; then
    OUT=$(cd "$ROOT" && shellcheck -x autovault.sh modules/*.sh 2>&1); RC=$?
    check "shellcheck: no findings" rc_is 0
else
    skip "shellcheck not installed (sudo apt install shellcheck)"
fi
check "scripts are executable" test -x "$ROOT/autovault.sh" -a -x "$ROOT/modules/backup.sh"

# =============================================================================
echo
echo "============================================================"
printf ' RESULT: %d passed, %d failed, %d skipped  (%d tests)\n' "$PASS" "$FAIL" "$SKIP" "$TESTNO"
echo "============================================================"
((FAIL == 0))
