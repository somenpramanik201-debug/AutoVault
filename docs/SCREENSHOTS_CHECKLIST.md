# Screenshot Evidence Checklist

Use a terminal at least 100 columns wide (the listing is 112 wide), dark or light theme, font large enough to read when projected. Show the **prompt and the command** in every shot. Tick each box.

| # | Capture | Command / action | What must be visible | Report figure |
|---|---|---|---|---|
| 1 | Environment | `cat /etc/os-release \| head -3; bash --version \| head -1; which rsync crontab` | Kali, Bash version, tools present | env |
| 2 | Project structure | `cd ~/autovault && ls -R \| head -50` (or `tree -L 2`) | all modules, config, tests, docs | Fig. 1 |
| 3 | Permissions | `ls -l autovault.sh modules/` | `-rwxr-xr-x` on scripts | |
| 4 | Syntax + ShellCheck | `bash -n autovault.sh modules/*.sh && shellcheck -x autovault.sh modules/*.sh && echo CLEAN` | `CLEAN` | |
| 5 | Configuration | `grep -E '^[A-Z_]+=' config/autovault.conf` | SOURCE_DIR, RETENTION_DAYS, COMPRESSION, CRON_SCHEDULE | |
| 6 | Test data | `find ~/autovault-testdata -type f` | the dummy files | |
| 7 | Main menu | `./autovault.sh` | dashboard: logo, SYSTEM block, 9 operations, footer | Fig. 2 |
| 8 | Invalid menu input | enter `abc`, `0`, `10`, empty | red `fail  Invalid selection ...` (menu stays) | |
| 9 | Full backup | option 1 | the 5 steps, progress bar, `BACKUP COMPLETED`, Backup ID, size, `VERIFIED` | |
| 10 | Archive + checksum files | `ls -l backups checksums; cat checksums/*.sha256` | `.tar.gz` and `.sha256` | |
| 11 | Incremental baseline | option 2 (first time) | "FULL BASELINE", `+ new` lines | |
| 12 | New / modified / deleted | change test files, run option 2 | `+ new`, `~ modified`, `- deleted`, summary line | |
| 13 | Hard links proof | `ls -li backups/incr_*/src/hello.sh` | identical inode number, link count 2 | |
| 14 | Listing | option 3 | table ID / TYPE / CREATED / SIZE / STATUS | |
| 15 | Verification OK | option 4 → `latest` | `VERIFIED  Backup #N` | |
| 16 | **Corruption detected** | `echo x >> backups/backup_*.tar.gz` then option 4 | red `FAILED`, mismatch hashes; then `echo $?` = 5 | |
| 17 | Restore refused | option 5 on the corrupted ID | "Restore aborted: the backup is corrupted" | |
| 18 | Successful restore | delete a test file, option 5, then `ls -R restore/` | `RESTORE COMPLETED`, restored folder, file back | |
| 19 | Restore comparison | `diff -r ~/autovault-testdata restore/restore_*/autovault-testdata && echo IDENTICAL` | `IDENTICAL` | |
| 20a | Single-file restore | `./autovault.sh --restore 1 --path docs/report.txt` | `Only` row, `RESTORE COMPLETED` | |
| 20b | Restore by date | `./autovault.sh --restore --date 2026-11-30` | `Nearest backup at or before ...` | |
| 20c | Dry run | `./autovault.sh --incremental --dry-run` | `+ new / ~ modified / - deleted`, `NOTHING WAS CREATED` | |
| 20d | Remote copy | `./autovault.sh --sync-remote` | `REMOTE COPY COMPLETED`, `VERIFIED (checksum comparison)` | |
| 20e | Alerts | `./autovault.sh --test-alert` ; `cat logs/alerts.log` | `[TEST]` line | |
| 20 | Incremental chain restore | `./autovault.sh --restore 3` | line `Incremental chain ... #2 -> #3` | |
| 21 | Retention (eligible list) | `bash tests/backdate.sh 1 10`; option 6 | table of eligible backups + "Expired but KEPT" | |
| 22 | Retention (deleted) | answer `y` | `Deleted #1 ...`, then `--list` | |
| 23 | Schedule menu | option 7 → 1 (daily 20:00) | `Scheduled backup installed` + the cron line | |
| 24 | Real crontab | `crontab -l` | line ending `# AUTOVAULT` with absolute paths and `>> .../cron.log 2>&1` | |
| 25 | **Automated run** | `crontab -l` with `* * * * *`, wait 1 min, `tail logs/cron.log` (then remove schedule) | `===== AutoVault full backup started ... finished with exit code 0 =====` | |
| 26 | Logs | option 8 → 1, and `grep ERROR logs/autovault.log` | `[BACKUP] [SUCCESS] [VERIFY] [RESTORE] [CLEANUP] [ERROR]` lines | |
| 27 | Invalid source | `./autovault.sh --source /nonexistent --full; echo $?` | message + exit code 6 | |
| 28 | Missing dependency | `env PATH=/tmp/emptydir /usr/bin/bash ./autovault.sh --full` (after `mkdir /tmp/emptydir`) | `Missing required command(s)` + apt hint, exit 3 | |
| 29 | Permissions error | `mkdir /tmp/noaccess && chmod 000 /tmp/noaccess && ./autovault.sh --source /tmp/noaccess --full` | `No permission to read source directory` (run as a normal user) | |
| 30 | Security: path traversal | the test suite section "malicious archives are refused" | `UNSAFE ARCHIVE ... Restore refused` | |
| 31 | **Test suite** | `bash tests/run_tests.sh` – capture the last screen | `RESULT: 422 passed, 0 failed` (and one earlier screen with a test's Objective/Procedure/Expected + PASS lines) | |
| 33 | History audit | `./autovault.sh --audit` then edit one line in `backups/ledger.chain` in a TEST vault and run it again | AUDIT PASSED with chain head; then BROKEN, exit 5 | |
| 34 | Restore drill | `./autovault.sh --drill` | DRILL PASSED, files restored / byte-exact proof | |
| 35 | Rescue kit | `ls backups/RESCUE; backups/RESCUE/recover.sh list` | three files; list works without AutoVault | |
| 36 | Vault Health | `./autovault.sh --health` | score, breakdown, advice | |
| 32 | Git history (optional) | `git log --oneline` | commits | |

Also keep `docs/TEST_RESULTS.txt` as appendix evidence.
