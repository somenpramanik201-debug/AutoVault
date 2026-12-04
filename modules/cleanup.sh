#!/usr/bin/env bash
# =============================================================================
#  modules/cleanup.sh - retention policy (delete expired backup sets)
# =============================================================================
#  Reads   : catalogue, $RETENTION_DAYS
#  Deletes : backup + its checksum file + its catalogue line  (nothing else)
#  Used by : autovault.sh (menu 6, --cleanup, and after scheduled backups)
#  Needs   : utils.sh logger.sh catalogue.sh
#
#  A backup is DELETED only when ALL of these hold:
#    * it is older than RETENTION_DAYS            (age taken from the catalogue)
#    * no backup that is being KEPT depends on it (parent/child chain rule)
#    * it is not the newest backup of its type    (never delete your last copy)
#    * its name is a valid AutoVault name and resolves to a path directly
#      inside BACKUP_DIR                          (never touches other files)
# =============================================================================

# Results of cleanup_plan (parallel arrays / maps)
declare -a CLEAN_DELETE=()      # IDs to delete, oldest first
declare -A CLEAN_KEPT_REASON=() # expired-but-kept ID -> reason

# cleanup_plan : compute which IDs may be deleted
cleanup_plan() {
    local now cutoff id type epoch parent changed t p
    local -a ids=()
    local -A parent_of=() newest=() newest_epoch=() cand=()
    CLEAN_DELETE=()
    CLEAN_KEPT_REASON=()

    now=$(date +%s)
    cutoff=$((now - RETENTION_DAYS * 86400))

    while IFS='|' read -r id type _ epoch _ _ _ parent _; do
        ids+=("$id"); parent_of[$id]=$parent
        # newest of each type = highest creation time (ties: later catalogue line)
        if [[ -z "${newest_epoch[$type]:-}" ]] || ((epoch >= newest_epoch[$type])); then
            newest[$type]=$id; newest_epoch[$type]=$epoch
        fi
        ((epoch < cutoff)) && cand[$id]=1
    done < <(awk -F'|' '!/^#/ && NF >= 11' "$CATALOGUE_FILE")

    # Rule: never delete the newest backup of each type.
    for t in "${!newest[@]}"; do
        id=${newest[$t]}
        if [[ -n "${cand[$id]:-}" ]]; then
            unset "cand[$id]"
            CLEAN_KEPT_REASON[$id]="newest ${t} backup - last remaining copy"
        fi
    done

    # Rule: keep every backup that a surviving backup depends on.
    # Repeat until nothing changes (a rescued parent may itself have a parent).
    changed=1
    while ((changed)); do
        changed=0
        for id in "${ids[@]}"; do
            [[ -z "${cand[$id]:-}" ]] || continue            # only survivors protect parents
            p=${parent_of[$id]}
            if [[ "$p" != "-" && -n "${cand[$p]:-}" ]]; then
                unset "cand[$p]"
                CLEAN_KEPT_REASON[$p]="required by newer backup #$id (chain consistency)"
                changed=1
            fi
        done
    done

    for id in "${ids[@]}"; do
        [[ -n "${cand[$id]:-}" ]] && CLEAN_DELETE+=("$id")
    done
    return 0
}

# cleanup_delete_set ID : remove one backup set safely
cleanup_delete_set() {
    local id="$1" name path csum type age created epoch
    name=$(cat_field "$id" 3)
    type=$(cat_field "$id" 2)
    created=$(cat_field "$id" 5)
    epoch=$(cat_field "$id" 4)
    age=$((($(date +%s) - epoch) / 86400))

    if ! valid_backup_name "$name"; then
        ui_err "Skipping #$id: invalid name in catalogue."
        log_msg ERROR "Cleanup skipped ID=$id: invalid backup name"
        return "$EX_ERR"
    fi
    path="$BACKUP_DIR/$name"
    csum=$(checksum_file_for "$name")

    # Final guard: the resolved path must be EXACTLY <BACKUP_DIR>/<name>.
    if [[ "$(realpath -m -- "$path")" != "$(realpath -m -- "$BACKUP_DIR")/$name" ]]; then
        ui_err "Skipping #$id: path escapes the backup directory."
        log_msg ERROR "Cleanup refused ID=$id: path outside BACKUP_DIR"
        return "$EX_ERR"
    fi

    if [[ -e "$path" || -L "$path" ]]; then
        chmod -R u+rwX -- "$path" 2> /dev/null || true       # snapshots may contain read-only dirs
        if ! rm -rf --one-file-system -- "$path"; then
            ui_err "Could not delete $path (kept in catalogue)."
            log_msg ERROR "Cleanup failed to delete ID=$id name=$name"
            return "$EX_ERR"
        fi
    fi
    rm -f -- "$csum"
    ledger_record DELETE "$id"
    cat_remove "$id"
    ui_ok "Deleted #$id  $name  (age ${age} days)"
    log_msg CLEANUP "Deleted backup set: ID=$id type=$type name=$name created=$created age=${age}d"
    return 0
}

# cleanup_run [yes] : show the plan, ask (unless "yes"), delete
cleanup_run() {
    local rc
    av_lock || return $?
    _cleanup_run "${1:-}"
    rc=$?
    av_unlock
    return "$rc"
}

_cleanup_run() {
    local assume_yes="${1:-}" id now age deleted=0 failed=0 stale=0
    ui_title "RETENTION CLEANUP" "Remove backups older than ${RETENTION_DAYS} days; chains and the newest copy are protected"
    ui_kv "Location"  "$(ui_tilde "$BACKUP_DIR")"
    ui_kv "Retention" "${RETENTION_DAYS} days"
    cat_init
    now=$(date +%s)
    ((${DRY_RUN:-0} == 1)) && ui_info "DRY RUN: the plan is shown, but nothing will be deleted."
    log_msg CLEANUP "Cleanup started: retention=${RETENTION_DAYS}d dry_run=${DRY_RUN:-0}"

    # Stale temp files left behind by a crashed/killed backup (older than 1 day).
    stale=$(find "$BACKUP_DIR" "$CHECKSUM_DIR" -maxdepth 1 -name '.tmp_*' -mmin +1440 2> /dev/null | wc -l)
    if ((stale > 0 && ${DRY_RUN:-0} == 1)); then
        ui_info "Would remove $stale stale temporary item(s)."
    elif ((stale > 0)); then
        find "$BACKUP_DIR" "$CHECKSUM_DIR" -maxdepth 1 -name '.tmp_*' -mmin +1440 -exec chmod -R u+rwX -- {} + -exec rm -rf -- {} + 2> /dev/null
        ui_info "Removed $stale stale temporary item(s)."
        log_msg CLEANUP "Removed $stale stale temp item(s)"
    fi

    cleanup_plan
    if ((${#CLEAN_KEPT_REASON[@]} > 0)); then
        ui_section "EXPIRED BUT KEPT"
        for id in "${!CLEAN_KEPT_REASON[@]}"; do
            printf '  %s#%-3s%s %s%-30s%s %s%s%s\n' "$C_HEAD" "$id" "$C_RESET" "$C_TEXT" "$(ui_clip "$(cat_field "$id" 3)" 30)" "$C_RESET" "$C_DESC" "${CLEAN_KEPT_REASON[$id]}" "$C_RESET"
        done
    fi
    if ((${#CLEAN_DELETE[@]} == 0)); then
        echo
        ui_ok "Nothing to delete: no backup is eligible for removal."
        log_msg CLEANUP "Cleanup finished: nothing to delete"
        return 0
    fi

    ui_section "ELIGIBLE FOR DELETION"
    printf '  %s%-4s %-30s %-17s %s%s\n' "$C_MUTED" ID NAME TYPE AGE "$C_RESET"
    ui_rule
    for id in "${CLEAN_DELETE[@]}"; do
        age=$(((now - $(cat_field "$id" 4)) / 86400))
        printf '  %s%-4s%s %-30s %-17s %s days\n' "$C_HEAD" "$id" "$C_RESET" "$(ui_clip "$(cat_field "$id" 3)" 30)" "$(type_label "$id")" "$age"
    done
    ui_rule

    if ((${DRY_RUN:-0} == 1)); then
        echo
        ui_done "DRY RUN - NOTHING WAS DELETED"
        ui_kv "Would delete" "${#CLEAN_DELETE[@]} backup set(s)"
        log_msg CLEANUP "Dry run: ${#CLEAN_DELETE[@]} backup set(s) would be deleted"
        return 0
    fi
    if [[ "$assume_yes" != yes ]]; then
        if ! confirm "Permanently delete these ${#CLEAN_DELETE[@]} backup set(s)?"; then
            ui_info "Cleanup cancelled; nothing was deleted."
            log_msg CLEANUP "Cleanup cancelled by user"
            return 0
        fi
        echo
    fi

    for id in "${CLEAN_DELETE[@]}"; do
        if cleanup_delete_set "$id"; then deleted=$((deleted + 1)); else failed=$((failed + 1)); fi
    done
    if ((failed == 0)); then ui_done "CLEANUP COMPLETED"; else ui_warn "Cleanup finished with errors."; echo; fi
    ui_kv "Deleted"   "$deleted"
    ui_kv "Failed"    "$failed" "$([[ $failed -gt 0 ]] && printf '%s' "$C_ERR")"
    ui_kv "Remaining" "$(cat_count) backups"
    log_msg CLEANUP "Cleanup finished: deleted=$deleted failed=$failed"
    ((deleted > 0)) && rescue_refresh
    ((failed == 0)) || return "$EX_ERR"
    return 0
}
