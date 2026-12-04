#!/usr/bin/env bash
# =============================================================================
#  modules/ui.sh - centralised terminal styling  ("Swiss minimal")
# =============================================================================
#  The ONLY place that knows about colours, glyphs, widths and layout.  Every
#  other module prints through the functions below, so the whole look can be
#  changed here.
#
#  Design rules
#    * restrained greys + three muted status colours (green / amber / red)
#    * no screen clearing, no animation, no boxes - alignment and spacing only
#    * colours switch off automatically when output is redirected (cron.log),
#      when NO_COLOR is set, or with  AUTOVAULT_COLOR=never
#    * widths are measured at every render, so resizing the terminal is safe
#
#  Environment switches
#    AUTOVAULT_COLOR=auto|always|never    (default auto)
#    AUTOVAULT_PROGRESS=auto|off          (default auto: only on a terminal)
#    NO_COLOR=1                           (standard: disables colour)
#    COLUMNS=N                            (override the detected width)
#
#  Needs: nothing.  Uses tput / stty when present, with safe fallbacks.
# =============================================================================

# shellcheck disable=SC2034  # palette and layout globals are read by other modules

UI_MAX_WIDTH=76          # content never gets wider than this
UI_COLS=80 UI_W=76 UI_COMPACT=0 UI_UTF8=0

# ---- Palette (filled by ui_init_colors) --------------------------------------
C_RESET="" C_BOLD="" C_HEAD="" C_TEXT="" C_MUTED="" C_DESC="" C_RULE=""
C_OK="" C_WARN="" C_ERR=""
# legacy names kept so older call sites still work (all mapped to the palette)
C_RED="" C_GREEN="" C_YELLOW="" C_BLUE="" C_CYAN="" C_DIM=""
# ---- Glyphs ------------------------------------------------------------------
G_RULE='-' G_FULL='#' G_EMPTY='.' G_DOT='|' G_ARROW='>' G_ELLIP='...'

# ui_init_colors : decide colour + glyph set once at start-up
ui_init_colors() {
    local mode="${AUTOVAULT_COLOR:-auto}" on=0 n=8 esc=$'\033'
    case "$mode" in
        always) on=1 ;;
        never) on=0 ;;
        *) [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]] && on=1 ;;
    esac
    C_RESET="" C_BOLD="" C_HEAD="" C_TEXT="" C_MUTED="" C_DESC="" C_RULE="" C_OK="" C_WARN="" C_ERR=""

    if ((on)); then
        n=$(tput colors 2> /dev/null) || n=8
        [[ "$n" =~ ^[0-9]+$ ]] || n=8
        if ((n < 256)) && [[ "${TERM:-}" == *256color* || "${COLORTERM:-}" == *truecolor* || "${COLORTERM:-}" == *24bit* ]]; then
            n=256
        fi
        C_RESET="${esc}[0m"
        C_BOLD="${esc}[1m"
        if ((n >= 256)); then
            C_HEAD="${esc}[1;38;5;255m"   # bright white, bold  - headings, numbers
            C_TEXT="${esc}[38;5;252m"     # light grey          - primary text
            C_MUTED="${esc}[38;5;246m"    # mid grey            - labels, secondary
            C_DESC="${esc}[38;5;243m"     # medium grey         - descriptions
            C_RULE="${esc}[38;5;238m"     # dark grey           - separators
            C_OK="${esc}[38;5;108m"       # muted green
            C_WARN="${esc}[38;5;179m"     # soft amber
            C_ERR="${esc}[38;5;167m"      # muted red
        else                              # 8-colour terminals: bold / dim + basic hues
            C_HEAD="${esc}[1m"
            C_MUTED="${esc}[2m"
            C_DESC="${esc}[2m"
            C_RULE="${esc}[2m"
            C_OK="${esc}[32m"
            C_WARN="${esc}[33m"
            C_ERR="${esc}[31m"
        fi
    fi
    C_GREEN=$C_OK C_YELLOW=$C_WARN C_RED=$C_ERR C_DIM=$C_DESC C_CYAN=$C_MUTED C_BLUE=$C_MUTED

    # Unicode only when the locale says UTF-8; otherwise plain ASCII.
    if [[ "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" =~ [Uu][Tt][Ff]-?8 ]]; then
        UI_UTF8=1; G_RULE='─' G_FULL='█' G_EMPTY='░' G_DOT='·' G_ARROW='›' G_ELLIP='…'
    else
        UI_UTF8=0; G_RULE='-' G_FULL='#' G_EMPTY='.' G_DOT='|' G_ARROW='>' G_ELLIP='...'
    fi
}

# ui_measure : (re)measure the terminal.  Called by every screen heading, so a
# resized window is picked up on the next render.  Sets UI_COLS UI_W UI_COMPACT.
ui_measure() {
    local c=""
    if [[ "${COLUMNS:-}" =~ ^[0-9]+$ ]]; then
        c=$COLUMNS
    elif [[ -t 1 ]]; then
        c=$(stty size 2> /dev/null < /dev/tty | awk '{ print $2 }')
        [[ "$c" =~ ^[0-9]+$ ]] || c=$(tput cols 2> /dev/null)
    fi
    [[ "$c" =~ ^[0-9]+$ ]] && ((c > 0)) || c=80
    UI_COLS=$c
    UI_W=$((c - 2))
    ((UI_W > UI_MAX_WIDTH)) && UI_W=$UI_MAX_WIDTH
    ((UI_W < 30)) && UI_W=30
    UI_COMPACT=0
    ((c < 64)) && UI_COMPACT=1
    return 0
}

# ---- Small text helpers ------------------------------------------------------
# ui_clip TEXT MAX : cut at the end with an ellipsis
ui_clip() {
    local s="$1" m="$2"
    ((m < 4)) && m=4
    if ((${#s} > m)); then printf '%s%s' "${s:0:m-${#G_ELLIP}}" "$G_ELLIP"; else printf '%s' "$s"; fi
}

# ui_cliptail TEXT MAX : keep the END (paths read best from the right)
ui_cliptail() {
    local s="$1" m="$2"
    ((m < 4)) && m=4
    if ((${#s} > m)); then printf '%s%s' "$G_ELLIP" "${s: -$((m - ${#G_ELLIP}))}"; else printf '%s' "$s"; fi
}

# ui_tilde PATH : show $HOME as ~
ui_tilde() { if [[ "$1" == "$HOME" ]]; then printf '~'; elif [[ "$1" == "$HOME"/* ]]; then printf '~%s' "${1#"$HOME"}"; else printf '%s' "$1"; fi; }

# ---- Layout primitives -------------------------------------------------------
# ui_rule [width] : thin dark-grey separator (width is optional)
# shellcheck disable=SC2119,SC2120
ui_rule() {
    local w="${1:-$UI_W}" line
    printf -v line '%*s' "$w" ''
    printf '%s%s%s\n' "$C_RULE" "${line// /$G_RULE}" "$C_RESET"
}

# ui_title AREA [description] : page heading shown at the top of every screen
#   AUTOVAULT / BACKUP ENGINE
#   Creating a full backup (tar + gzip)
#   ----------------------------------------------------------
ui_title() {
    ui_measure
    printf '\n%sAUTOVAULT%s %s/%s %s%s%s\n' "$C_MUTED" "$C_RESET" "$C_RULE" "$C_RESET" "$C_HEAD" "$1" "$C_RESET"
    [[ -n "${2:-}" ]] && printf '%s%s%s\n' "$C_DESC" "$(ui_clip "$2" $((UI_COLS - 1)))" "$C_RESET"
    ui_rule
}

# ui_section NAME : small bold label that starts a block of information
ui_section() { printf '\n%s%s%s\n' "$C_HEAD" "$1" "$C_RESET"; }

# ui_kv LABEL VALUE [colour] : aligned "label   value" row
ui_kv() {
    local v="$2" max=$((UI_W - 21))
    ((max < 12)) && max=12
    if ((${#v} > max)); then
        # Too long for one row: put the full value on its own indented line
        # instead of cutting it (a restore path must be copyable in full).
        printf '  %s%s%s\n    %s%s%s\n' "$C_MUTED" "$1" "$C_RESET" "${3:-$C_TEXT}" "$v" "$C_RESET"
        return 0
    fi
    printf '  %s%-17s%s %s%s%s\n' "$C_MUTED" "$1" "$C_RESET" "${3:-$C_TEXT}" "$v" "$C_RESET"
}

# ui_item NUM TITLE [description] : one numbered menu entry
ui_item() {
    local num="$1" title="$2" desc="${3:-}" tw=29
    if [[ -n "$desc" ]] && ((UI_COMPACT == 0 && UI_W >= 64)); then
        printf '  %s%s%s  %s%-*s%s %s%s%s\n' "$C_HEAD" "$num" "$C_RESET" "$C_TEXT" "$tw" "$title" "$C_RESET" \
            "$C_DESC" "$(ui_clip "$desc" $((UI_W - tw - 6)))" "$C_RESET"
    else
        printf '  %s%s%s  %s%s%s\n' "$C_HEAD" "$num" "$C_RESET" "$C_TEXT" "$title" "$C_RESET"
    fi
}

# ---- Status messages (one consistent vocabulary: info / ok / warn / fail) ----
ui_info() { printf '  %s%-5s%s %s\n' "$C_MUTED" info "$C_RESET" "$*"; }
ui_ok()   { printf '  %s%-5s%s %s\n' "$C_OK" ok "$C_RESET" "$*"; }
ui_note() { printf '  %s%s%s\n' "$C_DESC" "$*" "$C_RESET"; }

# warnings and errors go to stderr; colour them only if stderr is a terminal
ui_warn() { _ui_err_line warn "$C_WARN" "$@"; }
ui_err()  { _ui_err_line fail "$C_ERR" "$@"; }
_ui_err_line() {
    local tag="$1" col="$2" r="$C_RESET"
    shift 2
    if [[ ! -t 2 && "${AUTOVAULT_COLOR:-auto}" != always ]]; then col="" r=""; fi
    printf '  %s%-5s%s %s\n' "$col" "$tag" "$r" "$*" >&2
}

# ui_step "[2/5] text" : numbered progress step ("2/5" in grey, then the text)
ui_step() {
    local t="$*"
    if [[ "$t" =~ ^\[([0-9]+/[0-9]+)\]\ (.*)$ ]]; then
        printf '  %s%-5s%s %s%s%s\n' "$C_DESC" "${BASH_REMATCH[1]}" "$C_RESET" "$C_MUTED" "${BASH_REMATCH[2]}" "$C_RESET"
    else
        printf '  %s%-5s%s %s%s%s\n' "$C_DESC" "$G_DOT" "$C_RESET" "$C_MUTED" "$t" "$C_RESET"
    fi
}

# ui_done TEXT : success heading of a result block ("ok  BACKUP COMPLETED")
ui_done() { printf '\n  %s%-5s%s %s%s%s\n\n' "$C_OK" ok "$C_RESET" "$C_HEAD" "$1" "$C_RESET"; }

# ui_result ok|fail LABEL TEXT : verification-style result line
ui_result() {
    local col="$C_OK" fd=1
    [[ "$1" == ok ]] || { col="$C_ERR"; fd=2; }
    if ((fd == 2)) && [[ ! -t 2 && "${AUTOVAULT_COLOR:-auto}" != always ]]; then col=""; fi
    printf '  %s%-9s%s %s\n' "$col" "$2" "$([[ -n "$col" ]] && printf '%s' "$C_RESET")" "$3" >&"$fd"
}

# ui_changeline "  + new   path" : colour a change-list line by its first symbol
ui_changeline() {
    local col="$C_MUTED"
    case "${1#"${1%%[! ]*}"}" in
        +*) col=$C_OK ;;
        '~'*) col=$C_WARN ;;
        -*) col=$C_ERR ;;
    esac
    printf '  %s%s%s\n' "$col" "$1" "$C_RESET"
}

# ---- Prompts and confirmation ------------------------------------------------
# ui_ps "Text[: ]" : prompt string for  read -r -p "$(ui_ps 'Choose')"
ui_ps() {
    local t="${1%: }"
    t="${t%:}"
    printf '\n  %s%s%s %s%s%s ' "$C_MUTED" "$t" "$C_RESET" "$C_HEAD" "$G_ARROW" "$C_RESET"
}

# confirm "question" : 0 only for y / yes.  End-of-input counts as "no".
confirm() {
    local reply
    read -r -p "$(ui_ps "$1 [y/N]")" reply || return 1
    [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}
confirm_action() { confirm "$@"; }

# pause : wait for Enter (only on a real terminal, so scripts never hang)
pause() {
    [[ -t 0 ]] || return 0
    local _
    AV_IN_OP=1        # Ctrl+C here just returns to the menu (see on_interrupt)
    read -r -s -p "$(ui_ps 'Press Enter to return to the menu')" _ || true
    AV_IN_OP=0
    echo
}

# ---- Progress bar (REAL numbers only) ---------------------------------------
#  ui_progress_start lines FILE TOTAL UNIT   count entries tar wrote to FILE
#  ui_progress_start rsync FILE 0 UNIT       parse "to-chk=a/b" from rsync output
#  ui_progress_stop  [complete]              finish the line (100% if complete)
#  Only active on a terminal; in cron / redirected output nothing is drawn.
UI_PROGRESS_PID="" UI_PROGRESS_MODE="" UI_PROGRESS_FILE="" UI_PROGRESS_TOTAL=0 UI_PROGRESS_UNIT="files"
P_DONE=0 P_TOTAL=0

ui_progress_enabled() { [[ -t 1 && "${TERM:-dumb}" != "dumb" && "${AUTOVAULT_PROGRESS:-auto}" != off ]]; }

# ui_progress_measure : sets P_DONE / P_TOTAL from the progress source
ui_progress_measure() {
    local l
    P_DONE=0
    P_TOTAL=$UI_PROGRESS_TOTAL
    if [[ "$UI_PROGRESS_MODE" == lines ]]; then
        # tar lists a file when it STARTS it, so the last listed file is still
        # in progress: count only the ones before it (final 100% comes from stop).
        P_DONE=$(awk '!/\/$/ { n++ } END { print (n > 0 ? n - 1 : 0) }' "$UI_PROGRESS_FILE" 2> /dev/null)
    else
        l=$(tr '\r' '\n' < "$UI_PROGRESS_FILE" 2> /dev/null | tail -n 1)
        if [[ "$l" =~ to-chk=([0-9]+)/([0-9]+) ]]; then
            P_TOTAL=${BASH_REMATCH[2]}
            P_DONE=$((P_TOTAL - BASH_REMATCH[1]))
        fi
    fi
    [[ "$P_DONE" =~ ^[0-9]+$ ]] || P_DONE=0
    ((P_TOTAL > 0 && P_DONE > P_TOTAL)) && P_DONE=$P_TOTAL
    return 0
}

# ui_progress_draw DONE TOTAL UNIT : one in-place line  "Progress [####....] 68%  248 / 365 files"
ui_progress_draw() {
    local done="$1" total="$2" unit="$3" pct=0 cnt bw fill bar emp
    ((total > 0)) && pct=$((done * 100 / total))
    cnt="$done / $total $unit"
    bw=$((UI_W - 2 - 10 - 2 - 5 - 2 - ${#cnt}))
    if ((UI_COMPACT)); then cnt=""; bw=$((UI_W - 2 - 10 - 2 - 5)); fi
    ((bw < 8)) && bw=8
    ((bw > 40)) && bw=40
    fill=$((bw * pct / 100))
    printf -v bar '%*s' "$fill" ''
    printf -v emp '%*s' "$((bw - fill))" ''
    printf '\r  %s%-10s%s%s%s%s%s%s%s %3d%%  %s%s%s\033[K' \
        "$C_MUTED" Progress "$C_RULE" "[" "$C_HEAD" "${bar// /$G_FULL}" "$C_RULE" "${emp// /$G_EMPTY}]" "$C_RESET" \
        "$pct" "$C_DESC" "$cnt" "$C_RESET"
}

ui_progress_start() {
    UI_PROGRESS_MODE="$1" UI_PROGRESS_FILE="$2" UI_PROGRESS_TOTAL="${3:-0}" UI_PROGRESS_UNIT="${4:-files}"
    ui_progress_enabled || return 0
    ui_measure
    (
        while :; do
            ui_progress_measure
            ui_progress_draw "$P_DONE" "$P_TOTAL" "$UI_PROGRESS_UNIT"
            sleep 0.2
        done
    ) &
    UI_PROGRESS_PID=$!
}

ui_progress_stop() {
    [[ -n "$UI_PROGRESS_PID" ]] || return 0
    { kill "$UI_PROGRESS_PID" && wait "$UI_PROGRESS_PID"; } 2> /dev/null
    UI_PROGRESS_PID=""
    ui_progress_measure
    [[ "${1:-}" == complete ]] && P_DONE=$P_TOTAL
    ui_progress_draw "$P_DONE" "$P_TOTAL" "$UI_PROGRESS_UNIT"
    printf '\n'
}

# ---- Branding ----------------------------------------------------------------
# ui_logo VERSION : letter-spaced wordmark, version right-aligned
ui_logo() {
    local ver="v$1" word="A U T O V A U L T" pad
    ui_measure
    pad=$((UI_W - 2 - ${#word} - ${#ver}))
    ((pad < 2)) && pad=2
    printf '\n  %s%s%s%*s%s%s%s\n' "$C_HEAD" "$word" "$C_RESET" "$pad" '' "$C_MUTED" "$ver" "$C_RESET"
    printf '  %s%s%s\n' "$C_DESC" "$(ui_clip "Automated backup, integrity verification and recovery for Linux" $((UI_COLS - 3)))" "$C_RESET"
}

# ui_footer VERSION : subtle project identification
ui_footer() {
    echo
    ui_rule
    if ((UI_COMPACT || UI_W < 74)); then
        printf '  %sAutoVault v%s %s CSET-213%s\n  %sLinux & Shell Programming %s Bennett University%s\n' \
            "$C_DESC" "$1" "$G_DOT" "$C_RESET" "$C_DESC" "$G_DOT" "$C_RESET"
    else
        printf '  %sAutoVault v%s %s CSET-213 %s Linux & Shell Programming %s Bennett University%s\n' \
            "$C_DESC" "$1" "$G_DOT" "$G_DOT" "$G_DOT" "$C_RESET"
    fi
}
