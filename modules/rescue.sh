#!/usr/bin/env bash
# =============================================================================
#  modules/rescue.sh - rescue kit: recover your data even if Linux (and
#                      AutoVault itself) is gone
# =============================================================================
#  Writes  : $BACKUP_DIR/RESCUE/recover.sh          standalone restore script
#            $BACKUP_DIR/RESCUE/README_RECOVERY.txt  step-by-step instructions
#            $BACKUP_DIR/RESCUE/BACKUP_INDEX.txt     human-readable list of backups
#  Used by : autovault.sh (after backups, --rescue-kit, --find-backups, menu 9),
#            cleanup.sh (index refresh)
#  Needs   : utils.sh logger.sh catalogue.sh
#
#  The kit lives INSIDE the backup folder, so it travels with the backups (also
#  to the remote copy).  recover.sh needs only bash, tar, sha256sum and cp; it
#  reads catalogue.db and the checksum files directly and does not need AutoVault.
#  It is refreshed after every backup and after every cleanup.
# =============================================================================

# rescue_find_backups : look for AutoVault backup folders on mounted drives and
# list partitions that are not mounted yet.  (Same logic as recover.sh "find".)
rescue_find_backups() {
    local m found=0 d fs
    ui_title "FIND BACKUPS" "Look for AutoVault backups on every drive connected to this computer"
    ui_step "[1/2] Searching mounted drives"
    while read -r _ m fs _; do
        case "$fs" in proc | sysfs | devtmpfs | devpts | tmpfs | cgroup* | securityfs | pstore | bpf | tracefs | debugfs | mqueue | hugetlbfs | configfs | fusectl | autofs | overlay | squashfs | ramfs | binfmt_misc | nsfs) continue ;; esac
        m=$(printf '%b' "$m")
        while IFS= read -r d; do
            [[ -n "$d" ]] || continue
            found=$((found + 1))
            ui_ok "AutoVault backups: ${d%/catalogue.db}   ($(grep -vc '^#' "$d" 2> /dev/null || echo 0) backups)"
        done < <(find "$m" -maxdepth 4 -name catalogue.db -type f 2> /dev/null | while read -r c; do grep -q '^# AutoVault catalogue' "$c" 2> /dev/null && echo "$c"; done)
    done < /proc/mounts
    ((found > 0)) || ui_info "No AutoVault backups found on the mounted drives."
    ui_step "[2/2] Drives that are connected but not mounted"
    if command -v lsblk > /dev/null 2>&1; then
        lsblk -rno NAME,FSTYPE,LABEL,SIZE,MOUNTPOINT 2> /dev/null | awk -F'[ ]' '$2 != "" && $5 == "" && $2 !~ /swap|crypto|LVM/ { printf "  /dev/%s  %s  %s  %s\n", $1, $2, ($3 == "" ? "-" : $3), $4 }' | head -n 12 \
            | while IFS= read -r d; do ui_note "$d"; done
        ui_note "  To look inside one:  sudo mkdir -p /mnt/vault && sudo mount -o ro /dev/DEVICE /mnt/vault   then run this search again."
    else
        ui_info "lsblk is not installed; mount your drive by hand and search again."
    fi
    return 0
}

# rescue_refresh : (re)write the whole kit.  Never fails a backup: problems only warn.
rescue_refresh() {
    local dir="$BACKUP_DIR/RESCUE" tmp
    [[ "${RESCUE_KIT:-yes}" == yes ]] || return 0
    ((${DRY_RUN:-0} == 1)) && return 0
    mkdir -p -- "$dir" 2> /dev/null || { log_msg WARN "Rescue kit: cannot create $dir"; return 0; }
    tmp=$(mktemp "$dir/.tmp_XXXXXX") || return 0
    if ! { rescue_script > "$tmp" && chmod u+x -- "$tmp" && mv -f -- "$tmp" "$dir/recover.sh"; }; then
        rm -f -- "$tmp"; log_msg WARN "Rescue kit: could not write recover.sh"; return 0
    fi
    tmp=$(mktemp "$dir/.tmp_XXXXXX") || return 0
    if ! { rescue_index > "$tmp" && mv -f -- "$tmp" "$dir/BACKUP_INDEX.txt"; }; then rm -f -- "$tmp"; fi
    tmp=$(mktemp "$dir/.tmp_XXXXXX") || return 0
    if ! { rescue_readme > "$tmp" && mv -f -- "$tmp" "$dir/README_RECOVERY.txt"; }; then rm -f -- "$tmp"; fi
    return 0
}

# rescue_index : plain-text table of every backup with its SHA-256
rescue_index() {
    local id name type created size sum
    printf 'AutoVault backup index - written %s on %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$(hostname 2> /dev/null || echo unknown)"
    printf 'Original source folder: %s\n\n' "${SOURCE_DIR:-unknown}"
    printf '%-4s %-5s %-19s %12s  %s\n' ID TYPE CREATED BYTES "NAME / SHA-256"
    for id in $(cat_ids); do
        name=$(cat_field "$id" 3); type=$(cat_field "$id" 2); created=$(cat_field "$id" 5); size=$(cat_field "$id" 6)
        sum=$(ledger_artifact_hash "$id")
        printf '%-4s %-5s %-19s %12s  %s\n' "$id" "$type" "$created" "$size" "$name"
        printf '%-4s %-5s %-19s %12s  %s\n' "" "" "" "" "sha256 $sum"
    done
}

# rescue_readme : instructions for a human, written for the worst day
rescue_readme() {
    cat << EOT
AUTOVAULT RESCUE KIT
====================
Written: $(date '+%Y-%m-%d %H:%M:%S') on $(hostname 2> /dev/null || echo unknown)   (AutoVault ${AUTOVAULT_VERSION:-})
Original source folder: ${SOURCE_DIR:-unknown}

If you are reading this, your computer or your Linux installation may be gone,
but THESE BACKUPS ARE STILL HERE.  You do not need AutoVault to get your files back.

WHAT IS IN THIS FOLDER'S PARENT
  backup_*.tar.gz   a FULL backup: one compressed archive of the whole source folder
  incr_*            an INCREMENTAL snapshot: a normal folder containing a complete copy
  catalogue.db      the list of backups (plain text)
  ../checksums/     one .sha256 file per backup (used to prove nothing is damaged)
  BACKUP_INDEX.txt  (next to this file) every backup with its date, size and SHA-256

STEP BY STEP (from any Linux, e.g. a Kali / Ubuntu live USB)
  1. Plug in / open the drive that holds this folder and note where it is mounted.
  2. Open a terminal in the RESCUE folder (the one that contains this file):
        cd /path/to/backups/RESCUE
  3. See what you have:        ./recover.sh list
  4. Check nothing is damaged: ./recover.sh verify all
  5. Restore the newest one:   ./recover.sh restore latest ~/recovered
     or one file only:         ./recover.sh restore 3 ~/recovered docs/report.txt
  6. Lost the drive location?  ./recover.sh find        (searches every connected drive)

WITHOUT THE SCRIPT (only tar and sha256sum are needed)
  sha256sum backup_YYYY-MM-DD_HH-MM-SS.tar.gz         # must equal the first field of ../checksums/<name>.sha256
  mkdir ~/recovered && tar -xpf backup_YYYY-MM-DD_HH-MM-SS.tar.gz -C ~/recovered
  cp -a incr_YYYY-MM-DD_HH-MM-SS/. ~/recovered/       # for an incremental snapshot

ON WINDOWS
  A full backup (.tar.gz) opens with 7-Zip (https://7-zip.org): right-click > Extract.
  Incremental snapshots are ordinary folders, but Windows may not show Linux-only
  attributes; use the full backups or a Linux live USB if file permissions matter.

NOTHING HERE OVERWRITES YOUR FILES: restores always go into a NEW folder.
EOT
}

# rescue_script : the standalone restore script (printed verbatim)
rescue_script() {
    cat << 'EOS'
#!/usr/bin/env bash
# =============================================================================
#  AutoVault rescue script - restores backups WITHOUT AutoVault.
#  Needs only: bash, tar, sha256sum, cp, awk.   Usage:  ./recover.sh help
#  It reads catalogue.db and the checksum files directly and never modifies them.
# =============================================================================
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUPS="${AV_BACKUPS:-}"
CHECKSUMS="${AV_CHECKSUMS:-}"

if [[ -z "$BACKUPS" ]]; then
    for c in "$HERE/.." "$HERE"; do
        [[ -f "$c/catalogue.db" ]] && { BACKUPS="$(cd "$c" && pwd)"; break; }
    done
fi
if [[ -z "$CHECKSUMS" && -n "$BACKUPS" ]]; then
    for c in "$BACKUPS/../checksums" "$BACKUPS/checksums"; do
        [[ -d "$c" ]] && { CHECKSUMS="$(cd "$c" && pwd)"; break; }
    done
fi

die() { printf 'recover: %s\n' "$*" >&2; exit 1; }

usage() {
    cat << 'EOT'
Usage: ./recover.sh COMMAND

  list                           show every backup
  verify [ID|latest|all]         check backups against their SHA-256 records
  restore ID|latest DEST [PATH]  restore into DEST/restore_<ID> (never overwrites);
                                 PATH = only this file/folder, relative to the source folder
  find                           search all connected drives for AutoVault backups
  help                           this text

If the folders are not found automatically:
  AV_BACKUPS=/path/to/backups AV_CHECKSUMS=/path/to/checksums ./recover.sh list
EOT
}

need_backups() {
    [[ -n "$BACKUPS" && -f "$BACKUPS/catalogue.db" ]] || die "catalogue.db not found. Set AV_BACKUPS=/path/to/backups  (or run: ./recover.sh find)"
    [[ -n "$CHECKSUMS" ]] || die "checksum folder not found. Set AV_CHECKSUMS=/path/to/checksums"
}

# field ID N : column N of the catalogue line for ID
field() { awk -F'|' -v id="$1" -v n="$2" '!/^#/ && $1 == id { print $n; exit }' "$BACKUPS/catalogue.db"; }
all_ids() { awk -F'|' '!/^#/ && NF >= 11 { print $1 }' "$BACKUPS/catalogue.db"; }
resolve() {
    case "$1" in
        latest) all_ids | tail -n 1 ;;
        *[!0-9]* | "") return 1 ;;
        *) [[ -n "$(field "$1" 1)" ]] && printf '%s' "$1" ;;
    esac
}

cmd_list() {
    need_backups
    printf '%-4s %-5s %-19s %12s  %s\n' ID TYPE CREATED BYTES NAME
    awk -F'|' '!/^#/ && NF >= 11 { printf "%-4s %-5s %-19s %12s  %s\n", $1, $2, $5, $6, $3 }' "$BACKUPS/catalogue.db"
}

# check_one ID : 0 = intact
check_one() {
    local id="$1" name type cs want got
    name=$(field "$id" 3); type=$(field "$id" 2)
    cs="$CHECKSUMS/$name.sha256"
    [[ -e "$BACKUPS/$name" ]] || { printf '  MISSING   #%s %s\n' "$id" "$name"; return 1; }
    [[ -f "$cs" ]] || { printf '  NO CHECKSUM  #%s %s\n' "$id" "$name"; return 1; }
    if [[ "$type" == FULL ]]; then
        want=$(cut -d' ' -f1 < "$cs" | head -n 1)
        got=$(sha256sum < "$BACKUPS/$name"); got="${got%% *}"
        [[ "$want" == "$got" ]] || { printf '  DAMAGED   #%s %s\n' "$id" "$name"; return 1; }
    else
        (cd "$BACKUPS/$name" && sha256sum --check --status -- "$cs") || { printf '  DAMAGED   #%s %s\n' "$id" "$name"; return 1; }
    fi
    printf '  VERIFIED  #%s %s\n' "$id" "$name"
}

cmd_verify() {
    need_backups
    local t="${1:-all}" id bad=0
    if [[ "$t" == all ]]; then
        for id in $(all_ids); do check_one "$id" || bad=$((bad + 1)); done
    else
        id=$(resolve "$t") || die "unknown backup '$t'"
        check_one "$id" || bad=1
    fi
    if ((bad == 0)); then echo "All checked backups are intact."; else echo "$bad backup(s) FAILED."; return 1; fi
}

cmd_restore() {
    need_backups
    local t="${1:-}" dest="${2:-}" only="${3:-}" id name type source base out
    [[ -n "$t" && -n "$dest" ]] || die "usage: ./recover.sh restore ID|latest DEST [PATH]"
    id=$(resolve "$t") || die "unknown backup '$t'"
    if [[ -n "$only" ]]; then
        while [[ "$only" == ./* ]]; do only="${only#./}"; done
        only="${only%/}"
        case "$only" in /* | .. | ../* | */../* | */..) die "PATH must be relative and must not contain '..'" ;; esac
    fi
    check_one "$id" || die "this backup is damaged; restoring it was refused. Try another backup (./recover.sh verify all)."
    name=$(field "$id" 3); type=$(field "$id" 2); source=$(field "$id" 9); base="${source##*/}"
    [[ "$only" == "$base"/* ]] && only="${only#"$base"/}"     # a path that starts with the source folder name is fine
    out="$dest/restore_${id}_$(date '+%Y%m%d_%H%M%S')"
    mkdir -p -- "$out" || die "cannot create $out"
    if [[ "$type" == FULL ]]; then
        if [[ -n "$only" ]]; then
            tar -xpf "$BACKUPS/$name" -C "$out" --no-wildcards -- "$base/$only" || die "'$only' not found in this backup"
        else
            tar -xpf "$BACKUPS/$name" -C "$out" || die "extraction failed"
        fi
    else
        mkdir -p -- "$out/$base"
        if [[ -n "$only" ]]; then
            [[ -e "$BACKUPS/$name/$only" || -L "$BACKUPS/$name/$only" ]] || die "'$only' not found in this backup"
            (cd "$BACKUPS/$name" && cp -a --parents -- "$only" "$out/$base/") || die "copy failed"
        else
            cp -a -- "$BACKUPS/$name/." "$out/$base/" || die "copy failed"
        fi
    fi
    echo "Restored backup #$id into: $out"
}

cmd_find() {
    local m fs c found=0
    echo "Searching mounted drives for AutoVault backups ..."
    while read -r _ m fs _; do
        case "$fs" in proc | sysfs | devtmpfs | devpts | tmpfs | cgroup* | securityfs | pstore | bpf | tracefs | debugfs | mqueue | hugetlbfs | configfs | fusectl | autofs | overlay | squashfs | ramfs | binfmt_misc | nsfs) continue ;; esac
        m=$(printf '%b' "$m")
        while IFS= read -r c; do
            grep -q '^# AutoVault catalogue' "$c" 2> /dev/null || continue
            found=$((found + 1)); echo "  found: ${c%/catalogue.db}"
        done < <(find "$m" -maxdepth 4 -name catalogue.db -type f 2> /dev/null)
    done < /proc/mounts
    ((found > 0)) || echo "  nothing found on the mounted drives."
    if command -v lsblk > /dev/null 2>&1; then
        echo "Connected but not mounted:"
        lsblk -rno NAME,FSTYPE,LABEL,SIZE,MOUNTPOINT 2> /dev/null | awk -F'[ ]' '$2 != "" && $5 == "" && $2 !~ /swap|crypto|LVM/ { printf "  /dev/%s  %s  %s  %s\n", $1, $2, ($3 == "" ? "-" : $3), $4 }'
        echo "Mount one read-only:  sudo mkdir -p /mnt/vault && sudo mount -o ro /dev/DEVICE /mnt/vault   then run 'find' again."
    fi
}

case "${1:-help}" in
    list) cmd_list ;;
    verify) shift; cmd_verify "$@" ;;
    restore) shift; cmd_restore "$@" ;;
    find) cmd_find ;;
    help | -h | --help) usage ;;
    *) usage; exit 1 ;;
esac
EOS
}
