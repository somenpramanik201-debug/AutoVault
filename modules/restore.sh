#!/usr/bin/env bash
# =============================================================================
#  modules/restore.sh - safe restoration of full and incremental backups
# =============================================================================
#  Reads   : backup (archive/snapshot), checksum file, catalogue
#  Writes  : $RESTORE_DIR/restore_<ID>_<timestamp>/   (always a NEW directory)
#  Used by : autovault.sh (menu 5, --restore ID)
#  Needs   : utils.sh logger.sh catalogue.sh verify.sh
#
#  Safety rules implemented here
#   1. The backup is verified (SHA-256) BEFORE anything is extracted.
#   2. Files are restored into a brand-new directory, so nothing that already
#      exists (including your original files) can be overwritten.
#   3. Archive contents are validated first: absolute paths, "..", and writing
#      through a symlink are rejected (path-traversal / "tar slip" defence).
#   4. After extraction the result is checked (entry count, and for
#      incremental snapshots every file against the manifest).
#
#  Single file / folder restore:  RESTORE_ONLY="docs/report.txt" (a path
#  relative to the source folder; set by --path or the menu).  Only that item is
#  extracted; every safety rule above still applies, and ".." or absolute paths
#  are refused.
#  Dry run (DRY_RUN=1): integrity check, validation and a plan - no folder is
#  created and nothing is extracted.
# =============================================================================

# restore_validate_archive ARCHIVE : 0 = safe, EX_INTEGRITY = unsafe/corrupt
restore_validate_archive() {
    local archive="$1" list links vlist bad unsafe_links
    list=$(mktemp) || return "$EX_ERR"
    links=$(mktemp) || return "$EX_ERR"
    vlist=$(mktemp) || return "$EX_ERR"
    register_tmp "$list"; register_tmp "$links"; register_tmp "$vlist"

    if ! tar -tf "$archive" > "$list" 2> /dev/null; then
        ui_err "The archive cannot be read (corrupt or not a tar file)."
        return "$EX_INTEGRITY"
    fi

    # (a) absolute names or ".." components
    bad=$(awk '$0 ~ /^\// || $0 == ".." || $0 ~ /^\.\.\// || $0 ~ /\/\.\.\// || $0 ~ /\/\.\.$/ { n++ } END { print n + 0 }' "$list")
    if ((bad > 0)); then
        ui_err "UNSAFE ARCHIVE: $bad member(s) use absolute paths or '..' (path traversal). Restore refused."
        awk '$0 ~ /^\// || $0 == ".." || $0 ~ /^\.\.\// || $0 ~ /\/\.\.\// || $0 ~ /\/\.\.$/' "$list" | head -n 5 | sed 's/^/         /' >&2
        log_msg ERROR "Restore refused: archive contains path-traversal members"
        return "$EX_INTEGRITY"
    fi

    # (b) members that would be written THROUGH a symbolic link stored earlier
    #     in the same archive (e.g. link "x -> /etc" followed by "x/passwd").
    #     'tar -tv' prints: perms owner/group size date time name -> target
    tar -tvf "$archive" --quoting-style=literal > "$vlist" 2> /dev/null
    ARCHIVE_TOTAL_BYTES=$(awk '$1 ~ /^-/ { s += $3 } END { print s + 0 }' "$vlist")
    awk '$1 ~ /^l/ { s = $0; for (i = 0; i < 5; i++) sub(/^[^ ]+ +/, "", s); n = index(s, " -> "); if (n > 0) print substr(s, 1, n - 1) }' "$vlist" > "$links"
    if [[ -s "$links" ]]; then
        bad=$(awk 'NR == FNR { l[$0] = 1; next }
                   { s = $0; for (n = length(s); n > 0; n--) if (substr(s, n, 1) == "/") { if (substr(s, 1, n - 1) in l) { c++; break } } }
                   END { print c + 0 }' "$links" "$list")
        if ((bad > 0)); then
            ui_err "UNSAFE ARCHIVE: $bad member(s) would be written through a symbolic link. Restore refused."
            log_msg ERROR "Restore refused: archive writes through symlinks"
            return "$EX_INTEGRITY"
        fi
        # (c) links that merely POINT outside are legal in backups; just inform.
        unsafe_links=$(awk '$1 ~ /^l/ { n = index($0, " -> "); t = substr($0, n + 4); if (t ~ /^\// || t ~ /(^|\/)\.\.(\/|$)/) c++ } END { print c + 0 }' "$vlist")
        ((unsafe_links > 0)) && ui_warn "$unsafe_links symbolic link(s) point outside the backup (kept as links, never followed)."
    fi
    ARCHIVE_ENTRY_COUNT=$(wc -l < "$list")
    ARCHIVE_FILE_COUNT=$(awk '!/\/$/ { n++ } END { print n + 0 }' "$list")
    return 0
}
ARCHIVE_ENTRY_COUNT=0
ARCHIVE_FILE_COUNT=0
ARCHIVE_TOTAL_BYTES=0

# restore_clean_path PATH : normalise a user-supplied path inside a backup.
# Refuses absolute paths, ".." components, newlines and '|'.  Prints the result.
RESTORE_ONLY=""
restore_clean_path() {
    local p="$1"
    while [[ "$p" == ./* ]]; do p="${p#./}"; done
    p="${p%/}"
    [[ -n "$p" && "$p" != . ]] || return 1
    [[ "$p" == /* || "$p" == *$'\n'* || "$p" == *'|'* ]] && return 1
    [[ "$p" == .. || "$p" == ../* || "$p" == */../* || "$p" == */.. ]] && return 1
    printf '%s' "$p"
}

# restore_select_members ARCHIVE MEMBER : does MEMBER (file or folder) exist in the
# archive?  Sets ARCHIVE_FILE_COUNT / ARCHIVE_TOTAL_BYTES to the selection only.
restore_select_members() {
    local archive="$1" member="$2" res
    res=$(tar -tvf "$archive" --no-wildcards --quoting-style=literal -- "$member" 2> /dev/null \
        | awk '{ n++ } $1 !~ /^d/ { f++ } $1 ~ /^-/ { s += $3 } END { print n + 0, f + 0, s + 0 }') || return 1
    # shellcheck disable=SC2086  # intentional word splitting of three numbers
    set -- $res
    (($1 > 0)) || return 1
    ARCHIVE_FILE_COUNT=$2
    ARCHIVE_TOTAL_BYTES=$3
    return 0
}

# restore_show_chain ID : explain/validate the incremental chain
restore_show_chain() {
    local id="$1" c chain=() missing=0 line=""
    while IFS= read -r c; do [[ -n "$c" ]] && chain+=("$c"); done < <(cat_chain "$id")
    for c in "${chain[@]}"; do
        [[ -d "$BACKUP_DIR/$(cat_field "$c" 3)" ]] || missing=$((missing + 1))
        line+="#$c"
        [[ "$c" != "$id" ]] && line+=" -> "
    done
    ui_info "Incremental chain (baseline -> selected): $line"
    if ((missing > 0)); then
        ui_warn "$missing earlier snapshot(s) of the chain are no longer on disk."
        ui_info "This is safe: every snapshot is self-contained (unchanged files are hard links)."
    fi
}

# restore_backup ID : returns 0 on success
# restore_backup ID [headed] : returns 0 on success ("headed" = caller already printed the title)
restore_backup() {
    local rc
    av_lock || return $?
    _restore_backup "$1" "${2:-}"
    rc=$?
    av_unlock
    return "$rc"
}

_restore_backup() {
    local id="$1" headed="${2:-}" name type path dest source base need_kb have_kb start restored nfiles vrc rsync_rc manifest
    local idxf progf="" only="" sel="" rel="" parent_real
    local -a rs_extra=() tar_members=()
    [[ "$headed" == headed ]] || ui_title "RESTORE ENGINE" "Restoring backup #$id into a new folder"
    if ! cat_exists "$id"; then
        ui_err "Backup ID '$id' does not exist."
        return "$EX_NOTFOUND"
    fi
    name=$(cat_field "$id" 3)
    type=$(cat_field "$id" 2)
    source=$(cat_field "$id" 9)
    if ! valid_backup_name "$name"; then
        ui_err "Catalogue entry #$id has an invalid name; refusing to use it."
        return "$EX_ERR"
    fi
    path="$BACKUP_DIR/$name"
    if [[ ! -e "$path" ]]; then
        ui_err "Backup #$id is catalogued but its data is missing from disk: $path"
        log_msg ERROR "Restore failed: backup data missing ID=$id name=$name"
        return "$EX_NOTFOUND"
    fi
    dest="$RESTORE_DIR/restore_${id}_$(date '+%Y%m%d_%H%M%S')"
    base="${source##*/}"
    if [[ -n "${RESTORE_ONLY:-}" ]]; then
        if ! only=$(restore_clean_path "$RESTORE_ONLY"); then
            ui_err "Invalid path '$RESTORE_ONLY'. Give a path inside the backup, relative to the source folder (no '..', no leading '/')."
            return "$EX_USAGE"
        fi
        [[ "$only" == "$base" ]] && only=""                  # the whole source folder = a normal restore
    fi
    if [[ -n "$only" ]]; then
        if [[ "$only" == "$base"/* ]]; then sel="$only"; rel="${only#"$base"/}"; else sel="$base/$only"; rel="$only"; fi
        dest="$RESTORE_DIR/restore_${id}_$(date '+%Y%m%d_%H%M%S')_partial"
    fi

    ui_kv "Backup"      "#$id  $name"
    ui_kv "Type"        "$([[ "$type" == FULL ]] && echo 'Full (tar archive)' || echo 'Incremental (rsync snapshot)')"
    [[ -n "$only" ]] && ui_kv "Only" "$only"
    ui_kv "Destination" "$(ui_tilde "$dest")"
    ((${DRY_RUN:-0} == 1)) && ui_info "DRY RUN: the backup is checked, but nothing will be extracted."
    echo

    start=$SECONDS
    if ((${DRY_RUN:-0} == 0)); then log_msg RESTORE "Restoration started: ID=$id name=$name${only:+ only=$only}"; fi

    ui_step "[1/4] Verifying integrity before restoring"
    if ! verify_backup "$id" quiet; then
        ui_err "Restore aborted: the backup is corrupted or modified. Nothing was extracted."
        log_msg ERROR "Restore aborted: integrity check failed ID=$id name=$name"
        return "$EX_INTEGRITY"
    fi

    ui_step "[2/4] Validating contents and destination"
    if [[ "$type" == FULL ]]; then
        restore_validate_archive "$path" || return $?
        if [[ -n "$only" ]]; then
            if ! restore_select_members "$path" "$sel"; then
                ui_err "'$only' was not found in backup #$id. Use a path relative to the source folder, e.g. docs/report.txt"
                log_msg ERROR "Restore failed: '$only' not found in backup ID=$id"
                return "$EX_NOTFOUND"
            fi
            tar_members=(--no-wildcards -- "$sel")
        fi
    else
        restore_show_chain "$id"
        manifest=$(checksum_file_for "$name")
        if [[ -n "$only" ]]; then
            parent_real="$path"; [[ "$rel" == */* ]] && parent_real=$(realpath -m -- "$path/${rel%/*}")
            if [[ ! -e "$path/$rel" && ! -L "$path/$rel" ]] || ! path_is_inside "$parent_real" "$path"; then
                ui_err "'$only' was not found in backup #$id. Use a path relative to the source folder, e.g. docs/report.txt"
                log_msg ERROR "Restore failed: '$only' not found in backup ID=$id"
                return "$EX_NOTFOUND"
            fi
            ARCHIVE_FILE_COUNT=$(find "$path/$rel" ! -type d | wc -l)
        fi
    fi

    if ! mkdir -p -- "$RESTORE_DIR" 2> /dev/null || [[ ! -w "$RESTORE_DIR" ]]; then
        ui_err "Restore directory is not writable: $RESTORE_DIR"
        log_msg ERROR "Restore failed: $RESTORE_DIR not writable"
        return "$EX_PERM"
    fi
    if [[ -e "$dest" ]]; then
        # Never overwrite silently.
        if ! confirm "Destination $dest already exists. Merge into it and overwrite files?"; then
            ui_info "Restore cancelled; nothing was changed."
            return "$EX_ERR"
        fi
    fi
    # Space needed = extracted size (exact for tar via its listing, logical size for snapshots)
    if [[ "$type" == FULL ]]; then
        need_kb=$(((ARCHIVE_TOTAL_BYTES + 1023) / 1024))
    elif [[ -n "$only" ]]; then
        need_kb=$(du -sk -- "$path/$rel" 2> /dev/null | awk '{ print $1 + 1 }')
    else
        need_kb=$(($(cat_field "$id" 6) / 1024 + 1))
    fi
    have_kb=$(free_kb "$RESTORE_DIR")
    if [[ "$have_kb" =~ ^[0-9]+$ ]] && ((have_kb < need_kb)); then
        ui_err "Not enough free space in $RESTORE_DIR (need about ${need_kb} KiB, have ${have_kb} KiB)."
        log_msg ERROR "Restore failed: insufficient disk space"
        return "$EX_ERR"
    fi
    if ((${DRY_RUN:-0} == 1)); then
        if [[ "$type" == FULL ]]; then nfiles=${ARCHIVE_FILE_COUNT}; else nfiles=$(find "$path${rel:+/$rel}" ! -type d | wc -l); fi
        ui_done "DRY RUN - NOTHING WAS RESTORED"
        ui_kv "Would restore"  "$nfiles file(s)${only:+  ($only)}"
        ui_kv "Into"           "$(ui_tilde "$dest")"
        ui_kv "Integrity"      "VERIFIED (backup is healthy)" "$C_OK"
        return 0
    fi
    mkdir -p -- "$dest" || { ui_err "Cannot create $dest"; return "$EX_PERM"; }

    ui_step "[3/4] Restoring files"
    if [[ "$type" == FULL ]]; then
        idxf=$(mktemp) || return "$EX_ERR"
        register_tmp "$idxf"
        ui_progress_enabled && ui_progress_start lines "$idxf" "$ARCHIVE_FILE_COUNT" files
        # -p keeps permissions; the archive was validated above.
        if ! tar -xpvf "$path" --index-file="$idxf" -C "$dest" "${tar_members[@]}"; then
            ui_progress_stop
            ui_err "Extraction failed. Partial data left in $dest for inspection."
            log_msg ERROR "Restore failed: tar extraction error ID=$id"
            return "$EX_ERR"
        fi
        ui_progress_stop complete
        nfiles=$(awk '!/\/$/ { n++ } END { print n + 0 }' "$idxf")
    else
        mkdir -p -- "$dest/$base"
        if ui_progress_enabled; then
            progf=$(mktemp) && register_tmp "$progf" && rs_extra=(--info=progress2 --no-inc-recursive)
            ui_progress_start rsync "$progf" 0 items
        fi
        if [[ -n "$only" ]]; then
            # "/./" marks where the kept path starts: only "$rel" is recreated under $dest/$base
            rsync -aR "${rs_extra[@]}" -- "$path/./$rel" "$dest/$base/" > "${progf:-/dev/null}"
        else
            rsync -a "${rs_extra[@]}" -- "$path/" "$dest/$base/" > "${progf:-/dev/null}"
        fi
        rsync_rc=$?
        if ((rsync_rc != 0)); then
            ui_progress_stop
            ui_err "rsync restore failed (exit $rsync_rc). Partial data left in $dest."
            log_msg ERROR "Restore failed: rsync exit $rsync_rc ID=$id"
            return "$EX_ERR"
        fi
        ui_progress_stop complete
    fi

    ui_step "[4/4] Checking the restored data"
    if [[ "$type" == FULL && -n "$only" ]]; then
        if [[ ! -e "$dest/$sel" && ! -L "$dest/$sel" ]]; then
            ui_err "'$only' was not restored."
            log_msg ERROR "Restore check failed: $only missing after extraction ID=$id"
            return "$EX_ERR"
        fi
    elif [[ "$type" == FULL ]]; then
        restored=$(find "$dest" -mindepth 1 | wc -l)
        if ((restored != ARCHIVE_ENTRY_COUNT)); then
            ui_warn "Entry count differs: archive lists $ARCHIVE_ENTRY_COUNT, restored $restored."
            log_msg WARN "Restore entry count mismatch ID=$id archive=$ARCHIVE_ENTRY_COUNT restored=$restored"
        fi
    else
        # every restored file must match the SHA-256 recorded when the snapshot was made
        if [[ -n "$only" ]]; then       # only the restored part of the manifest
            sel=$(awk -v p="./$rel" '{ f = substr($0, 67); if (f == p || index(f, p "/") == 1) print }' "$manifest")
        else
            sel="all"
        fi
        if [[ -z "$sel" ]] || (cd -- "$dest/$base" && if [[ "$sel" == all ]]; then sha256sum --check --status -- "$manifest"; else printf '%s\n' "$sel" | sha256sum --check --status; fi); then
            nfiles=$(find "$dest/$base" ! -type d | wc -l)
        else
            vrc=$?
            ui_err "Restored files do not match the manifest (exit $vrc)."
            log_msg ERROR "Restore check failed: manifest mismatch ID=$id"
            return "$EX_INTEGRITY"
        fi
    fi

    ui_done "RESTORE COMPLETED"
    ui_kv "Backup ID"       "$id   ($name)"
    ui_kv "Restored to"     "$(ui_tilde "$dest")"
    [[ -n "$only" ]] && ui_kv "Only" "$only"
    ui_kv "Files restored"  "$nfiles"
    ui_kv "Integrity"       "VERIFIED before restoring" "$C_OK"
    ui_kv "Duration"        "$((SECONDS - start))s"
    echo
    ui_note "Your original files were NOT touched. Copy what you need from the folder above."
    log_msg RESTORE "Restoration completed: ID=$id name=$name dest=$dest${only:+ only=$only}"
    return 0
}

# restore_menu : menu option 5
# restore_menu : menu option 5
restore_menu() {
    ui_title "RESTORE ENGINE" "Recover a backup into a new, separate folder"
    local only="" msg
    select_backup "Backup to restore" date || { ui_info "Restore cancelled."; return 0; }
    read -r -p "$(ui_ps "Only one file or folder? Path relative to the source folder (Enter = everything)")" only || return 0
    echo
    if [[ -n "$only" ]] && ! restore_clean_path "$only" > /dev/null; then
        ui_err "Invalid path '$only' (no '..', no leading '/'). Restore cancelled."
        return 0
    fi
    ui_note "Files are restored into a NEW folder under $(ui_tilde "$RESTORE_DIR"); nothing is overwritten."
    msg="Restore backup #$SELECTED_ID?"
    [[ -n "$only" ]] && msg="Restore \"$only\" from backup #$SELECTED_ID?"
    confirm "$msg" || { ui_info "Restore cancelled."; return 0; }
    echo
    RESTORE_ONLY="$only"
    restore_backup "$SELECTED_ID" headed
}
