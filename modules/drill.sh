#!/usr/bin/env bash
# =============================================================================
#  modules/drill.sh - restore drills ("a backup is only as good as its restore")
# =============================================================================
#  Reads   : backups, checksums, (for full backups) the live source folder
#  Writes  : a temporary folder under $RESTORE_DIR (always removed again),
#            logs/last_drill.txt (result of the newest drill)
#  Used by : autovault.sh (--drill, verify menu, optional after scheduled backups)
#  Needs   : utils.sh logger.sh catalogue.sh verify.sh alert.sh ; shuf (coreutils)
#
#  A drill takes a random sample of files from a backup, REALLY restores them
#  into a temporary folder and compares every restored file:
#    incremental snapshot : against the SHA-256 in its manifest (independent proof)
#    full archive         : against the live source file when that file has not
#                           changed since the backup was made (independent proof);
#                           otherwise size against the archive listing only.
#  The report says exactly how many files had which kind of proof.
#  The drill never touches the backups and never overwrites anything.
# =============================================================================

drill_state_file() { printf '%s/last_drill.txt' "${LOG_FILE%/*}"; }

# drill_last_line : text for the dashboard ("never" if no drill has run)
drill_last_line() {
    local f stamp result ok total
    f=$(drill_state_file)
    [[ -s "$f" ]] || { printf 'never run'; return 0; }
    IFS='|' read -r _ stamp result ok total _ < "$f"
    printf '%s  %s (%s/%s files)' "$stamp" "$result" "$ok" "$total"
}

# drill_run [ID|latest|all] : menu / --drill
drill_run() {
    local target="${1:-latest}" id rc=0 worst=0
    local -a ids=()
    av_lock || return $?
    ui_title "RESTORE DRILL" "Restore a random sample of files and prove they come back intact"
    cat_init
    if [[ -z "$(cat_ids)" ]]; then
        ui_warn "There are no backups to test yet."
        av_unlock
        return "$EX_NOTFOUND"
    fi
    if [[ "$target" == all ]]; then
        mapfile -t ids < <(cat_ids)
    else
        if ! id=$(cat_resolve_id "$target"); then
            ui_err "Backup '$target' not found. See: ./autovault.sh --list"
            av_unlock
            return "$EX_NOTFOUND"
        fi
        ids=("$id")
    fi
    ui_kv "Sample size" "${DRILL_FILES} random file(s) per backup"
    ((${DRY_RUN:-0} == 1)) && ui_info "DRY RUN: the sample is chosen and shown, but nothing is restored."
    echo
    for id in "${ids[@]}"; do
        _drill_one "$id"
        rc=$?
        ((rc > worst)) && worst=$rc
    done
    av_unlock
    return "$worst"
}

# _drill_one ID
_drill_one() {
    local id="$1" name type path source epoch base tmp rel i start=$SECONDS
    local total_files=0 n=0 ok=0 strong=0 weak=0 bad=0 want h live lh csum line sz
    local -a picks=() members=() sizes=() hashes=() lines=()
    name=$(cat_field "$id" 3)
    type=$(cat_field "$id" 2)
    epoch=$(cat_field "$id" 4)
    source=$(cat_field "$id" 9)
    path="$BACKUP_DIR/$name"
    base="${source##*/}"
    csum=$(checksum_file_for "$name")

    ui_section "BACKUP #$id"
    ui_kv "Name" "$name"
    ui_kv "Type" "$(type_label "$id")"
    if ! valid_backup_name "$name" || [[ ! -e "$path" ]]; then
        ui_result fail "MISSING" "the backup is not on disk"
        log_msg ERROR "Drill failed: backup ID=$id is missing"
        _drill_record FAILED 0 0 "$id"
        alert_send FAIL "Restore drill failed" "backup #$id is missing from disk"
        return "$EX_NOTFOUND"
    fi

    ui_step "[1/3] Choosing a random sample"
    if [[ "$type" == FULL ]]; then
        # "size<TAB>member" for every regular file in the archive
        mapfile -t lines < <(tar -tvf "$path" --quoting-style=literal 2> /dev/null \
            | awk '$1 ~ /^-/ { s = $3; r = $0; for (i = 0; i < 5; i++) sub(/^[^ ]+ +/, "", r); print s "\t" r }')
    else
        # "hash<TAB>./relative/path" from the snapshot's manifest
        [[ -f "$csum" ]] && mapfile -t lines < <(awk '{ h = substr($0, 1, 64); f = substr($0, 67); if (f != "") print h "\t" f }' "$csum")
    fi
    total_files=${#lines[@]}
    if ((total_files == 0)); then
        ui_info "This backup contains no regular files: nothing to restore."
        _drill_record PASSED 0 0 "$id"
        return 0
    fi
    mapfile -t picks < <(printf '%s\n' "${lines[@]}" | shuf -n "$DRILL_FILES")
    n=${#picks[@]}
    ui_info "$n of $total_files file(s) chosen"

    if ((${DRY_RUN:-0} == 1)); then
        for line in "${picks[@]}"; do ui_note "    ${line#*$'\t'}"; done
        ui_done "DRY RUN - NOTHING WAS RESTORED"
        return 0
    fi

    ui_step "[2/3] Checking the backup and restoring the sample into a temporary folder"
    if ! verify_backup "$id" quiet; then
        ui_result fail "FAILED" "the backup fails its integrity check; the drill stops here"
        _drill_record FAILED 0 "$n" "$id"
        return "$EX_INTEGRITY"
    fi
    tmp=$(mktemp -d "$RESTORE_DIR/.drill_XXXXXX" 2> /dev/null) || { ui_err "Cannot create a temporary folder in $RESTORE_DIR"; return "$EX_PERM"; }
    register_tmp "$tmp"
    for line in "${picks[@]}"; do
        if [[ "$type" == FULL ]]; then
            sizes+=("${line%%$'\t'*}"); members+=("${line#*$'\t'}")
        else
            hashes+=("${line%%$'\t'*}"); members+=("${line#*$'\t'}")
        fi
    done
    if [[ "$type" == FULL ]]; then
        tar -xpf "$path" -C "$tmp" --no-wildcards -- "${members[@]}" 2> /dev/null || ui_warn "tar reported a problem while extracting"
    else
        for rel in "${members[@]}"; do
            rsync -aR -- "$path/./${rel#./}" "$tmp/" 2> /dev/null || ui_warn "could not copy $rel"
        done
    fi

    ui_step "[3/3] Comparing every restored file"
    for ((i = 0; i < n; i++)); do
        rel="${members[$i]}"
        if [[ ! -f "$tmp/${rel#./}" ]]; then
            ui_result fail "NOT RESTORED" "$rel"; bad=$((bad + 1)); continue
        fi
        if [[ "$type" == FULL ]]; then
            sz=$(stat -c %s -- "$tmp/$rel")
            if [[ "$sz" != "${sizes[$i]}" ]]; then
                ui_result fail "WRONG SIZE" "$rel (restored $sz bytes, archive says ${sizes[$i]})"; bad=$((bad + 1)); continue
            fi
            live="$source/${rel#"$base"/}"
            if [[ -f "$live" && ! -L "$live" ]] && (($(stat -c %Y -- "$live") <= epoch)) && [[ "$(stat -c %s -- "$live")" == "$sz" ]]; then
                h=$(sha256sum < "$tmp/$rel"); lh=$(sha256sum < "$live")
                if [[ "$h" == "$lh" ]]; then strong=$((strong + 1)); ok=$((ok + 1))
                else ui_result fail "DIFFERENT" "$rel (restored copy differs from the unchanged source file)"; bad=$((bad + 1)); fi
            else
                weak=$((weak + 1)); ok=$((ok + 1))      # source changed since the backup: size check only
            fi
        else
            want="${hashes[$i]}"
            h=$(sha256sum < "$tmp/${rel#./}"); h="${h%% *}"
            if [[ "$h" == "$want" ]]; then strong=$((strong + 1)); ok=$((ok + 1))
            else ui_result fail "DIFFERENT" "$rel (SHA-256 does not match the manifest)"; bad=$((bad + 1)); fi
        fi
    done
    chmod -R u+rwX -- "$tmp" 2> /dev/null || true
    rm -rf -- "$tmp"

    if ((bad == 0)); then
        ui_done "DRILL PASSED"
        _drill_record PASSED "$ok" "$n" "$id"
        log_msg SUCCESS "Restore drill passed: ID=$id files=$ok/$n proof_strong=$strong proof_size_only=$weak"
    else
        ui_warn "DRILL FAILED: $bad of $n file(s) did not come back intact."
        echo
        _drill_record FAILED "$ok" "$n" "$id"
        log_msg ERROR "Restore drill FAILED: ID=$id restored_ok=$ok/$n bad=$bad"
        alert_send FAIL "Restore drill failed" "backup #$id: $bad of $n sampled file(s) did not restore intact"
    fi
    ui_kv "Files restored"  "$ok of $n"
    ui_kv "Byte-exact proof" "$strong file(s)   $([[ "$type" == FULL ]] && echo '(compared with the unchanged live source)' || echo '(SHA-256 from the manifest)')"
    ((weak > 0)) && ui_kv "Size check only" "$weak file(s)   (source changed since this backup)"
    ui_kv "Duration" "$((SECONDS - start))s"
    ((bad == 0)) || return "$EX_INTEGRITY"
    return 0
}

# _drill_record PASSED|FAILED OK TOTAL ID : remember the newest result
_drill_record() {
    printf '%s|%s|%s|%s|%s|%s\n' "$(date +%s)" "$(date '+%Y-%m-%d %H:%M')" "$1" "$2" "$3" "$4" > "$(drill_state_file)" 2> /dev/null || true
}
