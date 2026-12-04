#!/usr/bin/env bash
# =============================================================================
#  modules/catalogue.sh - backup catalogue (metadata database) + listing
# =============================================================================
#  Stores  : $CATALOGUE_FILE  (backups/catalogue.db), a pipe-delimited text file
#            and  $BACKUP_DIR/.seq  (last issued backup ID)
#  Used by : backup, verify, restore, cleanup (and the Backup Listing, MODULE 6)
#  Needs   : utils.sh, logger.sh
#
#  One line per SUCCESSFUL backup (failed backups are never written here):
#    1  ID           sequential number, never re-used
#    2  TYPE         FULL (tar archive) | INCR (rsync hard-link snapshot)
#    3  NAME         archive file name, or snapshot directory name
#    4  EPOCH        creation time, seconds since 1970 (used for retention)
#    5  CREATED      human readable creation time
#    6  SIZE         archive size / logical size of the snapshot (bytes)
#    7  DELTA        bytes of NEW data this backup wrote to disk
#    8  PARENT       ID of the previous snapshot in the chain, or "-"
#    9  SOURCE       absolute path that was backed up
#    10 VERIFY       NOT_VERIFIED | VERIFIED | FAILED
#    11 VERIFIED_AT  time of the last verification, or "-"
# =============================================================================

# shellcheck disable=SC2034  # SELECTED_ID is read by restore.sh
CAT_HEADER='# AutoVault catalogue v1 | ID|TYPE|NAME|EPOCH|CREATED|SIZE|DELTA|PARENT|SOURCE|VERIFY|VERIFIED_AT'

# Accepted backup names - used before ANY path is built from catalogue data,
# so a tampered catalogue can never make AutoVault touch an arbitrary file.
BACKUP_NAME_RE='^(backup_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(_[0-9]+)?\.tar(\.gz)?|incr_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(_[0-9]+)?)$'

valid_backup_name() { [[ "$1" =~ $BACKUP_NAME_RE ]]; }

cat_init() {
    [[ -f "$CATALOGUE_FILE" ]] || printf '%s\n' "$CAT_HEADER" > "$CATALOGUE_FILE"
}

# cat_next_id : print the next unused ID and remember it
cat_next_id() {
    local seq_file="$BACKUP_DIR/.seq" n=0 max
    [[ -f "$seq_file" ]] && read -r n < "$seq_file"
    [[ "$n" =~ ^[0-9]+$ ]] || n=0
    max=$(awk -F'|' '!/^#/ && ($1 + 0) > m { m = $1 + 0 } END { print m + 0 }' "$CATALOGUE_FILE")
    ((max > n)) && n=$max
    n=$((n + 1))
    printf '%s\n' "$n" > "$seq_file"
    printf '%s' "$n"
}

# cat_add ID TYPE NAME EPOCH CREATED SIZE DELTA PARENT SOURCE
cat_add() {
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|NOT_VERIFIED|-\n' "$@" >> "$CATALOGUE_FILE"
}

# cat_field ID FIELD_NUMBER
cat_field() {
    awk -F'|' -v id="$1" -v n="$2" '!/^#/ && $1 == id { print $n; exit }' "$CATALOGUE_FILE"
}

cat_exists() { [[ -n "$(cat_field "$1" 1)" ]]; }

# cat_ids : all IDs, oldest first
cat_ids() { awk -F'|' '!/^#/ && NF >= 11 { print $1 }' "$CATALOGUE_FILE"; }

cat_count() { cat_ids | wc -l; }

# cat_update_field ID FIELD VALUE : rewrite one field atomically (temp + mv)
cat_update_field() {
    local tmp="$CATALOGUE_FILE.tmp.$$"
    register_tmp "$tmp"
    awk -F'|' -v OFS='|' -v id="$1" -v n="$2" -v v="$3" \
        '!/^#/ && $1 == id { $n = v } { print }' "$CATALOGUE_FILE" > "$tmp" &&
        mv -- "$tmp" "$CATALOGUE_FILE"
}

cat_remove() {
    local tmp="$CATALOGUE_FILE.tmp.$$"
    register_tmp "$tmp"
    awk -F'|' -v id="$1" '!/^#/ && $1 == id { next } { print }' "$CATALOGUE_FILE" > "$tmp" &&
        mv -- "$tmp" "$CATALOGUE_FILE"
}

# cat_children ID : IDs whose parent is ID
cat_children() {
    awk -F'|' -v id="$1" '!/^#/ && $8 == id { print $1 }' "$CATALOGUE_FILE"
}

# cat_chain ID : print the chain baseline -> ... -> ID (one ID per line)
cat_chain() {
    local cur="$1" guard=0 chain=()
    while [[ -n "$cur" && "$cur" != "-" ]] && ((guard++ < 10000)); do
        chain=("$cur" "${chain[@]}")
        cur=$(cat_field "$cur" 8)
    done
    printf '%s\n' "${chain[@]}"
}

# cat_latest [TYPE] : newest ID (optionally only FULL or INCR)
cat_latest() {
    awk -F'|' -v t="${1:-}" '!/^#/ && NF >= 11 && (t == "" || $2 == t) { last = $1 } END { print last }' "$CATALOGUE_FILE"
}

# cat_resolve_id INPUT : "7", "007", "latest", "latest-full", "latest-incr" -> ID
cat_resolve_id() {
    local in="$1" id=""
    case "$in" in
        latest) id=$(cat_latest) ;;
        latest-full) id=$(cat_latest FULL) ;;
        latest-incr) id=$(cat_latest INCR) ;;
        *[!0-9]* | "") return 1 ;;
        *) id=$((10#$in)) ;;
    esac
    [[ -n "$id" ]] && cat_exists "$id" || return 1
    printf '%s' "$id"
}

# cat_find_by_date "YYYY-MM-DD[ HH:MM]" : newest backup created at or before that
# moment (a date alone means the END of that day).  Prints the ID.
# Returns 2 for a malformed date, 1 when no backup is that old.
cat_find_by_date() {
    local in="$1" target id epoch best="" best_epoch=-1
    [[ "$in" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}([[:space:]][0-9]{2}:[0-9]{2})?$ ]] || return 2
    [[ "$in" == *:* ]] || in="$in 23:59:59"
    target=$(date -d "$in" +%s 2> /dev/null) || return 2
    while IFS='|' read -r id _ _ epoch _; do
        if ((epoch <= target && epoch >= best_epoch)); then best=$id; best_epoch=$epoch; fi
    done < <(awk -F'|' '!/^#/ && NF >= 11' "$CATALOGUE_FILE")
    [[ -n "$best" ]] || return 1
    printf '%s' "$best"
}

# cat_path ID : full path of the archive / snapshot (empty if name is unsafe)
cat_path() {
    local name
    name=$(cat_field "$1" 3)
    valid_backup_name "$name" || return 1
    printf '%s/%s' "$BACKUP_DIR" "$name"
}

# type_label ID : text shown in the listing
type_label() {
    local type parent
    type=$(cat_field "$1" 2)
    parent=$(cat_field "$1" 8)
    if [[ "$type" == FULL ]]; then
        printf 'Full'
    elif [[ "$parent" == "-" ]]; then
        printf 'Incr (baseline)'
    else
        printf 'Incr (after #%s)' "$parent"
    fi
}

# list_backups : the Backup Listing table (menu option 3)
# list_backups [noheader] : the Backup Listing table (menu option 3)
#   ID  TYPE  CREATED  SIZE  STATUS      + the backup name on a second, grey line
list_backups() {
    local id name type path size delta ver created size_txt status color total=0 present=0 wide=1 used
    [[ "${1:-}" == noheader ]] || ui_title "AVAILABLE BACKUPS" "Catalogue of all backups with type, size and integrity status"
    ui_measure
    if [[ -z "$(cat_ids)" ]]; then
        ui_info "No backups found yet. Create one with option 1 or 2."
        return 0
    fi
    ((UI_W < 72)) && wide=0
    echo
    if ((wide)); then
        printf '  %s%-3s %-17s %-16s %-18s %s%s\n' "$C_MUTED" ID TYPE CREATED SIZE STATUS "$C_RESET"
    else
        printf '  %s%-3s %-17s %s%s\n' "$C_MUTED" ID TYPE STATUS "$C_RESET"
    fi
    ui_rule
    while IFS= read -r id; do
        type=$(cat_field "$id" 2)
        name=$(cat_field "$id" 3)
        created=$(cat_field "$id" 5)
        size=$(cat_field "$id" 6)
        delta=$(cat_field "$id" 7)
        ver=$(cat_field "$id" 10)
        total=$((total + 1))
        path="$BACKUP_DIR/$name"
        if valid_backup_name "$name" && [[ -e "$path" ]]; then
            present=$((present + 1))
            status="${ver//_/ }"
            case "$ver" in VERIFIED) color=$C_OK ;; FAILED) color=$C_ERR ;; *) color=$C_MUTED ;; esac
        else
            status="MISSING ON DISK"
            color=$C_ERR
        fi
        if [[ "$type" == FULL ]]; then
            size_txt=$(human_size "$size")
        else
            size_txt="$(human_size "$size") (+$(human_size "$delta"))"
        fi
        if ((wide)); then
            printf '  %s%-3s%s %-17s %-16s %-18s %s%s%s\n' "$C_HEAD" "$id" "$C_RESET" "$(type_label "$id")" "${created:0:16}" "$size_txt" "$color" "$status" "$C_RESET"
            printf '  %s    %s%s\n' "$C_DESC" "$name" "$C_RESET"
        else
            printf '  %s%-3s%s %-17s %s%s%s\n' "$C_HEAD" "$id" "$C_RESET" "$(type_label "$id")" "$color" "$status" "$C_RESET"
            printf '  %s    %s  %s  %s%s\n' "$C_DESC" "$(ui_clip "$name" 30)" "$G_DOT" "$size_txt" "$C_RESET"
        fi
    done < <(cat_ids)
    ui_rule
    used=$(du -sk -- "$BACKUP_DIR" 2> /dev/null | awk '{ print $1 }')
    printf '  %s%d %s catalogued %s %d present on disk %s %s KiB used%s\n' "$C_MUTED" "$total" "$( ((total == 1)) && echo backup || echo backups)" "$G_DOT" "$present" "$G_DOT" "${used:-0}" "$C_RESET"
    ((wide)) && ui_note "Incremental sizes show the full snapshot and, in brackets, the new data it stored."
    return 0
}

# select_backup "prompt" : list backups, ask for an ID.  Sets SELECTED_ID.
#   returns 1 if the user cancels (q / empty / end of input)
SELECTED_ID=""
select_backup() {
    local input
    SELECTED_ID=""
    list_backups noheader
    [[ -n "$(cat_ids)" ]] || return 1
    if [[ "${2:-}" == date ]]; then
        read -r -p "$(ui_ps "$1 (ID, 'latest', 'date', or 'q' to cancel)")" input || return 1
    else
        read -r -p "$(ui_ps "$1 (ID, 'latest', or 'q' to cancel)")" input || return 1
    fi
    echo
    [[ -z "$input" || "$input" == q || "$input" == Q ]] && return 1
    if [[ "${2:-}" == date && "$input" == date ]]; then
        read -r -p "$(ui_ps "Restore the state as of (YYYY-MM-DD or YYYY-MM-DD HH:MM)")" input || return 1
        echo
        local drc=0
        SELECTED_ID=$(cat_find_by_date "$input") || drc=$?
        if ((drc == 2)); then ui_err "Not a valid date: '$input' (use YYYY-MM-DD or YYYY-MM-DD HH:MM)."; SELECTED_ID=""; return 1; fi
        if ((drc == 1)); then ui_err "No backup exists at or before $input."; SELECTED_ID=""; return 1; fi
        ui_info "Nearest backup at or before $input: #$SELECTED_ID"
        return 0
    fi
    if SELECTED_ID=$(cat_resolve_id "$input"); then
        return 0
    fi
    ui_err "Invalid or unknown backup ID: '$input'"
    SELECTED_ID=""
    return 1
}
