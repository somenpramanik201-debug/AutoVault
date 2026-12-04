#!/usr/bin/env bash
# =============================================================================
#  AutoVault - Automated Linux Backup, Integrity Verification and Disaster
#  Recovery System (Bash)                       CSET-213, Bennett University
# =============================================================================
#  autovault.sh = main program: loads the modules and the configuration, then
#  either shows the interactive menu (no arguments) or runs one command-line
#  action (for cron and scripting).   Run ./autovault.sh --help for options.
#
#  Why "set -u -o pipefail" but NOT "set -e"?
#    -u makes a mistyped variable an error instead of an empty string.
#    pipefail makes "tar | gzip" fail if EITHER program fails.
#    -e is deliberately not used: every module checks exit codes explicitly and
#    returns a meaningful code (see README "Exit codes"), which -e would hide
#    by aborting the menu on the first non-zero status.
# =============================================================================
set -u
set -o pipefail
umask 077      # backups may hold private data: new files 600, new dirs 700

AUTOVAULT_VERSION="1.0.0"

# ---- Locate the installation folder (works from any current directory) -------
_self="${BASH_SOURCE[0]}"
[[ "$_self" == */* ]] || _self="./$_self"
AUTOVAULT_HOME="$(cd -P -- "${_self%/*}" 2> /dev/null && pwd -P)" || {
    echo "AutoVault: cannot determine its own location." >&2
    exit 1
}
unset _self
export AUTOVAULT_HOME

# ---- Import modules (they only define functions; see each file's header) -----
# shellcheck source=modules/utils.sh
source "$AUTOVAULT_HOME/modules/utils.sh"
# shellcheck source=modules/ui.sh
source "$AUTOVAULT_HOME/modules/ui.sh"
# shellcheck source=modules/config.sh
source "$AUTOVAULT_HOME/modules/config.sh"
# shellcheck source=modules/logger.sh
source "$AUTOVAULT_HOME/modules/logger.sh"
# shellcheck source=modules/catalogue.sh
source "$AUTOVAULT_HOME/modules/catalogue.sh"
# shellcheck source=modules/verify.sh
source "$AUTOVAULT_HOME/modules/verify.sh"
# shellcheck source=modules/backup.sh
source "$AUTOVAULT_HOME/modules/backup.sh"
# shellcheck source=modules/restore.sh
source "$AUTOVAULT_HOME/modules/restore.sh"
# shellcheck source=modules/cleanup.sh
source "$AUTOVAULT_HOME/modules/cleanup.sh"
# shellcheck source=modules/scheduler.sh
source "$AUTOVAULT_HOME/modules/scheduler.sh"
# shellcheck source=modules/alert.sh
source "$AUTOVAULT_HOME/modules/alert.sh"
# shellcheck source=modules/remote.sh
source "$AUTOVAULT_HOME/modules/remote.sh"
# shellcheck source=modules/ledger.sh
source "$AUTOVAULT_HOME/modules/ledger.sh"
# shellcheck source=modules/drill.sh
source "$AUTOVAULT_HOME/modules/drill.sh"
# shellcheck source=modules/rescue.sh
source "$AUTOVAULT_HOME/modules/rescue.sh"
# shellcheck source=modules/health.sh
source "$AUTOVAULT_HOME/modules/health.sh"

ui_init_colors
config_set_defaults

DEFAULT_CONFIG="$AUTOVAULT_HOME/config/autovault.conf"
CONFIG_FILE="${AUTOVAULT_CONF:-$DEFAULT_CONFIG}"
ACTION="menu"
ACTION_ARG=""
ASSUME_YES="no"
SOURCE_OVERRIDE=""
DRY_RUN=0          # --dry-run: show what would happen, change nothing
RESTORE_PATH=""    # --path : restore only this file/folder
RESTORE_DATE=""    # --date : restore the newest backup at or before this date
BACKUP_KIND=""
AV_IN_OP=0       # 1 while a menu operation runs (Ctrl+C then cancels only that operation)

# =============================================================================
#  Signals and cleanup
# =============================================================================
# shellcheck disable=SC2317  # invoked indirectly through trap
on_interrupt() {
    # During a menu operation the operation (a subshell) ends itself on Ctrl+C and
    # run_op reports it; the application must keep running.
    ((AV_IN_OP == 1)) && return 0
    echo
    ui_warn "Interrupted - removing temporary files ..."
    [[ -n "${LOG_FILE:-}" ]] && log_msg WARN "AutoVault interrupted by user (Ctrl+C / signal)" 2> /dev/null
    exit 130
}
trap on_interrupt INT TERM
trap cleanup_tmp EXIT     # also runs after on_interrupt's exit; closing fd 9 frees the lock

# =============================================================================
#  Help / usage
# =============================================================================
usage() {
    cat << EOF
AutoVault $AUTOVAULT_VERSION - automated backup, integrity verification and recovery

USAGE
  ./autovault.sh                     interactive menu
  ./autovault.sh [OPTIONS] ACTION

ACTIONS
  --backup              scheduled-style backup (type = SCHEDULED_BACKUP_TYPE in the
                        config), verifies it, then applies retention if AUTO_CLEANUP=yes
  --full                create a full (tar.gz) backup and verify it
  --incremental         create an incremental (rsync snapshot) backup and verify it
  --list                list catalogued backups
  --verify [ID|latest|all]   verify integrity (default: latest)
  --restore [ID|latest] restore a backup into a new folder under RESTORE_DIR
        --path P        restore only the file or folder P (relative to the source folder)
        --date D        no ID: restore the newest backup made at or before D
                        (D = "YYYY-MM-DD" or "YYYY-MM-DD HH:MM")
  --cleanup [--yes]     apply the retention policy (asks first unless --yes)
  --install-cron ["m h dom mon dow"]   install the cron job (default: CRON_SCHEDULE)
  --show-cron           show the installed AutoVault cron job
  --remove-cron         remove the AutoVault cron job
  --logs [N]            show the last N log lines (default 20)
  --audit [quick]       prove the backup history was not altered (hash chain, catalogue,
                        every backup on disk; "quick" skips the disk check)
  --drill [ID|latest|all]  restore a random sample of files and compare them
  --health              Vault Health score (0-100) with breakdown and advice; read-only,
                        exit 5 if a critical problem (failed check, damaged history) exists
  --rescue-kit          (re)write recover.sh + instructions next to the backups
  --find-backups        look for AutoVault backups on every connected drive
  --sync-remote         copy backups + checksums to REMOTE_TARGET and verify the copy
  --test-alert          send one test alert through the configured channels

OPTIONS
  --config FILE         use another configuration file (also: \$AUTOVAULT_CONF)
  --source DIR          override SOURCE_DIR for this run
  -y, --yes             do not ask for confirmation (cleanup)
  -n, --dry-run         show what a backup / restore / cleanup / remote copy WOULD do
                        and change nothing
  -h, --help            this help          -v, --version

EXIT CODES
  0 success   1 general error   2 bad usage/config   3 missing dependency
  4 permission problem   5 integrity failure   6 not found
EOF
}

usage_error() {
    ui_err "$1"
    echo "Try: ./autovault.sh --help" >&2
    exit "$EX_USAGE"
}

# next_is_value ARG : true when ARG exists and is not another option
next_is_value() { [[ -n "${1:-}" && "${1:-}" != -* ]]; }

parse_args() {
    while (($# > 0)); do
        case "$1" in
            -h | --help) ACTION=help ;;
            -v | --version) ACTION=version ;;
            --config)
                (($# >= 2)) || usage_error "--config needs a file name"
                CONFIG_FILE="$2"; shift ;;
            --source)
                (($# >= 2)) || usage_error "--source needs a directory"
                SOURCE_OVERRIDE="$2"; shift ;;
            --backup) ACTION=backup ;;
            --full) ACTION=backup; BACKUP_KIND=full ;;
            --incremental) ACTION=backup; BACKUP_KIND=incremental ;;
            --list) ACTION=list ;;
            --verify)
                ACTION=verify; ACTION_ARG=latest
                if next_is_value "${2:-}"; then ACTION_ARG="$2"; shift; fi ;;
            --restore)
                ACTION=restore; ACTION_ARG=""
                if next_is_value "${2:-}"; then ACTION_ARG="$2"; shift; fi ;;
            --path | --file)
                (($# >= 2)) || usage_error "$1 needs a path inside the backup"
                RESTORE_PATH="$2"; shift ;;
            --date)
                (($# >= 2)) || usage_error "--date needs a date such as 2026-11-30"
                RESTORE_DATE="$2"; shift ;;
            -n | --dry-run) DRY_RUN=1 ;;
            --audit)
                ACTION=audit; ACTION_ARG=full
                if [[ "${2:-}" == quick || "${2:-}" == full ]]; then ACTION_ARG="$2"; shift; fi ;;
            --drill)
                ACTION=drill; ACTION_ARG=latest
                if next_is_value "${2:-}"; then ACTION_ARG="$2"; shift; fi ;;
            --health) ACTION=health ;;
            --rescue-kit) ACTION=rescue_kit ;;
            --find-backups) ACTION=find_backups ;;
            --sync-remote) ACTION=sync_remote ;;
            --test-alert) ACTION=test_alert ;;
            --cleanup) ACTION=cleanup ;;
            -y | --yes) ASSUME_YES=yes ;;
            --install-cron)
                ACTION=install_cron; ACTION_ARG=""
                if next_is_value "${2:-}"; then ACTION_ARG="$2"; shift; fi ;;
            --show-cron) ACTION=show_cron ;;
            --remove-cron) ACTION=remove_cron ;;
            --logs)
                ACTION=logs; ACTION_ARG=20
                if next_is_value "${2:-}"; then ACTION_ARG="$2"; shift; fi ;;
            *) usage_error "Unknown option: $1" ;;
        esac
        shift
    done
}

# check_arg_combinations : reject option mixes that make no sense (before any work)
check_arg_combinations() {
    if [[ "$ACTION" == restore ]]; then
        [[ -n "$ACTION_ARG" || -n "$RESTORE_DATE" ]] || usage_error "--restore needs a backup ID (see --list) or --date"
        [[ -z "$ACTION_ARG" || -z "$RESTORE_DATE" ]] || usage_error "use either a backup ID or --date, not both"
    elif [[ -n "$RESTORE_PATH" || -n "$RESTORE_DATE" ]]; then
        usage_error "--path and --date can only be used with --restore"
    fi
    if ((DRY_RUN == 1)); then
        case "$ACTION" in
            menu | install_cron | remove_cron) usage_error "--dry-run cannot be combined with this action" ;;
        esac
    fi
}

# =============================================================================
#  Start-up
# =============================================================================
# init_environment : create storage folders, open the log, prepare the catalogue
init_environment() {
    local d
    for d in "$BACKUP_DIR" "$CHECKSUM_DIR" "$RESTORE_DIR"; do
        if ! mkdir -p -- "$d" 2> /dev/null; then
            ui_err "Cannot create directory: $d (check permissions or edit the configuration)."
            return "$EX_PERM"
        fi
    done
    if ! log_init; then
        ui_err "Cannot write to the log file: $LOG_FILE"
        return "$EX_PERM"
    fi
    if ! cat_init 2> /dev/null || [[ ! -w "$CATALOGUE_FILE" ]]; then
        ui_err "Cannot write to the backup catalogue: $CATALOGUE_FILE"
        return "$EX_PERM"
    fi
    return 0
}

# =============================================================================
#  Actions that combine modules
# =============================================================================
# do_backup full|incremental : create, then immediately verify the new backup
do_backup() {
    local kind="$1" rc
    if ((DRY_RUN == 1)); then backup_dry_run "$kind"; return $?; fi
    if [[ "$kind" == full ]]; then backup_full; else backup_incremental; fi
    rc=$?
    ((rc == 0)) || return "$rc"
    verify_backup "$BACKUP_LAST_ID" inline       # adds the "Integrity" row to the summary
    rc=$?
    rescue_refresh                               # keep recover.sh + index next to the backups current
    return "$rc"
}

# run_scheduled_backup : what "--backup" (and therefore cron) executes
run_scheduled_backup() {
    local kind="${BACKUP_KIND:-$SCHEDULED_BACKUP_TYPE}" rc auto_clean=no unattended=no
    # Retention, remote copy and alerts belong to the unattended "--backup" entry point;
    # a manual --full / --incremental never deletes, copies away or e-mails anything.
    if [[ -z "$BACKUP_KIND" ]]; then
        unattended=yes
        [[ "$AUTO_CLEANUP" == yes ]] && auto_clean=yes
    fi
    echo "autovault: $kind backup started $(date '+%Y-%m-%d %H:%M:%S')"
    do_backup "$kind"
    rc=$?
    if ((rc != 0)) && [[ "$unattended" == yes ]]; then
        alert_send FAIL "Scheduled $kind backup failed" "exit code $rc - see $LOG_FILE"
    fi
    if ((rc == 0)) && [[ "$unattended" == yes ]]; then
        # Never let retention delete anything if the history looks tampered with.
        # (ledger_audit raises its own alert.)
        if ! ledger_audit quick; then
            auto_clean=no
            rc=$EX_INTEGRITY
            ui_warn "Retention cleanup was SKIPPED because the history audit failed."
        fi
    fi
    if ((rc == 0)) && [[ "$auto_clean" == yes ]]; then
        cleanup_run yes
        rc=$?
        ((rc == 0)) || alert_send FAIL "Retention cleanup failed" "exit code $rc - see $LOG_FILE"
    fi
    if ((rc == 0)) && [[ "$unattended" == yes && "$REMOTE_SYNC" == yes ]]; then
        remote_sync            # raises its own alert on failure
        rc=$?
    fi
    if ((rc == 0)) && [[ "$unattended" == yes && "$DRILL_AFTER_BACKUP" == yes ]]; then
        drill_run latest       # raises its own alert on failure
        rc=$?
    fi
    if ((rc == 0)) && [[ "$unattended" == yes ]]; then
        alert_send OK "Scheduled $kind backup completed" "Backup #${BACKUP_LAST_ID:-?}"
    fi
    echo "autovault: finished with exit code $rc"
    return "$rc"
}

# run_menu_action FUNCTION [ARGS] : run an action, report, wait for Enter
# run_op FUNCTION [ARGS] : run one menu operation in its own subshell.
# Ctrl+C ends ONLY that operation (temp files removed, lock released) and the
# menu comes back; it never terminates the whole application.
run_op() {
    local rc
    AV_IN_OP=1
    (
        trap 'exit 130' INT TERM
        trap cleanup_tmp EXIT
        "$@"
    )
    rc=$?
    AV_IN_OP=0
    case "$rc" in
        0) ;;
        130)
            echo
            ui_warn "Cancelled. Temporary files were removed."
            log_msg WARN "Operation cancelled by user (Ctrl+C)"
            ;;
        *) ui_warn "The operation ended with exit code $rc. See 8  View Activity Logs." ;;
    esac
    return 0
}

# run_menu_action FUNCTION [ARGS] : run_op, then wait for Enter before the menu returns
run_menu_action() {
    run_op "$@"
    pause
    return 0
}

# =============================================================================
#  Interactive interface
# =============================================================================
# show_menu_list : the nine operations (numbers and order are part of the interface)
show_menu_list() {
    ui_section "OPERATIONS"
    ui_item 1 "Create Full Backup"         "Compressed tar archive of the source"
    ui_item 2 "Create Incremental Backup"  "Snapshot that stores only what changed"
    ui_item 3 "List Available Backups"     "Catalogue with type, size and integrity"
    ui_item 4 "Verify Backup Integrity"    "Check backups against SHA-256 records"
    ui_item 5 "Restore Backup"             "Recover files into a new, safe folder"
    ui_item 6 "Cleanup Old Backups"        "Apply the retention policy"
    ui_item 7 "Schedule Automatic Backup"  "Install or remove the cron job"
    ui_item 8 "View Activity Logs"         "Recent events, errors and summary"
    ui_item 9 "Remote Copy & Alerts"       "Second copy, alerts, rescue kit, find drives"
    ui_item 0 "Exit"
}

# show_dashboard : first screen - header, system information, navigation, footer
show_dashboard() {
    ui_logo "$AUTOVAULT_VERSION"
    echo
    ui_rule
    ui_section "SYSTEM"
    ui_kv "Source"      "$(ui_tilde "$SOURCE_DIR")"
    ui_kv "Destination" "$(ui_tilde "$BACKUP_DIR")"
    ui_kv "Backups"     "$(cat_count) available"
    ui_kv "Retention"   "${RETENTION_DAYS} days"
    if [[ "$COMPRESSION" == gzip ]]; then
        ui_kv "Compression" "GZIP (level $COMPRESSION_LEVEL)"
    else
        ui_kv "Compression" "NONE"
    fi
    ui_kv "Remote copy" "$([[ -n "$REMOTE_TARGET" ]] && echo "$REMOTE_TARGET$([[ $REMOTE_SYNC == yes ]] && echo '  (after every scheduled backup)')" || echo 'not configured')"
    health_compute
    ui_kv "Health"      "$(health_line)" "$(health_color)"
    ui_kv "History"     "$(ledger_count) ledger entries (tamper-evident; check with --audit)"
    ui_kv "Last drill"  "$(drill_last_line)"
    ui_kv "Alerts"      "$ALERT_ON$([[ -n "$ALERT_EMAIL" ]] && echo ', e-mail')$([[ $ALERT_DESKTOP == yes ]] && echo ', desktop')"
    show_menu_list
    ui_footer "$AUTOVAULT_VERSION"
}

# show_menu_only : shown after an operation - no clearing, no repeated header
show_menu_only() {
    ui_measure
    echo
    ui_rule
    printf '  %s%s %s %s retention %s days %s %s%s\n' "$C_DESC" "$(cat_count)" "$( (($(cat_count) == 1)) && echo backup || echo backups)" "$G_DOT" "$RETENTION_DAYS" "$G_DOT" "$(ui_cliptail "$(ui_tilde "$BACKUP_DIR")" $((UI_W - 36)))" "$C_RESET"
    show_menu_list
}

# remote_alert_menu : menu option 9 (started through run_op, so ShellCheck cannot see the call)
# shellcheck disable=SC2317
remote_alert_menu() {
    local c
    while true; do
        ui_title "REMOTE COPY & ALERTS" "Keep a second copy of your backups and get told when something fails"
        ui_item 1 "Copy backups to the remote target now"
        ui_item 2 "Preview the copy (dry run)"        "shows what would be sent"
        ui_item 3 "Show remote and alert settings"
        ui_item 4 "Send a test alert"
        ui_item 5 "Rebuild the rescue kit"            "recover.sh and instructions next to the backups"
        ui_item 6 "Find backups on connected drives"
        ui_item 7 "Back to main menu"
        read -r -p "$(ui_ps "Select [1-7]")" c || return 0
        echo
        case "$c" in
            1) remote_sync ;;
            2) DRY_RUN=1 remote_sync ;;
            3)
                ui_section "REMOTE COPY"
                ui_kv "Target"     "${REMOTE_TARGET:-not configured}"
                ui_kv "Automatic"  "$([[ $REMOTE_SYNC == yes ]] && echo 'yes - after every scheduled backup' || echo no)"
                [[ -n "$REMOTE_SSH_PORT" ]] && ui_kv "SSH port" "$REMOTE_SSH_PORT"
                ui_section "ALERTS"
                ui_kv "Send when"  "$ALERT_ON"
                ui_kv "E-mail"     "${ALERT_EMAIL:-not configured}"
                ui_kv "Desktop"    "$ALERT_DESKTOP"
                ui_kv "Alert file" "$(ui_tilde "$ALERT_FILE")"
                ui_note "Change these in $(ui_tilde "$CONFIG_FILE")."
                ;;
            4) alert_test ;;
            5) RESCUE_KIT=yes rescue_refresh; ui_ok "Rescue kit written to $(ui_tilde "$BACKUP_DIR/RESCUE")" ;;
            6) rescue_find_backups ;;
            7) return 0 ;;
            *) ui_err "Invalid choice '$c'. Enter 1-7." ;;
        esac
    done
}

main_menu() {
    local choice first=1
    log_msg INFO "AutoVault interactive session started"
    while true; do
        if ((first)); then show_dashboard; first=0; else show_menu_only; fi
        while true; do                                   # re-ask on bad input without redrawing
            if ! read -r -p "$(ui_ps "Select an option [0-9]")" choice; then
                echo
                break 2                                  # end of input (Ctrl+D) = leave
            fi
            [[ "$choice" =~ ^[0-9]$ ]] && break
            if [[ -z "$choice" ]]; then
                ui_err "Please choose a number from 0 to 9."
            else
                ui_err "Invalid selection '$choice'. Please enter a number from 0 to 9."
            fi
        done
        case "$choice" in
            1) run_menu_action do_backup full ;;
            2) run_menu_action do_backup incremental ;;
            3) run_menu_action list_backups ;;
            4) run_menu_action verify_menu ;;
            5) run_menu_action restore_menu ;;
            6) run_menu_action cleanup_run ;;
            7) run_op scheduler_menu ;;
            8) run_op logs_menu ;;
            9) run_op remote_alert_menu ;;
            0) break ;;
        esac
    done
    echo
    ui_note "Thank you for using AutoVault. Goodbye."
    log_msg INFO "AutoVault interactive session ended"
    return 0
}

# =============================================================================
#  main
# =============================================================================
main() {
    local rc id

    parse_args "$@"
    check_arg_combinations
    case "$ACTION" in
        help) usage; return 0 ;;
        version) echo "AutoVault $AUTOVAULT_VERSION"; return 0 ;;
    esac

    check_dependencies "${CORE_DEPS[@]}" || return $?

    # Resolve user-supplied paths against the CURRENT directory, then load config
    CONFIG_FILE=$(realpath -m -- "$CONFIG_FILE")
    config_load "$CONFIG_FILE" || return $?
    [[ -n "$SOURCE_OVERRIDE" ]] && SOURCE_DIR=$(realpath -m -- "$SOURCE_OVERRIDE")
    config_validate || return $?
    init_environment || return $?

    case "$ACTION" in
        menu) main_menu ;;
        backup) run_scheduled_backup ;;
        list) list_backups ;;
        verify)
            if [[ "$ACTION_ARG" == all ]]; then
                verify_all
            else
                id=$(cat_resolve_id "$ACTION_ARG") || { ui_err "Backup '$ACTION_ARG' not found. See: ./autovault.sh --list"; return "$EX_NOTFOUND"; }
                verify_backup "$id"
            fi ;;
        restore)
            if [[ -n "$RESTORE_DATE" ]]; then
                id=$(cat_find_by_date "$RESTORE_DATE"); rc=$?
                ((rc != 2)) || { ui_err "Not a valid date: '$RESTORE_DATE' (use YYYY-MM-DD or \"YYYY-MM-DD HH:MM\")."; return "$EX_USAGE"; }
                ((rc == 0)) || { ui_err "No backup exists at or before $RESTORE_DATE. See: ./autovault.sh --list"; return "$EX_NOTFOUND"; }
                ui_info "Nearest backup at or before $RESTORE_DATE: #$id"
            else
                id=$(cat_resolve_id "$ACTION_ARG") || { ui_err "Backup '$ACTION_ARG' not found. See: ./autovault.sh --list"; return "$EX_NOTFOUND"; }
            fi
            RESTORE_ONLY="$RESTORE_PATH"
            restore_backup "$id" ;;
        sync_remote) remote_sync ;;
        audit) ledger_audit "$ACTION_ARG" ;;
        drill) drill_run "$ACTION_ARG" ;;
        health) health_report ;;
        find_backups) rescue_find_backups ;;
        rescue_kit)
            if ((DRY_RUN == 1)); then
                ui_info "DRY RUN: would write recover.sh, README_RECOVERY.txt and BACKUP_INDEX.txt into $(ui_tilde "$BACKUP_DIR/RESCUE")."
            else
                RESCUE_KIT=yes rescue_refresh
                ui_ok "Rescue kit written to $(ui_tilde "$BACKUP_DIR/RESCUE")"
                ui_note "Keep this folder with the backups; it works without AutoVault:  ./recover.sh help"
            fi ;;
        test_alert) alert_test ;;
        cleanup) cleanup_run "$ASSUME_YES" ;;
        install_cron) scheduler_install "${ACTION_ARG:-$CRON_SCHEDULE}" ;;
        show_cron) scheduler_show ;;
        remove_cron) scheduler_remove ;;
        logs) log_show_tail "$ACTION_ARG" ;;
    esac
    rc=$?
    return "$rc"
}

main "$@"
exit $?
