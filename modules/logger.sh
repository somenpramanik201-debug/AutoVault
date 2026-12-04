#!/usr/bin/env bash
# =============================================================================
#  modules/logger.sh - centralised logging and log viewer
# =============================================================================
#  Writes  : $LOG_FILE (logs/autovault.log), append-only with >>
#  Reads   : $LOG_FILE, $CRON_LOG (viewer only)
#  Used by : every module via  log_msg LEVEL "message"
#  Needs   : utils.sh
#
#  Line format:   [2026-11-29 20:00:00] [LEVEL] message
#  Levels used:   BACKUP SUCCESS VERIFY RESTORE CLEANUP SCHEDULE REMOTE ALERT WARN ERROR INFO
# =============================================================================

# log_init : make sure the log directory/file exist
log_init() {
    mkdir -p -- "${LOG_FILE%/*}" 2>/dev/null || return 1
    touch -- "$LOG_FILE" 2>/dev/null || return 1
}

# log_msg LEVEL message...
log_msg() {
    local level="$1" msg
    shift
    msg="$*"
    msg="${msg//$'\n'/ }"                      # one event = exactly one line
    if ! printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$msg" >> "$LOG_FILE" 2>/dev/null; then
        printf 'AutoVault: cannot write to log file %s\n' "$LOG_FILE" >&2
        return 1
    fi
}

# log_colorize : colour the level tags when colours are on (otherwise a plain cat)
log_colorize() {
    if [[ -z "$C_RESET" ]]; then cat; return; fi
    sed -e "s/\[ERROR\]/${C_ERR}[ERROR]${C_RESET}/" \
        -e "s/\[WARN\]/${C_WARN}[WARN]${C_RESET}/" \
        -e "s/\[SUCCESS\]/${C_OK}[SUCCESS]${C_RESET}/" \
        -e "s/^\(\[[0-9: -]*\]\)/${C_DESC}\1${C_RESET}/"
}

# log_show_tail N : last N lines
log_show_tail() {
    local n="${1:-20}"
    [[ "$n" =~ ^[0-9]+$ ]] || n=20
    if [[ ! -s "$LOG_FILE" ]]; then ui_info "The log file is empty."; return 0; fi
    tail -n "$n" -- "$LOG_FILE" | log_colorize
}

# log_show_filter PATTERN : lines matching PATTERN (fixed string, case-insensitive)
log_show_filter() {
    if [[ -z "$1" ]]; then ui_err "No search text given."; return "$EX_USAGE"; fi
    grep -i -F -- "$1" "$LOG_FILE" | log_colorize
    ((PIPESTATUS[0] == 0)) || ui_info "No log lines match '$1'."
}

# log_summary : counts per level (uses awk + sort + pipes)
log_summary() {
    [[ -s "$LOG_FILE" ]] || { ui_info "The log file is empty."; return 0; }
    awk -F'[][]' 'NF >= 4 { c[$4]++ } END { for (l in c) printf "%-10s %d\n", l, c[l] }' "$LOG_FILE" | sort
}

# logs_menu : interactive viewer (menu option 8)
logs_menu() {
    local c pat
    while true; do
        ui_title "ACTIVITY LOGS" "Events recorded in $(ui_tilde "$LOG_FILE")"
        ui_item 1 "Last 20 entries"
        ui_item 2 "Last 50 entries"
        ui_item 3 "Errors and warnings only"
        ui_item 4 "Search for text"             "backup ID, file name, level"
        ui_item 5 "Summary by log level"
        ui_item 6 "Scheduled-run output"        "cron.log"
        ui_item 7 "Back to main menu"
        read -r -p "$(ui_ps "Select [1-7]")" c || return 0
        echo
        case "$c" in
            1) log_show_tail 20 ;;
            2) log_show_tail 50 ;;
            3) { grep -E '\[(ERROR|WARN)\]' -- "$LOG_FILE" | log_colorize; } || true
               [[ -n "$(grep -E '\[(ERROR|WARN)\]' -- "$LOG_FILE" 2> /dev/null | head -n 1)" ]] || ui_info "No errors or warnings logged." ;;
            4) read -r -p "$(ui_ps "Search text")" pat || return 0; echo; log_show_filter "$pat" ;;
            5) log_summary ;;
            6) if [[ -s "$CRON_LOG" ]]; then tail -n 30 -- "$CRON_LOG"; else ui_info "cron.log is empty (no scheduled run yet)."; fi ;;
            7) return 0 ;;
            *) ui_err "Invalid choice '$c'. Enter 1-7." ;;
        esac
    done
}
