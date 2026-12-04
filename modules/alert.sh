#!/usr/bin/env bash
# =============================================================================
#  modules/alert.sh - failure / success notifications
# =============================================================================
#  Writes  : $ALERT_FILE (always, one line per alert), $LOG_FILE (event)
#  Sends   : e-mail (mail / mailx / sendmail) and/or desktop popup (notify-send)
#  Used by : autovault.sh (scheduled runs), verify.sh (corruption), remote.sh
#  Needs   : utils.sh logger.sh
#
#  WHEN IS AN ALERT SENT?
#    level FAIL   -> unless ALERT_ON=never
#    level OK     -> only when ALERT_ON=always
#    level TEST   -> always (--test-alert)
#  Never during --dry-run, and never from the interactive menu: a person who is
#  looking at the screen does not need an e-mail.  Alerts can never fail a
#  backup: every problem here is only logged.
# =============================================================================

# alert_send LEVEL SUBJECT [DETAIL]
alert_send() {
    local level="$1" subject="$2" detail="${3:-}" host stamp body
    ((${DRY_RUN:-0} == 1)) && return 0
    if ((${AV_IN_OP:-0} == 1)) && [[ "$level" != TEST ]]; then return 0; fi
    case "$level" in
        FAIL) [[ "$ALERT_ON" == never ]] && return 0 ;;
        OK) [[ "$ALERT_ON" == always ]] || return 0 ;;
        TEST) ;;
        *) return 0 ;;
    esac
    host=$(hostname 2> /dev/null || echo unknown-host)
    stamp=$(date '+%Y-%m-%d %H:%M:%S')
    subject="[AutoVault] $subject ($host)"
    body=$(printf 'AutoVault alert\n\nWhen    : %s\nHost    : %s\nLevel   : %s\nEvent   : %s\nDetails : %s\n\nLast log lines:\n%s\n' \
        "$stamp" "$host" "$level" "$subject" "${detail:-none}" "$(tail -n 5 -- "$LOG_FILE" 2> /dev/null)")

    # 1. local alert file (always available, never needs a mail system)
    if ! printf '[%s] [%s] %s - %s\n' "$stamp" "$level" "$subject" "${detail:-}" >> "$ALERT_FILE" 2> /dev/null; then
        log_msg WARN "Alert: cannot write to $ALERT_FILE"
    fi
    log_msg ALERT "$level: $subject ${detail:+- $detail}"

    # 2. e-mail
    if [[ -n "$ALERT_EMAIL" ]]; then
        alert_email "$subject" "$body" || log_msg WARN "Alert: e-mail to $ALERT_EMAIL could not be sent"
    fi
    # 3. desktop popup
    if [[ "$ALERT_DESKTOP" == yes ]]; then
        if command -v notify-send > /dev/null 2>&1; then
            notify-send -u critical -- "$subject" "${detail:-}" 2> /dev/null || log_msg WARN "Alert: desktop notification failed"
        else
            log_msg WARN "Alert: notify-send is not installed"
        fi
    fi
    return 0
}

# alert_email SUBJECT BODY : try mail, mailx, then sendmail
alert_email() {
    local subject="$1" body="$2" m
    for m in mail mailx; do
        if command -v "$m" > /dev/null 2>&1; then
            printf '%s\n' "$body" | "$m" -s "$subject" "$ALERT_EMAIL" 2> /dev/null && return 0
        fi
    done
    if command -v sendmail > /dev/null 2>&1; then
        printf 'To: %s\nSubject: %s\n\n%s\n' "$ALERT_EMAIL" "$subject" "$body" | sendmail -t 2> /dev/null && return 0
    fi
    return 1
}

# alert_test : --test-alert and the menu entry
alert_test() {
    ui_title "ALERT TEST" "Send one test alert through every configured channel"
    ui_kv "Alert file" "$(ui_tilde "$ALERT_FILE")"
    ui_kv "E-mail"     "${ALERT_EMAIL:-not configured}"
    ui_kv "Desktop"    "$ALERT_DESKTOP"
    ui_kv "Send when"  "$ALERT_ON"
    echo
    if ((${DRY_RUN:-0} == 1)); then
        ui_info "DRY RUN: no test alert was sent."
        return 0
    fi
    alert_send TEST "Test alert" "This is a test from AutoVault; nothing is wrong."
    ui_ok "Test alert recorded in $(ui_tilde "$ALERT_FILE")."
    [[ -n "$ALERT_EMAIL" ]] && ui_info "An e-mail was attempted; check the inbox and the log (8  View Activity Logs) for delivery warnings."
    return 0
}
