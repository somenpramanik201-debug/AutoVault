# AutoVault - Swiss minimal terminal interface

Only the **presentation** of AutoVault changed. Backup, verification, restore, retention, scheduling and logging algorithms, function names, config variables, file formats and exit codes are unchanged. Cron / piped output remains plain text with the original commands.

## Design rules
* One styling system: `modules/ui.sh`. No module prints raw colour codes.
* Grid: 2-space left margin, labels in a 17-character column, one rule width (max 76 columns, shrinks to the terminal).
* Hierarchy by weight and grey level, not by colour: white = headings, light grey = text, mid grey = labels, dark grey = rules.
* Status colours are muted: green `ok`, amber `warn`, red `fail` (256-colour palette, 8-colour fallback).
* Every screen: `AUTOVAULT / TITLE`, a grey description, a rule, aligned information, prompts like `Select an option [0-9] ›`, then `Press Enter to return to the menu`.
* Results are structured summaries (BACKUP COMPLETED, RESTORE COMPLETED, CLEANUP COMPLETED, VERIFIED / FAILED) containing real values only.

## Dashboard
Logo + version + description, SYSTEM block (source, destination, backup count, retention, compression - all read from the live config / catalogue), the nine operations (1-9) and `0  Exit`, each with a one-line description; Remote copy, Health (score), History (ledger entries), Last drill and Alerts rows in the SYSTEM block, footer (version, CSET-213, Linux & Shell Programming, Bennett University). After the first screen the menu is redrawn without clearing the terminal, with a compact status line.

## Behaviour
| Topic | Behaviour |
|---|---|
| Progress | tar: `-v --index-file` file list; rsync: `--info=progress2` (`to-chk=a/b`). Real counts only, TTY only. While a single large file is compressing the bar stays at its real value (0 / 1) and jumps to 100% when done. |
| Ctrl+C | During an operation: cancels it, removes temp files, logs a WARN, returns to the menu. At the menu prompt: exits (130). At "Press Enter": ignored. |
| Confirmations | Restore and cleanup ask `[y/N]` before acting; answering no cancels cleanly. |
| Colour off | stdout not a TTY, `NO_COLOR`, `TERM=dumb`, `AUTOVAULT_COLOR=never`. `AUTOVAULT_COLOR=always` forces it. |
| Progress off | not a TTY or `AUTOVAULT_PROGRESS=off`. |
| Width | measured on every screen (`COLUMNS`, `stty`, `tput`, 80); < 64 columns uses a compact layout; long values move to their own line instead of being cut. |
| Glyphs | UTF-8 locale: `─ █ ░ · ›`; otherwise ASCII `- # . | >`. |

## Files
New: `modules/ui.sh`, `docs/UI_REDESIGN.md`.
Modified (presentation only): `autovault.sh`, `modules/utils.sh` (styling moved out), `backup.sh`, `verify.sh`, `restore.sh`, `cleanup.sh`, `catalogue.sh`, `logger.sh`, `scheduler.sh`, `tests/run_tests.sh`, docs.
Small functional touches, each presentation-driven: `restore_validate_archive` also records the file count (`ARCHIVE_FILE_COUNT`); `cleanup_tmp` first stops the progress poller; `do_backup` calls `verify_backup … inline`.

## Limitations
* The terminal background is not painted; a dark theme is the user's terminal setting.
* Backup IDs remain integers (not `AV-2026-001`): changing the ID format would change catalogue logic.
* Below about 50 columns, some long informational lines soft-wrap instead of being clipped.
* Verified on Debian-family Linux in a pseudo-terminal, not on Kali itself, and not in every terminal emulator.

## Added after the redesign
Menu entry `9  Remote Copy & Alerts` was added and **Exit moved from 9 to 0**; the dashboard gained `Remote copy` and `Alerts` rows. New screens (`REMOTE COPY`, `ALERT TEST`, dry-run summaries) use the same layout helpers.

Menu 9 is a sub-menu: 1 copy now, 2 preview, 3 settings, 4 test alert, 5 rebuild rescue kit, 6 find backups, 7 back. The verify prompt (menu 4) also accepts `audit`, `drill` and `health`.
