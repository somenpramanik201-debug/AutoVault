#!/usr/bin/env bash
# =============================================================================
#  modules/verify.sh - SHA-256 checksum creation and integrity verification
# =============================================================================
#  Writes  : $CHECKSUM_DIR/<backup name>.sha256   (one file per backup)
#  Reads   : backups in $BACKUP_DIR, catalogue (updates the VERIFY column)
#  Used by : backup.sh (creates checksums), restore.sh (verifies first),
#            autovault.sh (menu option 4, --verify)
#  Needs   : utils.sh, logger.sh, catalogue.sh
#
#  FULL backup  -> checksum of the single .tar.gz file
#                  (file content:  "<64 hex>  backup_....tar.gz")
#  INCR backup  -> a "manifest": the SHA-256 of EVERY file inside the snapshot
#                  directory.  Verification rebuilds the manifest and diffs it
#                  with the stored one, so modified, deleted AND added files
#                  are all detected.
# =============================================================================

checksum_file_for() { printf '%s/%s.sha256' "$CHECKSUM_DIR" "$1"; }

# checksum_create_archive NAME : checksum for a finished archive in BACKUP_DIR
checksum_create_archive() {
    local name="$1" out tmp
    out=$(checksum_file_for "$name")
    tmp="$out.tmp.$$"
    register_tmp "$tmp"
    # cd first so the stored path is just the file name -> "sha256sum -c" works
    # no matter where AutoVault is later run from.
    (cd -- "$BACKUP_DIR" && sha256sum -- "$name") > "$tmp" && mv -- "$tmp" "$out"
}

# checksum_snapshot_manifest DIR OUTFILE : sha256 of every regular file in DIR
checksum_snapshot_manifest() {
    local dir="$1" out="$2"
    (
        set -o pipefail
        cd -- "$dir" &&
            find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum --
    ) > "$out"
}

# checksum_create_snapshot NAME DIR
checksum_create_snapshot() {
    local name="$1" dir="$2" out tmp
    out=$(checksum_file_for "$name")
    tmp="$out.tmp.$$"
    register_tmp "$tmp"
    checksum_snapshot_manifest "$dir" "$tmp" && mv -- "$tmp" "$out"
}

# verify_backup ID : returns 0 = VERIFIED, EX_INTEGRITY = FAILED, EX_NOTFOUND
# verify_backup ID [MODE] : returns 0 = VERIFIED, EX_INTEGRITY = FAILED, EX_NOTFOUND
#   MODE ""      full screen block (menu 4 / --verify)
#   MODE inline  one "Integrity" row appended to a backup summary
#   MODE quiet   silent on success (used by restore, which prints its own summary)
verify_backup() {
    local id="$1" mode="${2:-}" name type path csum reason="" detail="" expected actual cur now
    if ! cat_exists "$id"; then
        ui_err "Backup ID '$id' does not exist."
        return "$EX_NOTFOUND"
    fi
    name=$(cat_field "$id" 3)
    type=$(cat_field "$id" 2)
    if ! valid_backup_name "$name"; then
        ui_err "Catalogue entry #$id has an invalid name; refusing to use it."
        log_msg ERROR "Verification refused: catalogue entry #$id has invalid name"
        return "$EX_ERR"
    fi
    path="$BACKUP_DIR/$name"
    csum=$(checksum_file_for "$name")
    log_msg VERIFY "Verification started: ID=$id name=$name"
    [[ -z "$mode" ]] && ui_step "Verifying backup #$id ($name)"

    if [[ ! -e "$path" ]]; then
        reason="backup data is missing from disk"
    elif [[ ! -f "$csum" ]]; then
        reason="checksum file is missing ($csum)"
    elif [[ "$type" == FULL ]]; then
        # --status = no output, only the exit code
        if ! (cd -- "$BACKUP_DIR" && sha256sum --check --status -- "$csum" 2> /dev/null); then
            expected=$(awk 'NR == 1 { print $1 }' "$csum")
            actual=$(sha256sum -- "$path" 2> /dev/null | awk '{ print $1 }')
            reason="SHA-256 mismatch (stored ${expected:0:16}..., actual ${actual:0:16}...)"
        fi
    else
        cur=$(mktemp "$CHECKSUM_DIR/.tmp_verify.XXXXXX") || { ui_err "Cannot create temp file"; return "$EX_PERM"; }
        register_tmp "$cur"
        if ! checksum_snapshot_manifest "$path" "$cur"; then
            reason="snapshot could not be read completely"
        elif ! diff -q -- "$csum" "$cur" > /dev/null; then
            detail=$(diff -- "$csum" "$cur" | grep '^[<>]' | head -n 8 | cut -c1-100)
            reason="snapshot content differs from its manifest ($(diff -- "$csum" "$cur" | grep -c '^[<>]') changed line(s) in manifest comparison)"
        fi
        rm -f -- "$cur"
    fi

    now=$(date '+%Y-%m-%d %H:%M:%S')
    if [[ -z "$reason" ]]; then
        if av_lock; then
            cat_update_field "$id" 10 VERIFIED
            cat_update_field "$id" 11 "$now"
            av_unlock
        else
            ui_warn "Catalogue not updated (another operation is running)."
        fi
        case "$mode" in
            inline) ui_kv "Integrity" "VERIFIED  (SHA-256)" "$C_OK" ;;
            quiet) ;;
            *) ui_result ok VERIFIED "Backup #$id  $name" ;;
        esac
        log_msg VERIFY "Integrity verified: ID=$id name=$name"
        return 0
    fi

    if av_lock; then
        cat_update_field "$id" 10 FAILED
        cat_update_field "$id" 11 "$now"
        av_unlock
    fi
    [[ "$mode" == inline ]] && ui_kv "Integrity" "FAILED" "$C_ERR"
    ui_result fail FAILED "Backup #$id integrity check FAILED: $reason"
    [[ -n "$detail" ]] && printf '%s\n' "$detail" | sed 's/^/            /' >&2
    log_msg ERROR "Integrity check FAILED: ID=$id name=$name reason=$reason"
    alert_send FAIL "Backup #$id failed its integrity check" "$name: $reason"
    return "$EX_INTEGRITY"
}

# verify_all : verify every catalogued backup; non-zero if any fails
# verify_all : verify every catalogued backup; non-zero if any fails
verify_all() {
    local id rc=0 ok=0 bad=0
    while IFS= read -r id; do
        if verify_backup "$id"; then ok=$((ok + 1)); else bad=$((bad + 1)); rc=$EX_INTEGRITY; fi
    done < <(cat_ids)
    echo
    if ((bad == 0)); then ui_ok "Summary: $ok verified, $bad failed."; else ui_err "Summary: $ok verified, $bad failed."; fi
    return "$rc"
}

# verify_menu : menu option 4
# verify_menu : menu option 4
verify_menu() {
    local input id
    ui_title "INTEGRITY VERIFICATION" "Check backups against their stored SHA-256 records"
    list_backups noheader
    [[ -n "$(cat_ids)" ]] || return 0
    ui_note "Also: 'audit' = prove history untouched, 'drill' = test-restore files, 'health' = score"
    read -r -p "$(ui_ps "Backup to verify (ID, 'latest', 'a' = all, 'audit', 'drill', 'health', 'q' = cancel)")" input || return 0
    echo
    case "$input" in
        "" | q | Q) ui_info "Cancelled."; return 0 ;;
        a | A | all) verify_all; return $? ;;
        audit) ledger_audit full; return $? ;;
        drill) drill_run latest; return $? ;;
        health) health_report; return $? ;;
    esac
    if ! id=$(cat_resolve_id "$input"); then
        ui_err "Invalid or unknown backup ID: '$input'"
        return "$EX_USAGE"
    fi
    verify_backup "$id"
}
