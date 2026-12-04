#!/usr/bin/env bash
# =============================================================================
#  modules/backup.sh - full (tar+gzip) and incremental (rsync) backups
# =============================================================================
#  Reads   : $SOURCE_DIR
#  Writes  : $BACKUP_DIR (archive or snapshot), $CHECKSUM_DIR (via verify.sh),
#            catalogue (via catalogue.sh), log (via logger.sh)
#  Used by : autovault.sh (menu 1/2, --backup, --incremental)
#  Needs   : utils.sh logger.sh catalogue.sh verify.sh
#
#  FULL         tar -> gzip -> temp file -> integrity test -> rename -> checksum
#               -> catalogue.  Nothing is catalogued unless every step passed.
#  INCREMENTAL  rsync --link-dest snapshot:  every run produces a directory
#               that LOOKS like a complete copy of the source.  Files that did
#               not change since the previous snapshot are HARD LINKS to the
#               previous snapshot's files (no extra disk space); new/modified
#               files are real copies; deleted files are simply absent.
# =============================================================================

# shellcheck disable=SC2034  # read by autovault.sh
BACKUP_LAST_ID=""        # set after every successful backup (used by --backup)
SOURCE_REAL=""           # canonical source path (set by backup_preflight)

# backup_preflight : validate source/destination before doing any work
backup_preflight() {
    local need_kb have_kb
    if has_unsafe_chars "$SOURCE_DIR"; then
        ui_err "SOURCE_DIR contains an unsupported character (| % or newline)."
        log_msg ERROR "Backup refused: unsafe characters in SOURCE_DIR"
        return "$EX_USAGE"
    fi
    if [[ ! -e "$SOURCE_DIR" ]]; then
        ui_err "Source directory does not exist: $SOURCE_DIR"
        log_msg ERROR "Backup failed: source directory does not exist: $SOURCE_DIR"
        return "$EX_NOTFOUND"
    fi
    if [[ ! -d "$SOURCE_DIR" ]]; then
        ui_err "Source is not a directory: $SOURCE_DIR"
        log_msg ERROR "Backup failed: source is not a directory: $SOURCE_DIR"
        return "$EX_USAGE"
    fi
    if [[ ! -r "$SOURCE_DIR" || ! -x "$SOURCE_DIR" ]]; then
        ui_err "No permission to read source directory: $SOURCE_DIR"
        log_msg ERROR "Backup failed: permission denied reading $SOURCE_DIR"
        return "$EX_PERM"
    fi
    SOURCE_REAL=$(realpath -e -- "$SOURCE_DIR") || return "$EX_NOTFOUND"
    if [[ "$SOURCE_REAL" == "/" ]]; then
        ui_err "Refusing to back up the filesystem root (/). Choose a specific directory."
        return "$EX_USAGE"
    fi
    has_unsafe_chars "$SOURCE_REAL" && { ui_err "Resolved source path contains an unsupported character."; return "$EX_USAGE"; }

    # Destination must be writable, and must not live INSIDE the source,
    # otherwise every backup would try to back up itself.
    if ! mkdir -p -- "$BACKUP_DIR" "$CHECKSUM_DIR" 2>/dev/null || [[ ! -w "$BACKUP_DIR" || ! -w "$CHECKSUM_DIR" ]]; then
        ui_err "Backup or checksum directory is not writable: $BACKUP_DIR / $CHECKSUM_DIR"
        log_msg ERROR "Backup failed: backup/checksum directory not writable"
        return "$EX_PERM"
    fi
    if path_is_inside "$BACKUP_DIR" "$SOURCE_REAL" || path_is_inside "$CHECKSUM_DIR" "$SOURCE_REAL"; then
        ui_err "BACKUP_DIR / CHECKSUM_DIR is inside SOURCE_DIR. Move one of them (a backup must not contain itself)."
        log_msg ERROR "Backup refused: backup directory inside source directory"
        return "$EX_USAGE"
    fi

    # Disk space: worst case = size of the source (compression/hard links only help).
    need_kb=$(du -sk -- "$SOURCE_REAL" 2>/dev/null | awk '{ print $1 }')
    have_kb=$(free_kb "$BACKUP_DIR")
    if [[ "$need_kb" =~ ^[0-9]+$ && "$have_kb" =~ ^[0-9]+$ ]] && ((have_kb < need_kb)); then
        ui_err "Not enough free disk space in $BACKUP_DIR (need about ${need_kb} KiB, have ${have_kb} KiB)."
        log_msg ERROR "Backup failed: insufficient disk space (need ${need_kb} KiB, have ${have_kb} KiB)"
        return "$EX_ERR"
    fi
    return 0
}

# backup_unique_name PREFIX TIMESTAMP SUFFIX : never reuse an existing name
backup_unique_name() {
    local prefix="$1" ts="$2" suffix="$3" cand n=1
    cand="${prefix}_${ts}${suffix}"
    while [[ -e "$BACKUP_DIR/$cand" || -e "$CHECKSUM_DIR/$cand.sha256" ]]; do
        n=$((n + 1))
        cand="${prefix}_${ts}_${n}${suffix}"
    done
    printf '%s' "$cand"
}

# ----------------------------------------------------------------------------
#  FULL BACKUP
# ----------------------------------------------------------------------------
backup_full() {
    local rc
    av_lock || return $?
    _backup_full
    rc=$?
    av_unlock
    return "$rc"
}

_backup_full() {
    local ts epoch name ext final tmp errf idxf src_parent src_base id size created start rcs tar_rc=0 gz_rc=0 total=0 nfiles=0
    ui_title "BACKUP ENGINE" "Creating a full backup (tar + gzip)"
    ui_kv "Source"      "$(ui_tilde "$SOURCE_DIR")"
    ui_kv "Destination" "$(ui_tilde "$BACKUP_DIR")"
    ui_kv "Compression" "${COMPRESSION^^}"
    echo
    ui_step "[1/5] Validating source and destination"
    backup_preflight || return $?
    cat_init

    start=$SECONDS
    ts=$(date '+%Y-%m-%d_%H-%M-%S')
    epoch=$(date +%s)
    created=$(date '+%Y-%m-%d %H:%M:%S')
    if [[ "$COMPRESSION" == gzip ]]; then ext=".tar.gz"; else ext=".tar"; fi
    name=$(backup_unique_name backup "$ts" "$ext")
    final="$BACKUP_DIR/$name"
    src_parent="${SOURCE_REAL%/*}"; [[ -n "$src_parent" ]] || src_parent="/"
    src_base="${SOURCE_REAL##*/}"

    log_msg BACKUP "Full backup started: source=$SOURCE_REAL file=$name"
    ui_step "[2/5] Creating archive (tar + $COMPRESSION)"

    # Safe temp handling: write to a hidden temp file in the SAME directory
    # (same filesystem => mv is an atomic rename) and only rename when complete.
    tmp=$(mktemp "$BACKUP_DIR/.tmp_${name}.XXXXXX") || { ui_err "Cannot create temporary file in $BACKUP_DIR"; return "$EX_PERM"; }
    errf=$(mktemp) || return "$EX_ERR"
    idxf=$(mktemp) || return "$EX_ERR"
    register_tmp "$tmp"; register_tmp "$errf"; register_tmp "$idxf"

    # "-v --index-file" makes tar list every archived file into $idxf (not to the
    # terminal): that list is the REAL source of the progress bar and file count.
    if ui_progress_enabled; then
        total=$(find "$SOURCE_REAL" ! -type d 2> /dev/null | wc -l)
        ui_progress_start lines "$idxf" "$total" files
    fi
    if [[ "$COMPRESSION" == gzip ]]; then
        tar -cvf - --index-file="$idxf" -C "$src_parent" -- "$src_base" 2> "$errf" | gzip "-$COMPRESSION_LEVEL" > "$tmp"
        rcs=("${PIPESTATUS[@]}")
        tar_rc=${rcs[0]}; gz_rc=${rcs[1]}
    else
        tar -cvf "$tmp" --index-file="$idxf" -C "$src_parent" -- "$src_base" 2> "$errf"
        tar_rc=$?
    fi
    nfiles=$(awk '!/\/$/ { n++ } END { print n + 0 }' "$idxf")

    # tar exit 1 = "some files changed while being read": archive is usable (warn).
    # tar exit >= 2, or any gzip error = real failure.
    if ((tar_rc >= 2 || gz_rc != 0)); then
        ui_progress_stop
        ui_err "Archive creation failed (tar exit $tar_rc, gzip exit $gz_rc)."
        head -n 5 "$errf" >&2
        log_msg ERROR "Full backup failed: tar=$tar_rc gzip=$gz_rc $(head -n 1 "$errf")"
        return "$EX_ERR"
    fi
    ui_progress_stop complete
    if ((tar_rc == 1)); then
        ui_warn "Some files changed while they were being archived."
        log_msg WARN "Files changed during archiving: $name"
    fi

    ui_step "[3/5] Testing the new archive"
    if ! tar -tf "$tmp" > /dev/null 2>&1; then
        ui_err "The new archive failed its read-back test; it was discarded."
        log_msg ERROR "Full backup failed: archive read-back test failed ($name)"
        return "$EX_INTEGRITY"
    fi
    mv -- "$tmp" "$final" || { ui_err "Cannot move archive into place."; return "$EX_ERR"; }

    ui_step "[4/5] Generating SHA-256 checksum"
    if ! checksum_create_archive "$name"; then
        rm -f -- "$final"
        ui_err "Checksum creation failed; the archive was removed (not registered)."
        log_msg ERROR "Full backup failed: checksum creation failed ($name)"
        return "$EX_ERR"
    fi

    ui_step "[5/5] Updating backup catalogue"
    size=$(stat -c %s -- "$final")
    id=$(cat_next_id)
    cat_add "$id" FULL "$name" "$epoch" "$created" "$size" "$size" "-" "$SOURCE_REAL"
    ledger_record CREATE "$id"
    BACKUP_LAST_ID="$id"

    ui_done "BACKUP COMPLETED"
    ui_kv "Backup ID"        "$id"
    ui_kv "File"             "$name"
    ui_kv "Files processed"  "$nfiles"
    ui_kv "Archive size"     "$(human_size "$size")"
    ui_kv "Checksum"         "SHA-256  ${name}.sha256"
    ui_kv "Duration"         "$((SECONDS - start))s"
    log_msg SUCCESS "Backup created: ID=$id file=$name size=${size}B"
    return 0
}

# ----------------------------------------------------------------------------
#  INCREMENTAL BACKUP (rsync hard-link snapshots)
# ----------------------------------------------------------------------------

# backup_find_parent : print ID of the newest usable snapshot of THIS source
backup_find_parent() {
    local id name
    while IFS= read -r id; do
        [[ "$(cat_field "$id" 2)" == INCR ]] || continue
        [[ "$(cat_field "$id" 9)" == "$SOURCE_REAL" ]] || continue
        [[ "$(cat_field "$id" 10)" != FAILED ]] || continue
        name=$(cat_field "$id" 3)
        valid_backup_name "$name" || continue
        [[ -d "$BACKUP_DIR/$name" ]] || continue
        printf '%s' "$id"
        return 0
    done < <(cat_ids | sort -rn)
    return 1
}

# backup_snapshot_stats PARENT_DIR NEW_DIR : fills STAT_* counters and arrays
STAT_NEW=0 STAT_MOD=0 STAT_DEL=0 STAT_SAME=0
STAT_LINES=()
backup_snapshot_stats() {
    local parent_dir="$1" new_dir="$2" f
    STAT_NEW=0 STAT_MOD=0 STAT_DEL=0 STAT_SAME=0
    STAT_LINES=()
    while IFS= read -r -d '' f; do
        if [[ -n "$parent_dir" && -e "$parent_dir/$f" ]]; then
            if [[ "$parent_dir/$f" -ef "$new_dir/$f" ]]; then        # same inode = hard link
                STAT_SAME=$((STAT_SAME + 1))
            else
                STAT_MOD=$((STAT_MOD + 1)); STAT_LINES+=("  ~ modified  ${f#./}")
            fi
        else
            STAT_NEW=$((STAT_NEW + 1)); STAT_LINES+=("  + new       ${f#./}")
        fi
    done < <(cd -- "$new_dir" && find . -type f -print0 | LC_ALL=C sort -z)
    if [[ -n "$parent_dir" ]]; then
        while IFS= read -r -d '' f; do
            if [[ ! -e "$new_dir/$f" ]]; then
                STAT_DEL=$((STAT_DEL + 1)); STAT_LINES+=("  - deleted   ${f#./}")
            fi
        done < <(cd -- "$parent_dir" && find . -type f -print0 | LC_ALL=C sort -z)
    fi
}

backup_incremental() {
    local rc
    av_lock || return $?
    _backup_incremental
    rc=$?
    av_unlock
    return "$rc"
}

_backup_incremental() {
    local ts epoch created name final tmp errf progf="" parent_id="" parent_dir="" id size delta start rsync_rc shown=0 line nfiles
    local -a rs_extra=()
    ui_title "BACKUP ENGINE" "Creating an incremental backup (rsync snapshot)"
    ui_kv "Source"      "$(ui_tilde "$SOURCE_DIR")"
    ui_kv "Destination" "$(ui_tilde "$BACKUP_DIR")"
    ui_kv "Method"      "rsync hard-link snapshot"
    echo
    ui_step "[1/6] Validating source and destination"
    backup_preflight || return $?
    cat_init

    start=$SECONDS
    ts=$(date '+%Y-%m-%d_%H-%M-%S')
    epoch=$(date +%s)
    created=$(date '+%Y-%m-%d %H:%M:%S')
    name=$(backup_unique_name incr "$ts" "")
    final="$BACKUP_DIR/$name"

    ui_step "[2/6] Looking for the previous snapshot"
    if parent_id=$(backup_find_parent); then
        parent_dir="$BACKUP_DIR/$(cat_field "$parent_id" 3)"
        ui_info "Previous snapshot: #$parent_id - only changes will be stored."
    else
        parent_id=""
        ui_info "No usable previous snapshot: this run creates the FULL BASELINE of a new chain."
    fi
    log_msg BACKUP "Incremental backup started: source=$SOURCE_REAL name=$name parent=${parent_id:-none}"

    tmp=$(mktemp -d "$BACKUP_DIR/.tmp_${name}.XXXXXX") || { ui_err "Cannot create temporary directory in $BACKUP_DIR"; return "$EX_PERM"; }
    errf=$(mktemp) || return "$EX_ERR"
    register_tmp "$tmp"; register_tmp "$errf"

    ui_step "[3/6] Running rsync"
    # -a archive (recursive, permissions, times, symlinks, owner/group where allowed)
    # --link-dest : hard-link unchanged files to the previous snapshot
    # Output goes to a TEMP dir; it only becomes a snapshot after a successful rename.
    # On a terminal only, "--info=progress2 --no-inc-recursive" make rsync report real
    # progress; they do not change WHAT is copied.  Without a terminal (cron) the
    # command line is exactly the plain one.
    if ui_progress_enabled; then
        progf=$(mktemp) && register_tmp "$progf" && rs_extra=(--info=progress2 --no-inc-recursive)
        ui_progress_start rsync "$progf" 0 items
    fi
    if [[ -n "$parent_dir" ]]; then
        rsync -a "${rs_extra[@]}" --link-dest="$parent_dir" -- "$SOURCE_REAL/" "$tmp/" > "${progf:-/dev/null}" 2> "$errf"
    else
        rsync -a "${rs_extra[@]}" -- "$SOURCE_REAL/" "$tmp/" > "${progf:-/dev/null}" 2> "$errf"
    fi
    rsync_rc=$?
    if ((rsync_rc == 0 || rsync_rc == 24)); then ui_progress_stop complete; else ui_progress_stop; fi
    if ((rsync_rc == 24)); then            # 24 = files vanished while copying
        ui_warn "Some files vanished during the copy."
        log_msg WARN "rsync: files vanished during incremental backup ($name)"
    elif ((rsync_rc != 0)); then
        ui_err "rsync failed with exit code $rsync_rc; nothing was registered."
        head -n 5 "$errf" >&2
        log_msg ERROR "Incremental backup failed: rsync exit $rsync_rc $(head -n 1 "$errf")"
        return "$EX_ERR"
    fi

    ui_step "[4/6] Comparing with the previous snapshot"
    backup_snapshot_stats "$parent_dir" "$tmp"
    nfiles=$((STAT_NEW + STAT_MOD + STAT_SAME))
    delta=$(find "$tmp" -type f -links 1 -printf '%s\n' 2> /dev/null | awk '{ s += $1 } END { print s + 0 }')
    size=$(du -sb -- "$tmp" 2> /dev/null | awk '{ print $1 }')

    ui_step "[5/6] Generating SHA-256 manifest"
    if ! checksum_create_snapshot "$name" "$tmp"; then
        ui_err "Manifest creation failed; the snapshot was discarded."
        log_msg ERROR "Incremental backup failed: manifest creation failed ($name)"
        return "$EX_ERR"
    fi
    if ! mv -- "$tmp" "$final"; then
        rm -f -- "$(checksum_file_for "$name")"
        ui_err "Cannot move snapshot into place."
        return "$EX_ERR"
    fi

    ui_step "[6/6] Updating backup catalogue"
    id=$(cat_next_id)
    cat_add "$id" INCR "$name" "$epoch" "$created" "${size:-0}" "${delta:-0}" "${parent_id:--}" "$SOURCE_REAL"
    ledger_record CREATE "$id"
    BACKUP_LAST_ID="$id"

    if ((${#STAT_LINES[@]} > 0)); then
        echo
        for line in "${STAT_LINES[@]}"; do
            ((shown++ >= 12)) && { ui_note "  ... and $((${#STAT_LINES[@]} - 12)) more change(s)"; break; }
            ui_changeline "$line"
        done
    fi

    ui_done "BACKUP COMPLETED"
    ui_kv "Backup ID"       "$id   ($([[ -n "$parent_id" ]] && echo "after #$parent_id" || echo baseline))"
    ui_kv "Snapshot"        "$name"
    ui_kv "Files processed" "$nfiles"
    ui_kv "Snapshot size"   "$(human_size "${size:-0}")   (new data stored: $(human_size "${delta:-0}"))"
    ui_kv "Changes"         "$STAT_NEW new, $STAT_MOD modified, $STAT_DEL deleted, $STAT_SAME unchanged"
    ui_kv "Duration"        "$((SECONDS - start))s"
    log_msg SUCCESS "Backup created: ID=$id snapshot=$name parent=${parent_id:-none} new=$STAT_NEW modified=$STAT_MOD deleted=$STAT_DEL unchanged=$STAT_SAME newdata=${delta}B"
    return 0
}

# ----------------------------------------------------------------------------
#  DRY RUN  (--dry-run): the same checks and the real change detection, no writes
# ----------------------------------------------------------------------------
# backup_dry_run full|incremental
backup_dry_run() {
    local kind="$1" nfiles bytes name ext parent_id="" parent_dir="" out line shown=0 new=0 mod=0 del=0 have_kb
    local -a lines=()
    ui_title "BACKUP ENGINE" "DRY RUN - preview of a $kind backup"
    ui_kv "Source"      "$(ui_tilde "$SOURCE_DIR")"
    ui_kv "Destination" "$(ui_tilde "$BACKUP_DIR")"
    ui_info "DRY RUN: nothing will be created, changed or deleted."
    echo
    ui_step "[1/3] Validating source and destination"
    backup_preflight || return $?
    cat_init

    ui_step "[2/3] Scanning the source"
    nfiles=$(find "$SOURCE_REAL" ! -type d 2> /dev/null | wc -l)
    bytes=$(find "$SOURCE_REAL" -type f -printf '%s\n' 2> /dev/null | awk '{ s += $1 } END { print s + 0 }')
    have_kb=$(free_kb "$BACKUP_DIR")

    ui_step "[3/3] Comparing with the existing backups"
    if [[ "$kind" == full ]]; then
        if [[ "$COMPRESSION" == gzip ]]; then ext=".tar.gz"; else ext=".tar"; fi
        name=$(backup_unique_name backup "$(date '+%Y-%m-%d_%H-%M-%S')" "$ext")
        ui_done "DRY RUN - NOTHING WAS CREATED"
        ui_kv "Would create"     "$name"
        ui_kv "Files to archive" "$nfiles"
        ui_kv "Source size"      "$(human_size "$bytes")   (archive will be smaller with ${COMPRESSION})"
        ui_kv "Free space"       "$( [[ "$have_kb" =~ ^[0-9]+$ ]] && human_size $((have_kb * 1024)) || echo unknown)"
        return 0
    fi

    name=$(backup_unique_name incr "$(date '+%Y-%m-%d_%H-%M-%S')" "")
    if parent_id=$(backup_find_parent); then
        parent_dir="$BACKUP_DIR/$(cat_field "$parent_id" 3)"
        ui_info "Previous snapshot: #$parent_id - only changes would be stored."
        # rsync -n lists exactly what a real run would copy (new / changed) or drop (deleted)
        out=$(rsync -an --delete --itemize-changes -- "$SOURCE_REAL/" "$parent_dir/" 2> /dev/null)
        while IFS= read -r line; do
            case "$line" in
                '>f+++++++++ '*) new=$((new + 1)); lines+=("  + new       ${line#* }") ;;
                '>f'*) mod=$((mod + 1)); lines+=("  ~ modified  ${line#* }") ;;
                '*deleting'*) [[ "$line" == *'/' ]] || { del=$((del + 1)); lines+=("  - deleted   ${line#*deleting   }"); } ;;
            esac
        done <<< "$out"
    else
        ui_info "No usable previous snapshot: this would be the FULL BASELINE of a new chain."
        new=$nfiles
    fi
    echo
    for line in "${lines[@]}"; do
        ((shown++ >= 12)) && { ui_note "  ... and $((${#lines[@]} - 12)) more change(s)"; break; }
        ui_changeline "$line"
    done
    ui_done "DRY RUN - NOTHING WAS CREATED"
    ui_kv "Would create" "$name"
    ui_kv "Changes"      "$new new, $mod modified, $del deleted"
    ui_kv "Source size"  "$(human_size "$bytes")   ($nfiles files)"
    return 0
}
