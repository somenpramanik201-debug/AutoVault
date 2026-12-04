#!/usr/bin/env bash
# =============================================================================
#  modules/config.sh - safe configuration loader and validator
# =============================================================================
#  Provides : config_set_defaults, config_load FILE, config_validate
#  Reads    : config/autovault.conf (or the file given with --config)
#  Used by  : autovault.sh (once, at start-up).   Needs: utils.sh
#
#  WHY A PARSER INSTEAD OF "source autovault.conf"?
#  `source` executes every line, so a tampered config could run arbitrary
#  commands.  Here each line must look like KEY="value"; only known keys are
#  accepted, and only $HOME / $AUTOVAULT_HOME are expanded.  No eval is used.
# =============================================================================

# shellcheck disable=SC2034  # these globals are consumed by the other modules

CONFIG_KEYS=(SOURCE_DIR BACKUP_DIR CHECKSUM_DIR RESTORE_DIR LOG_FILE CRON_LOG
             CATALOGUE_FILE RETENTION_DAYS COMPRESSION COMPRESSION_LEVEL
             CRON_SCHEDULE SCHEDULED_BACKUP_TYPE AUTO_CLEANUP
             REMOTE_TARGET REMOTE_SYNC REMOTE_SSH_PORT
             ALERT_ON ALERT_EMAIL ALERT_DESKTOP ALERT_FILE
             DRILL_FILES DRILL_AFTER_BACKUP RESCUE_KIT)

config_set_defaults() {
    SOURCE_DIR="$HOME/Documents"
    BACKUP_DIR="$AUTOVAULT_HOME/backups"
    CHECKSUM_DIR="$AUTOVAULT_HOME/checksums"
    RESTORE_DIR="$AUTOVAULT_HOME/restore"
    LOG_FILE="$AUTOVAULT_HOME/logs/autovault.log"
    CRON_LOG=""
    CATALOGUE_FILE=""
    RETENTION_DAYS=7
    COMPRESSION="gzip"
    COMPRESSION_LEVEL=6
    CRON_SCHEDULE="0 20 * * *"
    SCHEDULED_BACKUP_TYPE="full"
    AUTO_CLEANUP="yes"
    REMOTE_TARGET=""          # empty = remote copy disabled
    REMOTE_SYNC="no"          # yes = copy to REMOTE_TARGET after every scheduled backup
    REMOTE_SSH_PORT=""
    ALERT_ON="failure"        # failure | always | never
    ALERT_EMAIL=""
    ALERT_DESKTOP="no"
    ALERT_FILE=""             # default: <log dir>/alerts.log
    DRILL_FILES=5             # files restored per restore drill
    DRILL_AFTER_BACKUP="no"   # yes = run a drill after every scheduled backup
    RESCUE_KIT="yes"          # keep recover.sh + instructions next to the backups
}

# config_expand VALUE : expand the whitelisted variables and a leading ~/
config_expand() {
    local v="$1"
    v="${v//\$\{HOME\}/$HOME}"
    v="${v//\$HOME/$HOME}"
    v="${v//\$\{AUTOVAULT_HOME\}/$AUTOVAULT_HOME}"
    v="${v//\$AUTOVAULT_HOME/$AUTOVAULT_HOME}"
    # shellcheck disable=SC2088  # intentional: we match a LITERAL leading ~/ typed in the config
    [[ "${v:0:2}" == '~/' ]] && v="$HOME/${v:2}"
    printf '%s' "$v"
}

# config_load FILE : parse KEY=VALUE lines into global variables
config_load() {
    local file="$1" line n=0 key val k known
    # Accepts:  KEY="quoted value"   or   KEY=bare   (+ optional trailing comment)
    local re_kv='^[[:space:]]*([A-Z][A-Z0-9_]*)=("([^"]*)"|([^[:space:]#"]*))[[:space:]]*(#.*)?$'
    local re_skip='^[[:space:]]*(#.*)?$'

    if [[ ! -f "$file" || ! -r "$file" ]]; then
        ui_err "Configuration file not found or not readable: $file"
        return "$EX_NOTFOUND"
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        [[ "$line" =~ $re_skip ]] && continue
        if [[ ! "$line" =~ $re_kv ]]; then
            ui_err "$file: line $n is not a valid KEY=\"value\" setting: $line"
            return "$EX_USAGE"
        fi
        key="${BASH_REMATCH[1]}"
        if [[ "${BASH_REMATCH[2]}" == \"* ]]; then val="${BASH_REMATCH[3]}"; else val="${BASH_REMATCH[4]}"; fi

        known=0
        for k in "${CONFIG_KEYS[@]}"; do [[ "$k" == "$key" ]] && known=1; done
        if ((known == 0)); then
            ui_err "$file: line $n: unknown setting '$key'"
            return "$EX_USAGE"
        fi
        # printf -v assigns to the variable named in $key (validated above)
        printf -v "$key" '%s' "$(config_expand "$val")"
    done < "$file"
    return 0
}

# config_validate : sanity-check values, fill derived defaults, make paths absolute
config_validate() {
    local var
    # 1. paths: non-empty, no catalogue-breaking characters, absolute
    for var in SOURCE_DIR BACKUP_DIR CHECKSUM_DIR RESTORE_DIR LOG_FILE; do
        if [[ -z "${!var}" ]]; then
            ui_err "Configuration error: $var must not be empty."
            return "$EX_USAGE"
        fi
        if has_unsafe_chars "${!var}"; then
            ui_err "Configuration error: $var contains an unsupported character (| % or newline)."
            return "$EX_USAGE"
        fi
        [[ "${!var}" == /* ]] || printf -v "$var" '%s' "$AUTOVAULT_HOME/${!var}"
        printf -v "$var" '%s' "$(realpath -m -- "${!var}")"
    done
    [[ -n "$CATALOGUE_FILE" ]] || CATALOGUE_FILE="$BACKUP_DIR/catalogue.db"
    [[ -n "$CRON_LOG" ]] || CRON_LOG="${LOG_FILE%/*}/cron.log"
    [[ -n "$ALERT_FILE" ]] || ALERT_FILE="${LOG_FILE%/*}/alerts.log"
    for var in CATALOGUE_FILE CRON_LOG ALERT_FILE; do
        has_unsafe_chars "${!var}" && { ui_err "Configuration error: $var contains an unsupported character."; return "$EX_USAGE"; }
        [[ "${!var}" == /* ]] || printf -v "$var" '%s' "$AUTOVAULT_HOME/${!var}"
        printf -v "$var" '%s' "$(realpath -m -- "${!var}")"
    done

    # 2. numbers
    if [[ ! "$RETENTION_DAYS" =~ ^[0-9]+$ ]] || ((10#$RETENTION_DAYS < 1 || 10#$RETENTION_DAYS > 3650)); then
        ui_err "Configuration error: RETENTION_DAYS must be a whole number from 1 to 3650 (got '$RETENTION_DAYS')."
        return "$EX_USAGE"
    fi
    RETENTION_DAYS=$((10#$RETENTION_DAYS))
    if [[ ! "$COMPRESSION_LEVEL" =~ ^[1-9]$ ]]; then
        ui_err "Configuration error: COMPRESSION_LEVEL must be 1-9 (got '$COMPRESSION_LEVEL')."
        return "$EX_USAGE"
    fi

    # 3. enumerations
    case "$COMPRESSION" in gzip | none) ;; *)
        ui_err "Configuration error: COMPRESSION must be 'gzip' or 'none' (got '$COMPRESSION')."
        return "$EX_USAGE" ;;
    esac
    case "$SCHEDULED_BACKUP_TYPE" in full | incremental) ;; *)
        ui_err "Configuration error: SCHEDULED_BACKUP_TYPE must be 'full' or 'incremental'."
        return "$EX_USAGE" ;;
    esac
    case "$AUTO_CLEANUP" in yes | no) ;; *)
        ui_err "Configuration error: AUTO_CLEANUP must be 'yes' or 'no'."
        return "$EX_USAGE" ;;
    esac

    case "$REMOTE_SYNC" in yes | no) ;; *)
        ui_err "Configuration error: REMOTE_SYNC must be 'yes' or 'no'."
        return "$EX_USAGE" ;;
    esac
    # a target may only contain safe characters and must not start with '-' (option injection)
    if [[ -n "$REMOTE_TARGET" ]] && [[ ! "$REMOTE_TARGET" =~ ^[A-Za-z0-9_./@:+~,-]+$ || "$REMOTE_TARGET" == -* ]]; then
        ui_err "Configuration error: REMOTE_TARGET '$REMOTE_TARGET' has unsupported characters (use user@host:/path or /local/path)."
        return "$EX_USAGE"
    fi
    if [[ "$REMOTE_SYNC" == yes && -z "$REMOTE_TARGET" ]]; then
        ui_err "Configuration error: REMOTE_SYNC=yes needs a REMOTE_TARGET."
        return "$EX_USAGE"
    fi
    if [[ -n "$REMOTE_SSH_PORT" ]] && { [[ ! "$REMOTE_SSH_PORT" =~ ^[0-9]{1,5}$ ]] || ((10#$REMOTE_SSH_PORT < 1 || 10#$REMOTE_SSH_PORT > 65535)); }; then
        ui_err "Configuration error: REMOTE_SSH_PORT must be 1-65535 (got '$REMOTE_SSH_PORT')."
        return "$EX_USAGE"
    fi
    case "$ALERT_ON" in failure | always | never) ;; *)
        ui_err "Configuration error: ALERT_ON must be 'failure', 'always' or 'never'."
        return "$EX_USAGE" ;;
    esac
    case "$ALERT_DESKTOP" in yes | no) ;; *)
        ui_err "Configuration error: ALERT_DESKTOP must be 'yes' or 'no'."
        return "$EX_USAGE" ;;
    esac
    if [[ -n "$ALERT_EMAIL" && ! "$ALERT_EMAIL" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
        ui_err "Configuration error: ALERT_EMAIL '$ALERT_EMAIL' is not a valid e-mail address."
        return "$EX_USAGE"
    fi

    if [[ ! "$DRILL_FILES" =~ ^[0-9]+$ ]] || ((10#$DRILL_FILES < 1 || 10#$DRILL_FILES > 200)); then
        ui_err "Configuration error: DRILL_FILES must be 1-200 (got '$DRILL_FILES')."
        return "$EX_USAGE"
    fi
    DRILL_FILES=$((10#$DRILL_FILES))
    case "$DRILL_AFTER_BACKUP" in yes | no) ;; *)
        ui_err "Configuration error: DRILL_AFTER_BACKUP must be 'yes' or 'no'."
        return "$EX_USAGE" ;;
    esac
    case "$RESCUE_KIT" in yes | no) ;; *)
        ui_err "Configuration error: RESCUE_KIT must be 'yes' or 'no'."
        return "$EX_USAGE" ;;
    esac

    # 4. cron expression (checked again when installing)
    if ! scheduler_valid_expr "$CRON_SCHEDULE"; then
        ui_err "Configuration error: CRON_SCHEDULE '$CRON_SCHEDULE' is not a valid 5-field cron expression."
        return "$EX_USAGE"
    fi
    return 0
}
