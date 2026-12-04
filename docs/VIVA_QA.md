# AutoVault – Viva Preparation (questions, model answers, code references)

Answers use the real implementation. File names in `code font` tell you where to point if the examiner says "show me".

---
## A. Project overview and design

**Q1. Explain AutoVault in one minute.**
A modular Bash backup and disaster-recovery tool. `autovault.sh` shows a 9-option menu (or runs a command-line action for cron). Modules create full (`tar`+`gzip`) and incremental (`rsync` hard-link) backups, checksum them with SHA-256, list them from a catalogue, restore them safely, delete expired ones by a retention policy, install a cron job and log everything.

**Q2. Why modules and not one big script?** Each Linux/Shell concept is visible and testable on its own; lower modules (`utils`, `logger`, `catalogue`) never call higher ones; the same function (e.g. `verify_backup`) is reused by the menu, by `--backup` and by `restore.sh`.

**Q3. Which modules did you add to the proposed structure, and why?** `utils.sh` (shared helpers), `config.sh` (safe config parser) and `catalogue.sh` (metadata + listing). They remove duplicated code and implement features the guide required (catalogue, validation) without a database.

**Q4. Why a catalogue file instead of parsing file names?** A file name cannot hold the parent snapshot, verification status, source path or new-data size, and parsing names is fragile. The catalogue (`backups/catalogue.db`, pipe-delimited) is read with `awk -F'|'`. Failed backups are never written to it.

**Q5. What is the difference between a full and an incremental backup here?** Full = one compressed archive of everything. Incremental = a snapshot directory made with `rsync --link-dest`: only new/changed files take space; unchanged files are hard links to the previous snapshot; deleted files are absent. Each run is recorded with a `PARENT`.

**Q6. Why not just `rsync` a copy and call it incremental?** That is synchronisation: it overwrites the previous state, so you cannot restore yesterday's version and a failed run can damage the only copy. Snapshots keep history and never modify the previous snapshot.

**Q7. How does the incremental chain work, exactly?** `rsync -a --link-dest=<previous> source/ tmp/`. rsync compares size/time/permissions with the previous snapshot: equal → hard link (same inode, no data copied); different → copy; missing in source → not created. Then the temp directory is renamed to `incr_<time>`. First run has no parent → *baseline*. Chain example `#2 → #3 → #4`.

**Q8. How do you restore an incremental backup? Do you need to replay the chain?** No – every snapshot is complete because of the hard links. `restore_backup` verifies it, prints the chain (`restore_show_chain`), copies it with `rsync -a`, then runs `sha256sum --check` of every restored file against the manifest. Deleting an old snapshot does not break a newer one (an inode lives while any link exists).

**Q9. Storage implications?** About one full copy plus changed data. The listing shows `size (+new data)`; snapshots are uncompressed (hard links need real files), full backups are compressed. Caveat: a corrupted shared file damages every snapshot that links it – checksums detect it, but you need a second copy to repair.

**Q10. What did you change compared with the guide, and why?** (a) retention from the catalogue instead of `find -mtime -delete`; (b) `tar -C parent basename` so archives are relocatable; (c) restore validates contents (tar-slip); (d) a pipeline status check so a `gzip` failure is not reported as success; (e) config parsed, not `source`d. Full table: `ARCHITECTURE.md` §3.

---
## B. Linux fundamentals

**Q11. File permissions – read `-rwxr-xr--`.** Owner rwx, group r-x, others r--; octal 754. Scripts need the execute bit (`chmod +x`). `umask 077` in `autovault.sh` makes new files 600 and directories 700 so backups are private; `tar -p` / `rsync -a` preserve original permissions on restore.

**Q12. What is a hard link vs a symbolic link?** A hard link is another directory entry for the same inode (same data, same permissions, cannot cross file systems, survives deletion of the other name). A symlink is a small file containing a path. AutoVault's snapshots use hard links; `ls -li` shows the shared inode.

**Q13. What is an inode?** The structure holding a file's metadata and data pointers; names are entries pointing to inodes. Link count = number of names.

**Q14. What does `mv` do within one filesystem?** An atomic rename – the file appears complete or not at all. That is why backups are written to `.tmp_*` first and renamed at the end.

**Q15. Why is no `sudo` needed?** AutoVault only reads the user's own source and writes to the user's `~/autovault`. Only starting the cron service needs root, once.

**Q16. What does `df -Pk` / `du -sk` do in your code?** `free_kb` reads available KiB of the destination; `du -sk` sizes the source; `backup_preflight` refuses to start if free space < source size.

---
## C. Bash scripting concepts (with where they appear)

**Q17. Variables and quoting.** `name="$value"`; double quotes stop word-splitting, so `"$SOURCE_DIR"` works with spaces (Test 21). Config values are global variables set by `config_load` with `printf -v "$key"` (key checked against a whitelist).

**Q18. Special parameters.** `$?` exit status of the last command (`rc=$?`), `$#` argument count (`while (($# > 0))` in `parse_args`), `$@` all arguments (`"$@"` forwarded), `$0`, `$1…`, `${BASH_SOURCE[0]}` path of the script (used to find `AUTOVAULT_HOME`), `${PIPESTATUS[@]}` exit codes of every command in a pipe.

**Q19. Parameter expansion examples.** `${var:-default}`, `${path##*/}` basename, `${path%/*}` dirname, `${v//old/new}` replace all (config expansion), `${v:2}` substring, `${#array[@]}` length.

**Q20. Functions.** `name() { ...; return N; }`; arguments `$1…`; `local` variables; return status 0-255. Example: `verify_backup ID` returns 0 / 5 / 6. Output is printed, status is returned; to capture output use `$(...)`.

**Q21. Conditionals.** `if/elif/else`, `case` (menu dispatch in `main_menu`, option parsing), `[[ ... ]]` (pattern and regex matching `=~`), `(( ... ))` arithmetic. `[[` vs `[`: `[[` is a Bash keyword, no word-splitting, supports `&&`, `=~`, patterns.

**Q22. Loops.** `while true; do … done` (menu loop), `while IFS= read -r line` (reading files/process substitution), `for cmd in "$@"` (dependency check), C-style arithmetic loops `((guard++ < 10000))` (chain walk). `break`/`continue` leave/skip.

**Q23. Arrays.** Indexed (`missing+=("$cmd")`, `CORE_DEPS=(tar gzip …)`) and associative (`declare -A cand`) – the retention planner stores candidate/parent/newest data in associative arrays.

**Q24. Pipes and redirection.** `cmd1 | cmd2` connects stdout→stdin (`tar -cf - … | gzip > file`); `>` overwrite, `>>` append (log), `2>` stderr, `2>&1` merge (cron line), `< file`, `<(cmd)` process substitution, `> /dev/null` discard. Log writes use `>>` in `log_msg`.

**Q25. Exit codes – what and why?** 0 success, non-zero failure; AutoVault defines named codes (2 usage, 3 dependency, 4 permission, 5 integrity, 6 not found, 130 Ctrl+C) in `utils.sh` so scripts/cron can react.

**Q26. `set -u`, `set -o pipefail`, why not `set -e`?** `-u` turns typos into errors; `pipefail` makes `tar | gzip` fail if either fails. `-e` aborts on the first non-zero status, which would crash the interactive menu and hide the specific exit codes; every call is checked explicitly instead.

**Q27. What is `trap`?** Runs a handler on a signal/exit. `trap on_interrupt INT TERM` prints a message, logs and `exit 130`; `trap cleanup_tmp EXIT` removes temporary files whatever the reason for exiting.

**Q28. Command substitution vs process substitution?** `$(cmd)` captures output into a string; `<(cmd)` presents output as a file (`done < <(cat_ids)` keeps the loop in the current shell so variables persist, unlike `cmd | while`).

**Q29. Why do you avoid `eval`?** It executes strings as code – dangerous with user-influenced text. AutoVault builds commands only from quoted variables and uses `printf -v` for dynamic assignment.

**Q30. `source` vs executing a script?** `source` runs in the current shell (functions/variables become available) – used to import modules. Executing starts a child shell. The config file is *not* sourced; it is parsed line by line with a regex.

**Q31. How is the user's input validated?** Menu: `case` with `*)` branch. IDs: `cat_resolve_id` accepts digits/`latest` only. Time/day: regexes and arithmetic ranges. Cron expression: strict regex. Paths: `has_unsafe_chars`, existence/permission tests, `realpath`.

**Q32. How are scripts made location-independent?** `AUTOVAULT_HOME="$(cd -P -- "${_self%/*}" && pwd -P)"` finds the script folder; all paths derive from it, and cron uses the absolute path.

---
## D. tar, gzip, rsync, SHA-256, find

**Q33. Explain `tar -cf - -C "$parent" -- "$base" | gzip -6 > "$tmp"`.** `c` create, `f -` write to stdout, `-C` change directory first (so the archive stores `Documents/...` not an absolute path), `--` ends options, then gzip compresses stdin to the temp file. `PIPESTATUS` gives tar's and gzip's codes.

**Q34. tar exit codes?** 0 ok, 1 "some files differ/changed while reading" (we warn but accept), ≥2 fatal (we fail and register nothing).

**Q35. How is a backup proven complete before it is recorded?** Read-back with `tar -tf`, atomic `mv` from the temp file, then `sha256sum`, then the catalogue line. Any failure removes the file and nothing is catalogued.

**Q36. rsync options used.** `-a` archive (recursive, preserve permissions, times, symlinks, owner/group where permitted), `--link-dest=DIR` hard-link unchanged files to DIR, trailing `/` on the source copies the *contents*. Exit 24 (vanished files) is a warning, other non-zero is failure.

**Q37. What is SHA-256 and why use it?** A cryptographic hash producing a 256-bit (64 hex digits) fingerprint; any change in the file changes it completely; collisions are practically impossible. It detects accidental corruption and tampering (not who tampered; for authenticity you would sign it).

**Q38. Checksum vs encryption vs compression?** Checksum = integrity check; encryption = confidentiality; compression = size. AutoVault does the first and (for full backups) the third.

**Q39. How does verification of an incremental snapshot work?** A manifest of SHA-256 of every file (`find -print0 | sort -z | xargs -0 sha256sum`) is stored at backup time. Verification regenerates it and runs `diff`: a modified, deleted **or added** file makes it differ (Test 08).

**Q40. Why `sha256sum -c` after `cd "$BACKUP_DIR"`?** The checksum file stores only the file name, so verification works from any current directory.

**Q41. Why `find -print0 … xargs -0`?** NUL-delimited names survive spaces and newlines.

**Q42. Where do you use `find`?** Snapshot manifests, counting restored entries, "new data" size (`-links 1 -printf '%s\n'`), and removing stale `.tmp_*` items (`-mmin +1440`).

---
## E. Cron and scheduling

**Q43. Cron syntax.** `minute hour day-of-month month day-of-week command`; `*` any, `*/n` every n, `a-b` range, `a,b` list. `0 20 * * *` = daily 20:00; `30 2 * * 1` Monday 02:30.

**Q44. What is `crontab`, and how does AutoVault edit it without breaking other jobs?** The per-user cron table. `scheduler_install` reads the current table (`crontab -l`, handling "no crontab"), removes only the line tagged `# AUTOVAULT` for this installation, appends the new line and loads it with `crontab file`. Re-installing never duplicates (Test 13).

**Q45. Why absolute paths and `>> cron.log 2>&1`?** Cron runs with a tiny environment and another working directory; relative paths fail. `2>&1` sends errors to the same file so failures are visible. We tested by running the exact command with `env -i PATH=/usr/bin:/bin`.

**Q46. How does a scheduled run avoid the menu?** `./autovault.sh --backup` takes a non-interactive path in `main` → `run_scheduled_backup`: backup → verify → optional cleanup.

**Q47. What if the cron service is not running?** `scheduler_service_running` checks `systemctl`/`pgrep`; AutoVault still installs the line but warns and prints `sudo systemctl enable --now cron`.

**Q48. Can the schedule contain malicious text?** No: only digits and `* , - /` in five fields are accepted by `scheduler_valid_expr`; paths are single-quoted by `sq`; `%` (special in cron) is rejected.

---
## F. Logging, errors, security

**Q49. Logging design.** `log_msg LEVEL text` appends `[YYYY-MM-DD HH:MM:SS] [LEVEL] text` with `>>`; one event = one line; levels BACKUP, SUCCESS, VERIFY, RESTORE, CLEANUP, SCHEDULE, WARN, ERROR, INFO. Viewer: `tail`, `grep`, summary with `awk | sort`.

**Q50. Safe temporary files?** `mktemp` in the destination directory (same filesystem → atomic rename), registered in `TMP_PATHS`, removed by the `EXIT` trap, so Ctrl+C or a crash leaves nothing (Test 21).

**Q51. Path traversal ("tar slip") – what is it, how do you stop it?** A crafted archive contains names like `/etc/x`, `../../x` or writes through a symlink it created earlier. `restore_validate_archive` lists the archive and refuses absolute names, `..` components and members whose path passes through a symlink member; and extraction is into a brand-new directory (Test 19).

**Q52. How does cleanup avoid deleting outside the backup store?** The name from the catalogue must match a strict regex (`^(backup_…\.tar(\.gz)?|incr_…)$`) and the resolved path must equal exactly `<BACKUP_DIR>/<name>` before `rm -rf --one-file-system` runs (Test 12 with a tampered catalogue).

**Q53. Retention rules?** Delete only if older than `RETENTION_DAYS` **and** no kept backup depends on it **and** it is not the newest of its type. The planner repeats the "rescue the parent" step until stable, so an old chain stays while its newest member is young.

**Q54. "Never delete a full backup if an incremental depends on it" – is that physically needed with hard links?** No, hard links make snapshots independent; we still enforce the logical rule via `PARENT` (conservative, consistent with the requirement and with how a real delta chain would behave).

**Q55. How do you prevent two backups running together?** `flock -n` on `.autovault.lock` (`av_lock`/`av_unlock`, re-entrant); the second run exits with "Another AutoVault operation is already running" (Test 21).

**Q56. How is the configuration protected against code injection?** Parsed by a regex; unknown keys rejected; only `$HOME` and `$AUTOVAULT_HOME` expanded; test 20 proves `"$(touch file)"` is not executed.

**Q57. What dependency checks exist?** `check_dependencies` on start-up (`command -v` for tar, gzip, rsync, sha256sum, find, …) prints the missing commands and the `apt install` hint; crontab is checked when scheduling.

**Q58. Ctrl+C handling?** `trap … INT TERM`; handler logs, prints "Interrupted", exits 130; `EXIT` trap removes temp files and closing fd 9 releases the lock.

**Q59. Limitations you would mention honestly?** Local only, no encryption, shared hard-link inodes, one source, free-space check not automatically tested.

---
## G. Testing

**Q60. How did you test?** `tests/run_tests.sh`: 34 tests, 422 checks, each with objective / procedure / expected result, in a sandbox with its own config; includes 16 required scenarios plus security tests; also run as an unprivileged user (needed for real permission failures) and with the real crontab. `bash -n` and ShellCheck for static analysis.

**Q61. How do you test retention without waiting 7 days?** `tests/backdate.sh ID DAYS` rewrites the creation time (field 4) in a test catalogue – retention uses catalogue time, not file mtime.

**Q62. Which bugs did testing find?** "Newest copy" was decided by catalogue line order instead of creation time; manual `--full` triggered auto-cleanup; empty menu input slept without a terminal.

---
## H. Function reference (every function)

| Module | Function | What it does |
|---|---|---|
| **autovault.sh** | `on_interrupt` | Ctrl+C/TERM handler |
| | `usage`, `usage_error`, `next_is_value`, `parse_args` | help text and argument parsing |
| | `init_environment` | create folders, open log, init catalogue |
| | `do_backup` | backup + immediate verification |
| | `run_scheduled_backup` | `--backup`: backup → verify → optional retention |
| | `run_menu_action` | run an action, report non-zero exit, pause |
| | `show_dashboard`, `show_menu_only`, `show_menu_list`, `main_menu` | dashboard, menu and the menu loop |
| | `run_op`, `run_menu_action` | run one operation in a subshell so `Ctrl+C` cancels only it |
| | `main` | start-up sequence and dispatch |
| **ui.sh** | `ui_init_colors`, `ui_measure`, `ui_title/section/kv/item/rule`, `ui_ok/info/warn/err/step`, `ui_done`, `ui_result`, `ui_progress_*`, `ui_logo`, `ui_footer`, `confirm`, `pause` | the single styling system (terminal UI only) |
| | `human_size` | bytes → KB/MB |
| | `dep_package`, `check_dependencies` | dependency check and apt hint |
| | `has_unsafe_chars`, `path_is_inside`, `sq`, `free_kb` | safe-path helpers |
| | `register_tmp`, `cleanup_tmp` | temp-file tracking |
| | `av_lock`, `av_unlock` | re-entrant `flock` lock |
| **config.sh** | `config_set_defaults`, `config_expand`, `config_load`, `config_validate` | defaults, safe expansion, parser, validation |
| **logger.sh** | `log_init`, `log_msg` | create/append log |
| | `log_show_tail`, `log_show_filter`, `log_summary`, `logs_menu` | viewer (menu 8) |
| **catalogue.sh** | `valid_backup_name` | strict name regex |
| | `cat_init`, `cat_next_id`, `cat_add`, `cat_field`, `cat_exists`, `cat_ids`, `cat_count`, `cat_update_field`, `cat_remove`, `cat_children`, `cat_chain`, `cat_latest`, `cat_resolve_id`, `cat_path` | catalogue CRUD and chain queries |
| | `type_label`, `list_backups`, `select_backup` | listing (menu 3) and ID prompt |
| **backup.sh** | `backup_preflight` | validate source/destination/space/paths |
| | `backup_unique_name` | never reuse a name |
| | `backup_full` / `_backup_full` | locked wrapper / implementation |
| | `backup_find_parent`, `backup_snapshot_stats` | chain parent, new/modified/deleted counts |
| | `backup_incremental` / `_backup_incremental` | rsync snapshot |
| **verify.sh** | `checksum_file_for`, `checksum_create_archive`, `checksum_snapshot_manifest`, `checksum_create_snapshot` | checksum files |
| | `verify_backup`, `verify_all`, `verify_menu` | verification (menu 4) |
| **restore.sh** | `restore_validate_archive` | tar-slip defence |
| | `restore_show_chain` | explain/validate incremental chain |
| | `restore_backup` / `_restore_backup`, `restore_menu` | restore (menu 5) |
| **cleanup.sh** | `cleanup_plan` | retention + chain rules |
| | `cleanup_delete_set`, `cleanup_run` / `_cleanup_run` | guarded deletion (menu 6) |
| **scheduler.sh** | `scheduler_valid_expr`, `scheduler_command` | expression check, exact cron command |
| | `scheduler_service_running`, `scheduler_read_crontab`, `scheduler_entries`, `scheduler_write_crontab` | cron access |
| | `scheduler_install`, `scheduler_show`, `scheduler_remove`, `scheduler_help`, `scheduler_menu` | menu 7 |

*Naming convention:* a leading underscore (`_backup_full`) marks the implementation that runs while the lock is held; the public name without underscore takes and releases the lock.

## Interface (Swiss minimal redesign)
**Q-UI1. Does the redesign change backup logic?** No. Only presentation moved into `modules/ui.sh`; the algorithms, catalogue format, log lines and cron command are unchanged (the cron/non-TTY output keeps the original command lines and plain text).

**Q-UI2. How is the progress bar real?** For tar the file list is written by `tar -v --index-file`, for rsync the `to-chk=a/b` counters of `--info=progress2` are parsed. Nothing is estimated; if a count is unknown no bar is drawn. It is only enabled on a terminal.

**Q-UI3. How does Ctrl+C cancel only one operation?** Each menu action runs in a subshell with `trap 'exit 130' INT`; the parent's trap returns early while `AV_IN_OP=1`, then `run_op` prints "Cancelled" and the menu continues.

**Q-UI4. When are colours disabled?** Output not a TTY, `NO_COLOR` set, `TERM=dumb` or `AUTOVAULT_COLOR=never`.

## Added features
**Q-F1. How does single-file restore stay safe?** The path is normalised first: absolute paths, `..` components, newlines and `|` are refused (exit 2). For a tar archive the member is looked up with `tar -t --no-wildcards` (unknown = exit 6) and extracted by name only; for an rsync snapshot the resolved parent folder must stay inside the snapshot, so a symlink pointing outside cannot leak files. The integrity check still runs first, and the result is written to a new `*_partial` folder.

**Q-F2. How does restore by date choose a backup?** `cat_find_by_date` reads the catalogue epochs and returns the newest backup created at or before the moment given (a date alone means 23:59:59 of that day). Nothing that old: exit 6; malformed date: exit 2.

**Q-F3. What does --dry-run really do?** Same validation as the real run, then it prints the plan and stops before the first write. The incremental preview is the real `rsync -n --itemize-changes` against the previous snapshot, the restore preview still verifies the backup, the cleanup preview is the real retention plan. Only side effects: log lines and the verification timestamp in the catalogue.

**Q-F4. How can you trust the remote copy?** After `rsync -aH` every file on the target is compared again by checksum (`rsync -c -n`); a difference is re-copied once, then compared again, and only then is it a failure (exit 5 + alert). The copy never deletes on the target, skips `.tmp_*` and the lock file, and ssh runs with `BatchMode` so a cron job can never hang on a password prompt. The target is validated (no leading `-`, only safe characters) to prevent option injection.

**Q-F5. When is an alert sent and can it break a backup?** FAIL unless `ALERT_ON=never`, OK only with `always`. Never from the interactive menu, a manual `--full/--incremental` or a dry run. Every alert is written to `alerts.log` first; e-mail (`mail`, `mailx`, `sendmail`) and desktop (`notify-send`) are best effort and a failure only produces a log warning, so a broken mail setup cannot fail a backup.

**Q-F6. How does the history ledger work and what can it not do?** Each backup creation or retention deletion appends a line whose hash covers the previous line's hash (a hash chain, like a minimal blockchain without the network). Editing or removing any line breaks every hash after it; the head (sequence + hash) is also stored in `checksums/`, so cutting off the tail or deleting the ledger is detected. `--audit` also cross-checks the catalogue and re-hashes every backup against the hash recorded when it was made, so changing an archive and its `.sha256` file together is caught, which plain `--verify` cannot do. Limit: someone who rewrites the ledger, the head file and every backup consistently cannot be detected; the printed chain head must be kept elsewhere.

**Q-F7. How is a drill different from --verify?** `--verify` proves the bytes match a checksum. A drill actually extracts a random sample into a temporary folder and compares each file: SHA-256 against the manifest for snapshots, and against the live source for full backups when that file has not changed since (otherwise only the size). So it also proves the archive can be read and restored. It cannot prove files that changed after the backup, and a live file with an old date and same size but other content is reported as DIFFERENT.

**Q-F8. Why a rescue kit and what does it need?** After a crash the AutoVault program may be gone. `recover.sh` is written next to the backups and uses only bash, tar, sha256sum, cp and awk. It lists, verifies, restores (all or one path) and searches for AutoVault drives, refuses damaged backups, absolute paths and `..`. Honest limits: it cannot read encrypted or unmounted disks, and it lives on the same drive as the backups, so a lost drive loses it too; the remote copy carries it along.

**Q-F9. How is the health score calculated and can it lie?** Seven checks, each worth fixed points: freshness 25, integrity 20, restore proof 15, history 15, second copy 15, schedule 5, rescue kit 5. Every value comes from something read just now: catalogue timestamps and verify status, the hash chain, the last drill record, the crontab, the rescue kit, and a local second copy's files. It writes nothing. It can still mislead: the weights are my choice, a local second copy is checked by presence not by hash, an ssh copy is judged from the log without connecting, and a high score is not a guarantee. To avoid a comforting number hiding danger, a failed check, damaged history or failed drill forces AT RISK and exit 5.
