#!/usr/bin/env bash
# =============================================================================
#  modules/scheduler.sh - cron integration
# =============================================================================
#  Reads/Writes : the CURRENT USER's crontab (via the crontab command only)
#  Logs to      : $LOG_FILE (events)  and  $CRON_LOG (output of scheduled runs)
#  Used by      : autovault.sh (menu 7, --install-cron / --show-cron / --remove-cron)
#  Needs        : utils.sh logger.sh
#
#  The AutoVault entry is a single line tagged with a trailing comment:
#     0 20 * * * '/path/autovault.sh' --backup >> '/path/logs/cron.log' 2>&1 # AUTOVAULT
#  The tag lets us find, replace and remove OUR line without touching any
#  other cron job.  Re-installing replaces the old line, so no duplicates.
#
#  CRON SYNTAX    minute hour day-of-month month day-of-week   command
#      0 20 * * *      every day at 20:00
#      30 2 * * 1      every Monday at 02:30
#      0 */6 * * *     every 6 hours
#      */15 * * * *    every 15 minutes
#      0 9 1 * *       09:00 on the 1st of every month
# =============================================================================

CRON_TAG="# AUTOVAULT"

# scheduler_valid_expr "m h dom mon dow" : strict 5-field check
# Only digits, '*', ',', '-', '/' are allowed in each field (this also makes
# command injection through the schedule impossible).
scheduler_valid_expr() {
    local expr="$1" f n=0 fields
    [[ "$expr" == *$'\n'* ]] && return 1
    read -r -a fields <<< "$expr"
    ((${#fields[@]} == 5)) || return 1
    for f in "${fields[@]}"; do
        [[ "$f" =~ ^(\*|[0-9]+(-[0-9]+)?)(/[0-9]+)?(,(\*|[0-9]+(-[0-9]+)?)(/[0-9]+)?)*$ ]] || return 1
        n=$((n + 1))
    done
    return 0
}

# scheduler_command : the exact command cron will run (absolute paths, quoted)
scheduler_command() {
    local cmd
    cmd="$(sq "$AUTOVAULT_HOME/autovault.sh")"
    [[ "$CONFIG_FILE" != "$AUTOVAULT_HOME/config/autovault.conf" ]] && cmd+=" --config $(sq "$CONFIG_FILE")"
    # shellcheck disable=SC2153  # CRON_LOG is set by config.sh
    cmd+=" --backup >> $(sq "$CRON_LOG") 2>&1"
    printf '%s' "$cmd"
}

# scheduler_service_running : is the cron daemon alive?
scheduler_service_running() {
    if command -v systemctl > /dev/null 2>&1 && systemctl is-active --quiet cron 2> /dev/null; then return 0; fi
    if command -v pgrep > /dev/null 2>&1 && { pgrep -x cron > /dev/null || pgrep -x crond > /dev/null; }; then return 0; fi
    return 1
}

# scheduler_read_crontab : prints current crontab; handles "no crontab for user"
SCHED_CURRENT=""
scheduler_read_crontab() {
    local out rc
    out=$(crontab -l 2>&1)
    rc=$?
    if ((rc != 0)); then
        if [[ "$out" == *"no crontab"* ]]; then
            SCHED_CURRENT=""
            return 0
        fi
        ui_err "Cannot read your crontab: $out"
        return "$EX_PERM"
    fi
    SCHED_CURRENT="$out"
}

# scheduler_entries : only the AutoVault lines
scheduler_entries() {
    printf '%s\n' "$SCHED_CURRENT" | awk -v tag="$CRON_TAG" 'index($0, tag) > 0'
}

# scheduler_write_crontab TEXT : install TEXT as the user's crontab
scheduler_write_crontab() {
    local tmp
    tmp=$(mktemp) || return "$EX_ERR"
    register_tmp "$tmp"
    printf '%s' "$1" > "$tmp"
    crontab "$tmp" || { ui_err "crontab refused the new table."; return "$EX_ERR"; }
}

# scheduler_install "m h dom mon dow"
scheduler_install() {
    local expr="$1" line others new
    check_dependencies crontab || return $?
    if ! scheduler_valid_expr "$expr"; then
        ui_err "Invalid cron expression: '$expr'  (expected 5 fields, e.g. \"0 20 * * *\")"
        return "$EX_USAGE"
    fi
    if has_unsafe_chars "$AUTOVAULT_HOME" || has_unsafe_chars "$CRON_LOG" || has_unsafe_chars "$CONFIG_FILE"; then
        ui_err "A path contains '%' or '|', which cannot be used safely in a crontab."
        return "$EX_USAGE"
    fi
    mkdir -p -- "${CRON_LOG%/*}" || return "$EX_PERM"

    scheduler_read_crontab || return $?
    line="$expr $(scheduler_command) $CRON_TAG"
    # keep every line except an existing AutoVault line for THIS installation
    others=$(printf '%s\n' "$SCHED_CURRENT" | awk -v tag="$CRON_TAG" -v me="$AUTOVAULT_HOME/autovault.sh" \
        'NF == 0 { next } !(index($0, tag) > 0 && index($0, me) > 0) { print }')
    if [[ -n "$others" ]]; then new="$others"$'\n'"$line"$'\n'; else new="$line"$'\n'; fi
    scheduler_write_crontab "$new" || return $?

    ui_ok "Scheduled backup installed."
    ui_kv "Schedule" "$expr"
    ui_kv "Runs"     "$SCHEDULED_BACKUP_TYPE backup, verification and retention"
    ui_kv "Output"   "$(ui_tilde "$CRON_LOG")"
    ui_note "crontab entry: $line"
    if ! scheduler_service_running; then
        ui_warn "The cron service does not appear to be running, so the job will NOT fire yet."
        ui_info "Start it with:  sudo systemctl enable --now cron     (Kali/Debian)"
    fi
    log_msg SCHEDULE "Cron entry installed: $expr  (type=$SCHEDULED_BACKUP_TYPE)"
    return 0
}

scheduler_show() {
    local entries
    check_dependencies crontab || return $?
    scheduler_read_crontab || return $?
    entries=$(scheduler_entries)
    if [[ -z "$entries" ]]; then
        ui_info "No AutoVault schedule is installed."
        return 0
    fi
    ui_info "Installed AutoVault schedule(s):"
    printf '%s\n' "$entries" | sed 's/^/    /'
    if scheduler_service_running; then
        ui_ok "cron service is running."
    else
        ui_warn "cron service is NOT running (sudo systemctl enable --now cron)."
    fi
}

scheduler_remove() {
    local others entries
    check_dependencies crontab || return $?
    scheduler_read_crontab || return $?
    entries=$(scheduler_entries | awk -v me="$AUTOVAULT_HOME/autovault.sh" 'index($0, me) > 0')
    if [[ -z "$entries" ]]; then
        ui_info "No AutoVault schedule for this installation was found."
        return 0
    fi
    others=$(printf '%s\n' "$SCHED_CURRENT" | awk -v tag="$CRON_TAG" -v me="$AUTOVAULT_HOME/autovault.sh" \
        'NF == 0 { next } !(index($0, tag) > 0 && index($0, me) > 0) { print }')
    if [[ -n "$others" ]]; then scheduler_write_crontab "$others"$'\n' || return $?; else scheduler_write_crontab "" || return $?; fi
    ui_ok "AutoVault schedule removed (other cron jobs were left untouched)."
    log_msg SCHEDULE "Cron entry removed"
}

scheduler_help() {
    cat << 'EOF'

  CRON EXPRESSION:   m  h  dom  mon  dow
                     |  |   |    |    +-- day of week  (0-7, 0 and 7 = Sunday)
                     |  |   |    +------- month        (1-12)
                     |  |   +------------ day of month (1-31)
                     |  +---------------- hour         (0-23)
                     +------------------- minute       (0-59)

   0 20 * * *     every day at 20:00          */15 * * * *   every 15 minutes
   30 2 * * 1     Mondays at 02:30            0 */6 * * *    every 6 hours
   0 9 1 * *      1st of each month, 09:00    0 8-18 * * 1-5 hourly, 08-18h, Mon-Fri
EOF
}

# scheduler_menu : menu option 7
scheduler_menu() {
    local c t hh mm d n expr days=(Sunday Monday Tuesday Wednesday Thursday Friday Saturday)
    while true; do
        ui_title "SCHEDULE AUTOMATIC BACKUP" "Run AutoVault unattended through cron"
        ui_item 1 "Daily backup"                  "choose the time"
        ui_item 2 "Weekly backup"                 "choose day and time"
        ui_item 3 "Every N hours"
        ui_item 4 "Custom cron expression"
        ui_item 5 "Use CRON_SCHEDULE from config" "$CRON_SCHEDULE"
        ui_item 6 "View current schedule"
        ui_item 7 "Remove schedule"
        ui_item 8 "Cron syntax help"
        ui_item 9 "Back to main menu"
        read -r -p "$(ui_ps "Select [1-9]")" c || return 0
        echo
        case "$c" in
            1 | 2)
                read -r -p "$(ui_ps "Time as HH:MM (24h) [20:00]: ")" t || return 0
                t="${t:-20:00}"
                if [[ ! "$t" =~ ^([0-9]{1,2}):([0-9]{2})$ ]] || ((10#${BASH_REMATCH[1]} > 23 || 10#${BASH_REMATCH[2]} > 59)); then
                    ui_err "Invalid time '$t'. Use HH:MM, e.g. 20:00."
                    continue
                fi
                hh=$((10#${BASH_REMATCH[1]})); mm=$((10#${BASH_REMATCH[2]}))
                if [[ "$c" == 1 ]]; then
                    scheduler_install "$mm $hh * * *"
                else
                    read -r -p "$(ui_ps "Day of week 0-6 (0 = Sunday) [1]: ")" d || return 0
                    d="${d:-1}"
                    if [[ ! "$d" =~ ^[0-6]$ ]]; then ui_err "Invalid day '$d'. Enter 0-6."; continue; fi
                    ui_info "Every ${days[$d]} at $t"
                    scheduler_install "$mm $hh * * $d"
                fi
                ;;
            3)
                read -r -p "$(ui_ps "Run every how many hours (1-23) [6]: ")" n || return 0
                n="${n:-6}"
                if [[ ! "$n" =~ ^[0-9]+$ ]] || ((10#$n < 1 || 10#$n > 23)); then ui_err "Invalid number '$n'."; continue; fi
                scheduler_install "0 */$((10#$n)) * * *"
                ;;
            4)
                read -r -p "$(ui_ps "Cron expression (5 fields): ")" expr || return 0
                scheduler_install "$expr"
                ;;
            5) scheduler_install "$CRON_SCHEDULE" ;;
            6) scheduler_show ;;
            7) scheduler_remove ;;
            8) scheduler_help ;;
            9) return 0 ;;
            *) ui_err "Invalid choice '$c'. Enter 1-9." ;;
        esac
    done
}
