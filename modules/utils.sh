#!/usr/bin/env bash
# =============================================================================
#  modules/utils.sh - shared helpers used by every other module
# =============================================================================
#  Provides : exit-code constants, dependency checking, path-safety helpers,
#             temp-file tracking and the operation lock.
#             (All styling / prompts live in ui.sh.)
#  Used by  : ALL modules.   Needs: nothing (loaded first).
#  NOTE     : This file only defines functions/variables.  It is sourced by
#             autovault.sh and must not be executed directly.
# =============================================================================

# ---- Exit codes (documented in README) --------------------------------------
# shellcheck disable=SC2034  # shared constants: not every module uses every one
readonly EX_OK=0          # success
readonly EX_ERR=1         # general failure
readonly EX_USAGE=2       # bad command line / bad input / bad configuration
readonly EX_DEP=3         # a required program is missing
readonly EX_PERM=4        # permission problem (read / write)
readonly EX_INTEGRITY=5   # checksum mismatch or corrupted archive
readonly EX_NOTFOUND=6    # directory, backup ID or file not found

# human_size BYTES -> "12.3 MB"
human_size() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B KB MB GB TB", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        if (i == 1) printf "%d %s", b, u[i]; else printf "%.1f %s", b, u[i]
    }'
}

# ---- Dependency checking -----------------------------------------------------
CORE_DEPS=(tar gzip rsync sha256sum find xargs awk sed sort grep date df du stat
           mktemp flock realpath diff wc mv rm mkdir sleep)

# Map a command to the Debian/Kali package that provides it (for the hint).
dep_package() {
    case "$1" in
        rsync) echo rsync ;;
        ssh) echo openssh-client ;;
        flock) echo util-linux ;;
        crontab) echo cron ;;
        tar) echo tar ;;
        gzip) echo gzip ;;
        find|xargs) echo findutils ;;
        awk) echo gawk ;;
        sed) echo sed ;;
        grep) echo grep ;;
        diff) echo diffutils ;;
        *) echo coreutils ;;
    esac
}

# check_dependencies cmd...   -> 0 if all exist, EX_DEP otherwise
check_dependencies() {
    local cmd pkg missing=() pkgs=()
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]} > 0)); then
        for cmd in "${missing[@]}"; do
            pkg=$(dep_package "$cmd")
            [[ " ${pkgs[*]:-} " == *" $pkg "* ]] || pkgs+=("$pkg")
        done
        ui_err "Missing required command(s): ${missing[*]}"
        ui_info "Install them with:  sudo apt update && sudo apt install -y ${pkgs[*]}"
        return "$EX_DEP"
    fi
    return 0
}

# ---- Safe-path helpers -------------------------------------------------------
# has_unsafe_chars STR : true when STR contains characters that would corrupt
# the pipe-delimited catalogue or a cron line (| newline %).
has_unsafe_chars() {
    [[ "$1" == *'|'* || "$1" == *$'\n'* || "$1" == *'%'* ]]
}

# path_is_inside CHILD PARENT : true if CHILD is PARENT or below it
path_is_inside() {
    local c p
    c=$(realpath -m -- "$1") || return 1
    p=$(realpath -m -- "$2") || return 1
    [[ "$c" == "$p" || "$c" == "$p"/* ]]
}

# sq STR : single-quote STR for safe use inside a crontab line
sq() {
    local s="$1"
    s="${s//\'/\'\\\'\'}"
    printf "'%s'" "$s"
}

# free_kb DIR : available disk space in KiB for the filesystem holding DIR
free_kb() { df -Pk -- "$1" 2>/dev/null | awk 'NR==2 {print $4}'; }

# ---- Temp-file tracking (removed on exit / Ctrl+C) --------------------------
TMP_PATHS=()
register_tmp() { TMP_PATHS+=("$1"); }

cleanup_tmp() {
    local p
    declare -F ui_progress_stop > /dev/null && ui_progress_stop   # never leave the poller running
    for p in "${TMP_PATHS[@]:-}"; do
        [[ -n "$p" && -e "$p" ]] || continue
        chmod -R u+rwX -- "$p" 2>/dev/null || true
        rm -rf -- "$p"
    done
    TMP_PATHS=()
}

# ---- Operation lock (one writer at a time: cron + manual run) ----------------
# Re-entrant: nested calls only count up/down.  Uses file descriptor 9.
AV_LOCK_DEPTH=0
av_lock() {
    if ((AV_LOCK_DEPTH == 0)); then
        exec 9>"$BACKUP_DIR/.autovault.lock" || {
            ui_err "Cannot create lock file in $BACKUP_DIR"
            return "$EX_PERM"
        }
        if ! flock -n 9; then
            exec 9>&-
            ui_err "Another AutoVault operation is already running. Try again later."
            return "$EX_ERR"
        fi
    fi
    AV_LOCK_DEPTH=$((AV_LOCK_DEPTH + 1))
}

av_unlock() {
    AV_LOCK_DEPTH=$((AV_LOCK_DEPTH - 1))
    if ((AV_LOCK_DEPTH <= 0)); then
        AV_LOCK_DEPTH=0
        flock -u 9 2>/dev/null || true
        exec 9>&-
    fi
}
