#!/usr/bin/env bash
# =============================================================================
#  modules/ledger.sh - tamper-evident backup history (hash chain) and --audit
# =============================================================================
#  Writes  : $BACKUP_DIR/ledger.chain   (append-only, one line per event)
#            $CHECKSUM_DIR/ledger.head  (copy of the newest entry: "SEQ HASH")
#  Reads   : catalogue, backups, checksum files
#  Used by : backup.sh (CREATE), cleanup.sh (DELETE), autovault.sh (--audit,
#            scheduled runs), verify.sh menu
#  Needs   : utils.sh logger.sh catalogue.sh
#
#  WHY A LEDGER?
#  A checksum proves that ONE file is unchanged.  It does not prove that the
#  HISTORY is complete: someone could delete a backup, edit the catalogue and
#  nobody would notice.  Every event (backup created, backup deleted by the
#  retention policy) is therefore chained to the one before it, like a small
#  blockchain:
#
#     SEQ|EPOCH|EVENT|ID|NAME|ARTIFACT_SHA256|PREV_HASH|HASH
#     HASH = sha256( PREV_HASH | SEQ | EPOCH | EVENT | ID | NAME | ARTIFACT_SHA256 )
#
#  Changing, removing, inserting or re-ordering ANY line breaks every hash after
#  it.  ARTIFACT_SHA256 is the archive's SHA-256 for a full backup and the
#  SHA-256 of the per-file manifest for an incremental snapshot.
#
#  WHAT IT CAN AND CANNOT DETECT (be honest in the viva)
#    detects : edited / removed / re-ordered ledger lines, truncated ledger
#              (the head file remembers the newest entry), backups deleted or
#              replaced behind AutoVault's back, catalogue lines removed or added,
#              archives whose content no longer matches what was recorded.
#    cannot  : an attacker who can rewrite the ledger AND the head file AND every
#              backup consistently.  Keep the head hash somewhere else (it is
#              printed by --audit, logged, and copied by the remote copy).
#    history older than the ledger is "ADOPTED" (trusted as found, once).
# =============================================================================

LEDGER_GENESIS="0000000000000000000000000000000000000000000000000000000000000000"
LEDGER_LAST_SEQ=0
LEDGER_LAST_HASH="$LEDGER_GENESIS"

ledger_file() { printf '%s/ledger.chain' "$BACKUP_DIR"; }
ledger_head_file() { printf '%s/ledger.head' "$CHECKSUM_DIR"; }

# ledger_hash PREV SEQ EPOCH EVENT ID NAME ART : the chain hash of one entry
ledger_hash() {
    local h
    h=$(printf '%s|%s|%s|%s|%s|%s|%s' "$@" | sha256sum)
    printf '%s' "${h%% *}"
}

# ledger_last : load the newest entry into LEDGER_LAST_SEQ / LEDGER_LAST_HASH
ledger_last() {
    local f line
    f=$(ledger_file)
    LEDGER_LAST_SEQ=0
    LEDGER_LAST_HASH="$LEDGER_GENESIS"
    [[ -s "$f" ]] || return 0
    line=$(tail -n 1 -- "$f")
    LEDGER_LAST_SEQ=$(cut -d'|' -f1 <<< "$line")
    LEDGER_LAST_HASH=$(cut -d'|' -f8 <<< "$line")
    [[ "$LEDGER_LAST_SEQ" =~ ^[0-9]+$ ]] || LEDGER_LAST_SEQ=0
}

# ledger_artifact_hash ID : what the ledger records for a backup ("-" if unknown)
ledger_artifact_hash() {
    local id="$1" type name cs h
    type=$(cat_field "$id" 2)
    name=$(cat_field "$id" 3)
    cs=$(checksum_file_for "$name")
    [[ -f "$cs" ]] || { printf -- '-'; return 0; }
    if [[ "$type" == FULL ]]; then
        h=$(cut -d' ' -f1 < "$cs" | head -n 1)
    else
        h=$(sha256sum < "$cs")
        h="${h%% *}"
    fi
    printf '%s' "${h:--}"
}

# ledger_append EVENT ID NAME ART : add one entry (single write, then the head file)
ledger_append() {
    local ev="$1" id="$2" name="$3" art="$4" epoch seq hash f head tmp
    f=$(ledger_file)
    ledger_last
    seq=$((LEDGER_LAST_SEQ + 1))
    epoch=$(date +%s)
    hash=$(ledger_hash "$LEDGER_LAST_HASH" "$seq" "$epoch" "$ev" "$id" "$name" "$art")
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$seq" "$epoch" "$ev" "$id" "$name" "$art" "$LEDGER_LAST_HASH" "$hash" >> "$f" || return 1
    head=$(ledger_head_file)
    tmp="$head.tmp.$$"
    if ! { printf '%s %s\n' "$seq" "$hash" > "$tmp" && mv -f -- "$tmp" "$head"; }; then rm -f -- "$tmp"; return 1; fi
}

# ledger_adopt_existing [SKIP_ID] : first use - record backups that already exist
ledger_adopt_existing() {
    local skip="${1:-}" id
    for id in $(cat_ids); do
        [[ "$id" == "$skip" ]] && continue
        ledger_append ADOPT "$id" "$(cat_field "$id" 3)" "$(ledger_artifact_hash "$id")" || return 1
    done
}

# ledger_record CREATE|DELETE ID : called by backup.sh and cleanup.sh.
# A ledger problem is logged but NEVER fails a backup or a cleanup.
ledger_record() {
    local ev="$1" id="$2" name art
    name=$(cat_field "$id" 3)
    [[ -n "$name" ]] || return 0
    if [[ ! -s "$(ledger_file)" ]]; then
        if [[ "$ev" == CREATE ]]; then ledger_adopt_existing "$id"; else ledger_adopt_existing; fi \
            || { log_msg WARN "Ledger: could not adopt existing backups"; return 0; }
    fi
    if [[ "$ev" == CREATE ]]; then art=$(ledger_artifact_hash "$id"); else art="-"; fi
    ledger_append "$ev" "$id" "$name" "$art" || log_msg WARN "Ledger: could not record $ev of backup $id"
    return 0
}

# ledger_count : number of ledger entries
ledger_count() { [[ -s "$(ledger_file)" ]] && wc -l < "$(ledger_file)" || echo 0; }

# ledger_audit [quick] : verify the chain, the catalogue and (unless quick) the disk.
#   exit 0 = passed, EX_INTEGRITY = tampering / damage found
ledger_audit() {
    local mode="${1:-full}" f head fails=0 warns=0 prev seq epoch ev id name art p h exp n=0 start=$SECONDS
    local line first_break="" hseq hhash cid cname cs ah t
    local -A live_name=() live_art=() seen=()
    f=$(ledger_file); head=$(ledger_head_file)
    ui_title "HISTORY AUDIT" "Prove that the backup history was not altered, removed or damaged"
    ui_kv "Ledger"  "$(ui_tilde "$f")"
    ui_kv "Depth"   "$([[ "$mode" == quick ]] && echo 'chain and catalogue only' || echo 'chain, catalogue and every backup on disk')"
    echo
    cat_init

    if [[ ! -s "$f" && -s "$head" ]]; then
        read -r hseq _ < "$head"
        ui_result fail "DELETED" "the ledger file is gone, but its head file remembers $hseq entries"
        log_msg ERROR "Audit FAILED: ledger file missing (head file remembers $hseq entries)"
        alert_send FAIL "Backup history audit failed" "the ledger file was deleted"
        return "$EX_INTEGRITY"
    fi
    if [[ ! -s "$f" ]]; then
        if [[ -z "$(cat_ids)" ]]; then
            ui_info "No backups and no ledger yet: nothing to audit."
            return 0
        fi
        if ((${DRY_RUN:-0} == 1)); then
            ui_info "DRY RUN: there is no ledger yet; a real audit would create one from the existing backups."
            return 0
        fi
        ui_info "No ledger yet: recording the $(cat_count) existing backup(s) as ADOPTED (trusted as found, once)."
        ledger_adopt_existing || { ui_err "Cannot write the ledger."; return "$EX_ERR"; }
    fi

    # 1. the chain itself
    ui_step "[1/4] Checking the hash chain"
    prev="$LEDGER_GENESIS"; exp=1
    while IFS= read -r line; do
        IFS='|' read -r seq epoch ev id name art p h <<< "$line"
        n=$((n + 1))
        if [[ "$seq" != "$exp" ]]; then first_break="entry $n: sequence is $seq, expected $exp (entry removed or inserted)"; break; fi
        if [[ "$p" != "$prev" ]]; then first_break="entry $seq: points to a different predecessor (history was changed before it)"; break; fi
        if [[ "$(ledger_hash "$p" "$seq" "$epoch" "$ev" "$id" "$name" "$art")" != "$h" ]]; then first_break="entry $seq ($ev #$id): its content does not match its hash (edited)"; break; fi
        case "$ev" in
            CREATE | ADOPT) live_name[$id]="$name"; live_art[$id]="$art" ;;
            DELETE) unset "live_name[$id]" "live_art[$id]" ;;
        esac
        prev="$h"; exp=$((exp + 1))
    done < "$f"
    if [[ -n "$first_break" ]]; then
        ui_result fail "BROKEN" "$first_break"
        fails=$((fails + 1))
    else
        ui_ok "$n entries, every hash links to the one before"
    fi

    # 2. the head file remembers the newest entry (detects a truncated ledger)
    ui_step "[2/4] Comparing with the remembered head"
    if [[ -z "$first_break" ]]; then
        if [[ -f "$head" ]]; then
            read -r hseq hhash < "$head"
            if ((hseq > n)); then
                ui_result fail "TRUNCATED" "the head file says entry $hseq exists but the ledger ends at $n"
                fails=$((fails + 1))
            elif ((hseq == n)) && [[ "$hhash" != "$prev" ]]; then
                ui_result fail "MISMATCH" "the newest ledger entry differs from the remembered head"
                fails=$((fails + 1))
            elif ((hseq < n)); then
                ui_info "head file is behind the ledger ($hseq < $n); refreshed"
                printf '%s %s\n' "$n" "$prev" > "$head" 2> /dev/null || true
            else
                ui_ok "head matches the newest entry"
            fi
        else
            ui_warn "no head file; creating it now"
            warns=$((warns + 1))
            ((${DRY_RUN:-0} == 1)) || printf '%s %s\n' "$n" "$prev" > "$head" 2> /dev/null || true
        fi
    else
        ui_info "skipped (the chain is already broken)"
    fi

    # 3. the catalogue must agree with the ledger
    ui_step "[3/4] Comparing the catalogue with the ledger"
    local before=$fails
    if [[ -z "$first_break" ]]; then
        for cid in $(cat_ids); do
            seen[$cid]=1
            cname=$(cat_field "$cid" 3)
            if [[ -z "${live_name[$cid]:-}" ]]; then
                ui_result fail "UNRECORDED" "backup #$cid is in the catalogue but not in the ledger (added, or recorded as deleted)"
                fails=$((fails + 1))
            elif [[ "${live_name[$cid]}" != "$cname" ]]; then
                ui_result fail "RENAMED" "backup #$cid: catalogue says '$cname', ledger says '${live_name[$cid]}'"
                fails=$((fails + 1))
            fi
        done
        for id in "${!live_name[@]}"; do
            [[ -n "${seen[$id]:-}" ]] || { ui_result fail "MISSING" "backup #$id (${live_name[$id]}) was recorded but its catalogue entry is gone"; fails=$((fails + 1)); }
        done
        ((fails == before)) && ui_ok "${#live_name[@]} live backup(s) match the catalogue"
    else
        ui_info "skipped (the chain is already broken)"
    fi

    # 4. every live backup on disk must still be what was recorded
    if [[ "$mode" == quick ]]; then
        ui_step "[4/4] Backups on disk: skipped (quick audit)"
    else
        ui_step "[4/4] Checking every backup on disk against the ledger"
        before=$fails
        if [[ -z "$first_break" ]]; then
            for id in $(printf '%s\n' "${!live_name[@]}" | sort -n); do
                name="${live_name[$id]}"
                cs=$(checksum_file_for "$name")
                if [[ ! -e "$BACKUP_DIR/$name" ]]; then
                    ui_result fail "MISSING" "#$id $name: not on disk"; fails=$((fails + 1)); continue
                fi
                if [[ ! -f "$cs" ]]; then
                    ui_result fail "NO-CHECKSUM" "#$id $name: checksum file is gone"; fails=$((fails + 1)); continue
                fi
                t=$(cat_field "$id" 2)
                if [[ "$t" == FULL ]]; then
                    ah=$(sha256sum < "$BACKUP_DIR/$name"); ah="${ah%% *}"
                else
                    ah=$(sha256sum < "$cs"); ah="${ah%% *}"
                fi
                if [[ "${live_art[$id]}" != "-" && "$ah" != "${live_art[$id]}" ]]; then
                    ui_result fail "ALTERED" "#$id $name: content differs from what the ledger recorded"
                    fails=$((fails + 1))
                fi
            done
            ((fails == before)) && ui_ok "${#live_name[@]} backup(s) are exactly what the ledger recorded"
            # things on disk that the ledger has never heard of
            while IFS= read -r p; do
                p="${p##*/}"
                ((${#live_name[@]} > 0)) && for id in "${!live_name[@]}"; do [[ "${live_name[$id]}" == "$p" ]] && continue 2; done
                ui_warn "'$p' is in the backup folder but not in the ledger"
                warns=$((warns + 1))
            done < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 \( -name 'backup_*' -o -name 'incr_*' \) ! -name '.tmp_*' 2> /dev/null | sort)
        else
            ui_info "skipped (the chain is already broken)"
        fi
    fi

    if ((fails == 0)); then
        ui_done "AUDIT PASSED"
        ui_kv "Ledger entries" "$n"
        ui_kv "Live backups"   "${#live_name[@]}"
        ui_kv "Chain head"     "${prev:0:32}"
        ui_note "Note the chain head down somewhere else to anchor the history."
        ((warns > 0)) && ui_kv "Warnings" "$warns" "$C_WARN"
        ui_kv "Duration"       "$((SECONDS - start))s"
        log_msg VERIFY "Audit passed: entries=$n live=${#live_name[@]} head=${prev:0:16} warnings=$warns mode=$mode"
        return 0
    fi
    echo
    ui_warn "AUDIT FAILED: $fails problem(s). Do not trust this vault until they are explained."
    echo
    ui_kv "Problems" "$fails" "$C_ERR"
    ui_kv "Ledger entries" "$n"
    log_msg ERROR "Audit FAILED: $fails problem(s), entries=$n mode=$mode ${first_break:+first_break=$first_break}"
    alert_send FAIL "Backup history audit failed" "$fails problem(s); ${first_break:-see the audit output}"
    return "$EX_INTEGRITY"
}
