#!/usr/bin/env bash
# =============================================================================
#  modules/health.sh - Vault Health score (0-100)
# =============================================================================
#  Reads   : catalogue, ledger (chain + head), logs/last_drill.txt, the log,
#            the crontab, the rescue kit, a LOCAL remote target (presence only)
#  Writes  : NOTHING (no lock, no log line, no file; safe to call at any time)
#  Used by : autovault.sh (--health, dashboard row, verify menu 'health')
#  Needs   : utils.sh ui.sh catalogue.sh ledger.sh drill.sh
#
#  The score is a transparent checklist of seven things that decide whether a
#  backup will really save you.  Every point comes from something that was
#  observed on disk just now, never from a guess:
#
#     Freshness     25  how old is the newest backup
#     Integrity     20  share of backups whose last SHA-256 check passed
#     Restore proof 15  has a restore drill passed recently (see drill.sh)
#     History       15  hash-chained history intact and equal to the catalogue
#     Second copy   15  a copy exists somewhere else (3-2-1 rule)
#     Schedule       5  the cron job is installed
#     Rescue kit     5  recover.sh + instructions are present and current
#
#  CRITICAL findings (a failed integrity check, damaged history, a failed
#  drill) force the grade to AT RISK and make --health exit with code 5,
#  whatever the number says.
#
#  Honest limits: the score measures habits and evidence, not certainty.  It
#  does not re-hash backups (that is --verify / --audit), does not open an ssh
#  connection (a remote copy is judged from the log), and the weights are
#  fixed here, not scientific.
# =============================================================================

HEALTH_ROWS=()          # "label|points|max|note|tip"
HEALTH_SCORE=0
HEALTH_CRIT=()          # one sentence per critical finding
HEALTH_GRADE=""

# _health_add LABEL POINTS MAX NOTE [TIP]
_health_add() {
    HEALTH_ROWS+=("$1|$2|$3|$4|${5:-}")
    HEALTH_SCORE=$((HEALTH_SCORE + $2))
}

# _health_age SECONDS : "5 minutes", "3 hours", "2 days"
_health_age() {
    local s=$1
    ((s < 0)) && s=0
    if ((s < 3600)); then printf '%d min' $((s / 60))
    elif ((s < 172800)); then printf '%d h' $((s / 3600))
    else printf '%d days' $((s / 86400)); fi
}

# _health_ledger : read-only version of the audit's chain + head + catalogue
# check.  Prints "ok N" | "none" | "bad REASON".  (ledger_audit is untouched;
# it prints, logs, alerts and may repair the head file, which a score must not.)
_health_ledger() {
    local f head line seq epoch ev id name art p h prev="$LEDGER_GENESIS" exp=1 n=0 hseq hhash cid cname
    local -A live=()
    f=$(ledger_file); head=$(ledger_head_file)
    if [[ ! -s "$f" ]]; then
        if [[ -s "$head" ]]; then echo "bad the history file was deleted"; else echo none; fi
        return 0
    fi
    while IFS= read -r line; do
        IFS='|' read -r seq epoch ev id name art p h <<< "$line"
        n=$((n + 1))
        [[ "$seq" == "$exp" ]] || { echo "bad entry $n: removed or inserted"; return 0; }
        [[ "$p" == "$prev" ]] || { echo "bad entry $seq: wrong predecessor"; return 0; }
        [[ "$(ledger_hash "$p" "$seq" "$epoch" "$ev" "$id" "$name" "$art")" == "$h" ]] || { echo "bad entry $seq was edited"; return 0; }
        case "$ev" in
            CREATE | ADOPT) live[$id]="$name" ;;
            DELETE) unset "live[$id]" ;;
        esac
        prev="$h"; exp=$((exp + 1))
    done < "$f"
    if [[ -f "$head" ]]; then
        read -r hseq hhash < "$head"
        [[ "$hseq" =~ ^[0-9]+$ ]] || hseq=0
        if ((hseq > n)); then echo "bad the history was truncated"; return 0; fi
        if ((hseq == n)) && [[ "$hhash" != "$prev" ]]; then echo "bad newest entry differs from saved head"; return 0; fi
    fi
    while IFS='|' read -r cid _ cname _; do
        [[ "${live[$cid]:-}" == "$cname" ]] || { echo "bad backup #$cid is not in the history"; return 0; }
        unset "live[$cid]"
    done < <(awk -F'|' '!/^#/ && NF >= 11 { print $1 "|" $2 "|" $3 "|" }' "$CATALOGUE_FILE")
    ((${#live[@]} == 0)) || { echo "bad catalogue lost a recorded backup"; return 0; }
    echo "ok $n"
}

# health_compute : fill HEALTH_ROWS / HEALTH_SCORE / HEALTH_CRIT / HEALTH_GRADE
health_compute() {
    local now total newest_epoch newest_name newest_id age pts ver_ok ver_bad
    local dl d_epoch d_res d_ok d_total led lstate cron_ok=0 note tip base t line ts
    HEALTH_ROWS=(); HEALTH_SCORE=0; HEALTH_CRIT=(); HEALTH_GRADE=""
    now=$(date +%s)
    total=$(cat_count)
    newest_id=$(cat_latest)
    newest_epoch=""; newest_name=""
    if [[ -n "$newest_id" ]]; then newest_epoch=$(cat_field "$newest_id" 4); newest_name=$(cat_field "$newest_id" 3); fi
    [[ "$newest_epoch" =~ ^[0-9]+$ ]] || newest_epoch=""

    # 1. freshness (25)
    if [[ -z "$newest_epoch" ]]; then
        _health_add "Freshness" 0 25 "no backup exists yet" "Run a backup: ./autovault.sh --full"
    else
        age=$((now - newest_epoch))
        if ((age <= 93600)); then pts=25          # up to 26 h: a daily backup is on time
        elif ((age <= 259200)); then pts=18       # up to 3 days
        elif ((age <= 604800)); then pts=10       # up to 7 days
        elif ((age <= 1209600)); then pts=4       # up to 14 days
        else pts=0; fi
        tip=""
        ((pts < 25)) && tip="Back up more often, or install the schedule (menu 7)"
        _health_add "Freshness" "$pts" 25 "newest backup is $(_health_age "$age") old" "$tip"
    fi

    # 2. integrity (20): the VERIFY column of the catalogue
    if ((total == 0)); then
        _health_add "Integrity" 0 20 "nothing to check yet" ""
    else
        ver_ok=$(awk -F'|' '!/^#/ && NF >= 11 && $10 == "VERIFIED"' "$CATALOGUE_FILE" | wc -l)
        ver_bad=$(awk -F'|' '!/^#/ && NF >= 11 && $10 == "FAILED"' "$CATALOGUE_FILE" | wc -l)
        if ((ver_bad > 0)); then
            _health_add "Integrity" 0 20 "$ver_bad backup(s) FAILED their SHA-256 check" "Investigate with ./autovault.sh --verify all"
            HEALTH_CRIT+=("$ver_bad backup(s) failed the integrity check")
        else
            pts=$((20 * ver_ok / total)); tip=""
            ((pts < 20)) && tip="Verify the rest: ./autovault.sh --verify all"
            _health_add "Integrity" "$pts" 20 "$ver_ok of $total backups verified" "$tip"
        fi
    fi

    # 3. restore proof (15): last drill
    dl=$(drill_state_file)
    if [[ -s "$dl" ]]; then
        IFS='|' read -r d_epoch _ d_res d_ok d_total _ < "$dl"
        [[ "$d_epoch" =~ ^[0-9]+$ ]] || d_epoch=0
        age=$((now - d_epoch))
        if [[ "$d_res" == PASSED ]]; then
            if ((age <= 2592000)); then
                _health_add "Restore proof" 15 15 "drill passed $(_health_age "$age") ago ($d_ok/$d_total files)" ""
            else
                _health_add "Restore proof" 8 15 "last passed drill is $(_health_age "$age") old" "Repeat it: ./autovault.sh --drill"
            fi
        else
            _health_add "Restore proof" 0 15 "the last drill FAILED ($(_health_age "$age") ago)" "See ./autovault.sh --drill"
            HEALTH_CRIT+=("the last restore drill failed")
        fi
    else
        _health_add "Restore proof" 0 15 "no restore drill has been run" "Prove a restore works: ./autovault.sh --drill"
    fi

    # 4. history (15)
    if ((total == 0)); then
        _health_add "History" 0 15 "no backups to record yet" ""
    else
        led=$(_health_ledger); lstate=${led%% *}
        case "$lstate" in
            ok) _health_add "History" 15 15 "${led#ok } $([[ "${led#ok }" == 1 ]] && echo entry || echo entries), chain intact" "" ;;
            none) _health_add "History" 0 15 "not recorded yet" "Start the tamper-evident history: ./autovault.sh --audit" ;;
            *) _health_add "History" 0 15 "TAMPERING: ${led#bad }" "Run ./autovault.sh --audit for details"
                HEALTH_CRIT+=("the backup history is damaged (${led#bad })") ;;
        esac
    fi

    # 5. second copy (15): 5 for configuring it, 10 for evidence that the newest backup arrived
    if [[ -z "${REMOTE_TARGET:-}" ]]; then
        _health_add "Second copy" 0 15 "no REMOTE_TARGET configured" "Set REMOTE_TARGET (USB, NAS or user@host:/path), then --sync-remote"
    else
        pts=5; note="configured, no proof newest backup arrived"; tip="Run ./autovault.sh --sync-remote"
        t="$REMOTE_TARGET"
        if [[ "$t" =~ ^[^/]+: ]]; then
            # ssh: never connect from a score; trust the log of the last successful copy
            line=$(grep -F '[SUCCESS] Remote copy completed' "$LOG_FILE" 2> /dev/null | tail -n 1)
            if [[ -n "$line" && -n "$newest_epoch" ]]; then
                ts=$(date -d "${line:1:19}" +%s 2> /dev/null || echo 0)
                if ((ts >= newest_epoch)); then pts=15; note="copied by ssh $(_health_age $((now - ts))) ago (per log)"; tip=""; fi
            fi
        else
            [[ "$t" == /* ]] || t="$AUTOVAULT_HOME/$t"
            base=$(realpath -m -- "$t")
            if [[ -n "$newest_name" && -e "$base/backups/$newest_name" && -f "$base/checksums/$newest_name.sha256" ]]; then
                pts=15; note="newest backup is present at the target"; tip=""
            fi
        fi
        _health_add "Second copy" "$pts" 15 "$note" "$tip"
    fi

    # 6. schedule (5)
    if command -v crontab > /dev/null 2>&1 \
        && crontab -l 2> /dev/null | awk -v tag="$CRON_TAG" 'index($0, tag) > 0 && $0 !~ /^[ \t]*#/ { f = 1 } END { exit !f }'; then
        cron_ok=1
    fi
    if ((cron_ok == 1)); then
        _health_add "Schedule" 5 5 "automatic backup is installed in cron" ""
    else
        _health_add "Schedule" 0 5 "no automatic backup in your crontab" "Install the schedule: menu 7 or ./autovault.sh --install-cron"
    fi

    # 7. rescue kit (5)
    if [[ "${RESCUE_KIT:-yes}" != yes ]]; then
        _health_add "Rescue kit" 0 5 "switched off (RESCUE_KIT=no)" "Set RESCUE_KIT=yes"
    elif [[ -x "$BACKUP_DIR/RESCUE/recover.sh" && -s "$BACKUP_DIR/RESCUE/README_RECOVERY.txt" ]]; then
        if [[ -z "$newest_name" ]] || grep -qF -- "$newest_name" "$BACKUP_DIR/RESCUE/BACKUP_INDEX.txt" 2> /dev/null; then
            _health_add "Rescue kit" 5 5 "recover.sh present, index is current" ""
        else
            _health_add "Rescue kit" 3 5 "present, index out of date" "Refresh it: ./autovault.sh --rescue-kit"
        fi
    else
        _health_add "Rescue kit" 0 5 "recover.sh / instructions not found" "Write it: ./autovault.sh --rescue-kit"
    fi

    if ((${#HEALTH_CRIT[@]} > 0)); then HEALTH_GRADE="AT RISK"
    elif ((HEALTH_SCORE >= 90)); then HEALTH_GRADE="EXCELLENT"
    elif ((HEALTH_SCORE >= 75)); then HEALTH_GRADE="GOOD"
    elif ((HEALTH_SCORE >= 50)); then HEALTH_GRADE="FAIR"
    else HEALTH_GRADE="AT RISK"; fi
}

# health_color : palette colour of the grade
health_color() {
    case "$HEALTH_GRADE" in
        EXCELLENT | GOOD) printf '%s' "$C_OK" ;;
        FAIR) printf '%s' "$C_WARN" ;;
        *) printf '%s' "$C_ERR" ;;
    esac
}

# health_line : dashboard text ("86 / 100  GOOD")
health_line() {
    local extra=""
    ((${#HEALTH_CRIT[@]} > 0)) && extra="  see --health"
    printf '%d / 100  %s%s' "$HEALTH_SCORE" "$HEALTH_GRADE" "$extra"
}

# health_report : --health and the verify-menu word 'health'
#   exit 0 = no critical finding, EX_INTEGRITY = at least one critical finding
health_report() {
    local row label pts max note tip col bar n cells=30 c
    ui_title "VAULT HEALTH" "One score for how safe your data really is"
    cat_init
    health_compute
    col=$(health_color)
    ui_kv "Score" "$HEALTH_SCORE / 100  $HEALTH_GRADE" "$col"
    n=$((HEALTH_SCORE * cells / 100))
    bar=""
    for ((c = 0; c < cells; c++)); do
        if ((c < n)); then bar+="$G_FULL"; else bar+="$G_EMPTY"; fi
    done
    printf '  %s%-17s%s %s%s%s\n' "$C_MUTED" "" "$C_RESET" "$col" "$bar" "$C_RESET"
    ui_section "BREAKDOWN"
    for row in "${HEALTH_ROWS[@]}"; do
        IFS='|' read -r label pts max note tip <<< "$row"
        if ((pts == max)); then col="$C_OK"; elif ((pts * 2 >= max)); then col="$C_WARN"; else col="$C_ERR"; fi
        ui_kv "$label" "$(printf '%2d / %-2d  %s' "$pts" "$max" "$note")" "$col"
    done
    if ((${#HEALTH_CRIT[@]} > 0)); then
        ui_section "CRITICAL"
        for row in "${HEALTH_CRIT[@]}"; do ui_err "$row"; done
    fi
    n=0
    for row in "${HEALTH_ROWS[@]}"; do
        IFS='|' read -r label pts max note tip <<< "$row"
        [[ -n "$tip" ]] || continue
        if ((n == 0)); then ui_section "HOW TO IMPROVE"; fi
        n=$((n + 1))
        ui_note "$n  $tip"
    done
    echo
    ui_note "A checklist of evidence, not a guarantee. It does not re-hash"
    ui_note "backups (--verify / --audit do) and never connects to a remote host."
    ((${#HEALTH_CRIT[@]} == 0)) || return "$EX_INTEGRITY"
    return 0
}
