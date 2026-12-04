#!/usr/bin/env bash
# =============================================================================
#  modules/remote.sh - copy backups to a second location (3-2-1 rule)
# =============================================================================
#  Reads   : $BACKUP_DIR (archives, snapshots, catalogue.db), $CHECKSUM_DIR
#  Writes  : <REMOTE_TARGET>/backups/  and  <REMOTE_TARGET>/checksums/
#  Used by : autovault.sh (--sync-remote, menu 9, after --backup when
#            REMOTE_SYNC=yes)
#  Needs   : utils.sh logger.sh alert.sh ; rsync, and ssh for user@host targets
#
#  REMOTE_TARGET is either  user@host:/path  (rsync over ssh, key login, no
#  password prompt) or an ordinary directory (USB disk, NAS mount, ...).
#
#  Safety
#    * push only - nothing is ever deleted on the target;
#    * temporary files (.tmp_*) and the lock file are never copied;
#    * after copying, every file is compared again by checksum (rsync -c), so
#      "copied" really means "identical";
#    * hard links of incremental snapshots are preserved (-H);
#    * ssh runs with BatchMode, so an unattended run can never hang on a prompt.
# =============================================================================

REMOTE_KIND=""      # ssh | local   (set by remote_prepare)
REMOTE_BASE=""      # target without trailing slash
RS_SSH=()           # extra rsync arguments for ssh targets

# remote_prepare : validate the configuration and fill REMOTE_KIND / REMOTE_BASE
remote_prepare() {
    local t="$REMOTE_TARGET"
    if [[ -z "$t" ]]; then
        ui_err "No remote target is configured. Set REMOTE_TARGET in the configuration file."
        return "$EX_USAGE"
    fi
    check_dependencies rsync || return $?
    RS_SSH=()
    if [[ "$t" =~ ^[^/]+: ]]; then                       # a ':' before the first '/'
        REMOTE_KIND=ssh
        check_dependencies ssh || return $?
        REMOTE_BASE="${t%/}"
        local e="ssh -o BatchMode=yes -o ConnectTimeout=15"
        [[ -n "$REMOTE_SSH_PORT" ]] && e+=" -p $((10#$REMOTE_SSH_PORT))"
        RS_SSH=(-e "$e")
        # create missing target folders on the remote side (needs rsync >= 3.2.3)
        rsync --help 2> /dev/null | grep -q -- '--mkpath' && RS_SSH+=(--mkpath)
    else
        REMOTE_KIND=local
        [[ "$t" == /* ]] || t="$AUTOVAULT_HOME/$t"
        REMOTE_BASE=$(realpath -m -- "$t")
        if path_is_inside "$REMOTE_BASE" "$BACKUP_DIR" || path_is_inside "$BACKUP_DIR" "$REMOTE_BASE" \
            || path_is_inside "$REMOTE_BASE" "$CHECKSUM_DIR" || path_is_inside "$CHECKSUM_DIR" "$REMOTE_BASE"; then
            ui_err "REMOTE_TARGET overlaps the backup or checksum folder; choose a different location."
            return "$EX_USAGE"
        fi
    fi
    return 0
}

# remote_copy SRC DESTNAME [extra rsync args] : one directory, honouring DRY_RUN
remote_copy() {
    local src="$1" sub="$2"
    shift 2
    rsync -aH --partial --exclude='.tmp_*' --exclude='.autovault.lock' "${RS_SSH[@]}" "$@" -- "$src/" "$REMOTE_BASE/$sub/"
}

# remote_sync : menu 9 / --sync-remote / automatic step after --backup
remote_sync() {
    local rc
    av_lock || return $?
    _remote_sync
    rc=$?
    av_unlock
    return "$rc"
}

_remote_sync() {
    local start=$SECONDS rc out sub src pass n=0 files=0 bytes=0 stats diff line shown=0
    ui_title "REMOTE COPY" "Copy backups and checksums to a second location"
    remote_prepare || return $?
    ui_kv "Target" "$REMOTE_TARGET"
    ui_kv "Method" "$([[ "$REMOTE_KIND" == ssh ]] && echo 'rsync over ssh' || echo 'rsync to a local / mounted folder')"
    ui_kv "Rule"   "push only - nothing is deleted on the target"
    echo
    log_msg REMOTE "Remote copy started: target=$REMOTE_TARGET dry_run=${DRY_RUN:-0}"

    if [[ "$REMOTE_KIND" == local ]] && ((${DRY_RUN:-0} == 0)); then
        ui_step "[1/3] Preparing the target folder"
        if ! mkdir -p -- "$REMOTE_BASE/backups" "$REMOTE_BASE/checksums" 2> /dev/null; then
            ui_err "Cannot create or write to $REMOTE_BASE"
            log_msg ERROR "Remote copy failed: cannot write to $REMOTE_BASE"
            alert_send FAIL "Remote copy failed" "Cannot write to $REMOTE_BASE"
            return "$EX_PERM"
        fi
    else
        ui_step "[1/3] Checking the target"
    fi

    ui_step "[2/3] $( ((${DRY_RUN:-0} == 1)) && echo 'Planning the copy (nothing is transferred)' || echo 'Copying (backups first, checksums last)')"
    for sub in backups checksums; do
        if [[ "$sub" == backups ]]; then src="$BACKUP_DIR"; else src="$CHECKSUM_DIR"; fi
        if ((${DRY_RUN:-0} == 1)); then
            out=$(remote_copy "$src" "$sub" -n --itemize-changes 2> /dev/null)
            rc=$?
            if ((rc != 0)) && [[ "$REMOTE_KIND" == local ]]; then
                # a target that does not exist yet is fine for a plan
                [[ -d "$REMOTE_BASE/$sub" ]] || { out=$(find "$src" -type f ! -name '.tmp_*' ! -name '.autovault.lock' -printf '>f+++++++++ %P\n'); rc=0; }
            fi
            if ((rc != 0)); then
                ui_err "Cannot reach the target (rsync exit $rc)."
                return "$EX_ERR"
            fi
            diff=$(grep -c '^>f' <<< "$out")
            files=$((files + diff))
            while IFS= read -r line; do
                [[ "$line" == '>f'* ]] || continue
                ((shown++ < 10)) && ui_changeline "  + ${sub}/${line#* }"
            done <<< "$out"
        else
            stats=$(remote_copy "$src" "$sub" --stats 2>&1)
            rc=$?
            if ((rc != 0)); then
                ui_err "Copy of $sub failed (rsync exit $rc)."
                printf '%s\n' "$stats" | tail -n 3 | sed 's/^/         /' >&2
                log_msg ERROR "Remote copy failed: rsync exit $rc while copying $sub to $REMOTE_TARGET"
                alert_send FAIL "Remote copy failed" "rsync exit $rc while copying $sub to $REMOTE_TARGET"
                return "$EX_ERR"
            fi
            n=$(awk -F': ' '/files transferred/ { gsub(/[^0-9]/, "", $2); print $2 + 0; exit }' <<< "$stats")
            files=$((files + ${n:-0}))
            n=$(awk -F': ' '/Total transferred file size/ { gsub(/[^0-9]/, "", $2); print $2 + 0; exit }' <<< "$stats")
            bytes=$((bytes + ${n:-0}))
        fi
    done

    if ((${DRY_RUN:-0} == 1)); then
        ((files > 10)) && ui_note "  ... and $((files - 10)) more"

        ui_done "DRY RUN - REMOTE COPY PLAN"
        ui_kv "Files to copy" "$files"
        ui_note "Nothing was transferred."
        return 0
    fi

    ui_step "[3/3] Verifying the copy by checksum"
    # rsync's quick check (size + time) can skip a small file that changed within the
    # same second (e.g. .seq).  The checksum comparison below catches that; a file
    # found different is re-copied once with --checksum, then compared again.
    diff=0
    for sub in backups checksums; do
        if [[ "$sub" == backups ]]; then src="$BACKUP_DIR"; else src="$CHECKSUM_DIR"; fi
        for pass in 1 2; do
            out=$(remote_copy "$src" "$sub" -n -c --itemize-changes 2> /dev/null)
            rc=$?
            n=$(grep -c '^>f' <<< "$out")
            ((rc == 0 && n == 0)) && break
            if ((pass == 1)); then remote_copy "$src" "$sub" -c > /dev/null 2>&1; fi
        done
        if ((rc != 0)); then diff=$((diff + 1)); else diff=$((diff + n)); fi
    done
    if ((diff > 0)); then
        ui_err "Verification failed: $diff file(s) on the target differ from the source."
        log_msg ERROR "Remote copy verification failed: $diff file(s) differ at $REMOTE_TARGET"
        alert_send FAIL "Remote copy verification failed" "$diff file(s) differ at $REMOTE_TARGET"
        return "$EX_INTEGRITY"
    fi

    ui_done "REMOTE COPY COMPLETED"
    ui_kv "Target"        "$REMOTE_TARGET"
    ui_kv "Files copied"  "$files"
    ui_kv "Data sent"     "$(human_size "$bytes")"
    ui_kv "Integrity"     "VERIFIED (checksum comparison)" "$C_OK"
    ui_kv "Duration"      "$((SECONDS - start))s"
    log_msg SUCCESS "Remote copy completed: target=$REMOTE_TARGET files=$files bytes=$bytes"
    return 0
}
