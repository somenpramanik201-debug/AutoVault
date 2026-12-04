---
title: "AutoVault: Automated Linux Backup, Integrity Verification and Disaster Recovery System Using Bash Shell Scripting"
subtitle: "Project report – Linux & Shell Programming (CSET-213), Academic Year 2025-26 (Odd Semester)"
---

**Submitted by:** `<Team Member 1>`, `<Team Member 2>`, `<Team Member 3>`
**Under the supervision of:** `<Faculty Name>`
**School of Computer Science Engineering & Technology, Bennett University (The Times Group), Greater Noida, UP-201310, India**
*(Replace the placeholders; screenshots go where marked **[Figure n]** – see SCREENSHOTS_CHECKLIST.md.)*

# Contents
1 Introduction · 2 Project Scope · 3 Addressed Problem and Targeted Applications · 4 Project Objectives and Outcomes · 5 Novelty / Innovation · 6 Required Tools · 7 System Design · 8 Implementation · 9 Testing and Results · 10 Limitations · 11 Future Scope · 12 Conclusion · 13 Work Plan (Gantt) · 14 References

# 1. Introduction
Data loss can occur because of accidental deletion, hardware failure, file corruption, malware or incorrect system operations. Linux provides powerful command-line utilities for archiving, synchronisation, hashing, scheduling and recovery, but they must be combined by hand and the correct procedure remembered; manual backups are therefore inconsistent and hard to verify. AutoVault is a lightweight, shell-based backup and disaster-recovery utility that brings these operations into one controlled workflow.

The system offers a terminal menu (and equivalent command-line options) for creating timestamped full and incremental backups, verifying them with SHA-256 checksums, listing them, restoring selected data safely and applying a configurable retention policy. Bash functions, variables, conditionals, loops, pipes, redirection, exit codes and standard Linux utilities form the implementation foundation. Cron demonstrates scheduled automation and an append-only log provides an auditable record of every operation.

# 2. Project Scope
AutoVault protects selected user files and directories on a Linux system through a command-line workflow. Version 1 supports compressed full backups (`tar`+`gzip`), a practical incremental backup using `rsync` hard-link snapshots, checksum-based integrity verification, a backup catalogue and listing, controlled restoration, retention-based cleanup, logging and cron scheduling. The project is deliberately terminal-based so that it demonstrates Linux and shell programming directly instead of graphical-interface work.

# 3. Addressed Problem and Targeted Applications
**Problem.** Manual backups are inconsistent; nobody checks whether a backup is intact until a restore is needed; old backups accumulate; restoring carelessly can overwrite the very files that are being recovered or even write outside the target folder.

**Targets.** Personal and student Linux workstations (documents, source code, projects, configuration files) and small developer or laboratory systems where a local script is preferable to an enterprise platform. A secondary use is *controlled recovery testing* in a Linux lab: create sample data, back it up, verify the checksum, delete a test file and restore it – the complete recovery lifecycle, which is exactly what the test-suite automates.

# 4. Project Objectives and Outcomes
| Objective (proposal) | Outcome |
|---|---|
| Create and catalogue **at least 10** timestamped backup sets | Test 11 creates 10+ sets (full and incremental alternately); all have unique names, appear in the catalogue and verify |
| SHA-256 verification; detect **at least one** intentionally altered TEST backup | Test 08: appended bytes to an archive, modified / added a file in a snapshot, deleted a checksum file – every case reports **FAILED** (exit code 5) and blocks restoration; repair restores VERIFIED |
| Restoration, retention cleanup and cron; **one automated backup and one verified restoration** | Test 13 runs the exact installed cron command in cron's minimal environment (`env -i`) and obtains a backup and a `cron.log`; Tests 09–10 restore and compare with `diff -r` against the original data |

# 5. Novelty / Innovation
AutoVault does not invent a compression or hashing algorithm. Its contribution is the **integration** of `tar`, `rsync`, `sha256sum`, `find` and `crontab` into one modular, student-oriented recovery workflow with a consistent Bash interface, so fewer manual steps are needed to back up *and prove* the backup is good.

Verification and recovery are first-class stages: nothing is recorded as a successful backup until the archive was read back, renamed atomically and checksummed; every restore verifies first, validates the archive contents and writes into a fresh folder. Timestamped archives, a catalogue, checksums, logs and retention rules make every operation traceable and testable. Beyond the proposal, the design adds chain-aware retention, tamper-resistant configuration parsing and path-traversal protection.

# 6. Required Tools
| Tool | Purpose in AutoVault |
|---|---|
| Bash | main language: functions, variables, conditions, loops, arrays, exit codes |
| tar + gzip | full-backup archives |
| rsync | incremental snapshots with `--link-dest`; snapshot restore |
| sha256sum | checksums / manifests |
| find | snapshot manifests, stale-temp cleanup |
| cron / crontab | scheduling |
| grep / awk / sed / sort | catalogue handling, log filtering, validation |
| flock | one-writer lock |
| Linux filesystem & permissions | umask 077, permission checks, hard links |
| Git | version control |

# 7. System Design
## 7.1 Architecture
[Figure 1: module architecture diagram – Mermaid in ARCHITECTURE.md §5.1]

`autovault.sh` loads the configuration and the modules (`utils`, `ui`, `config`, `logger`, `alert`, `remote`, `ledger`, `drill`, `rescue`, `health`, `catalogue`, `verify`, `backup`, `restore`, `cleanup`, `scheduler`) and dispatches either the interactive menu or one command-line action. Lower modules never call higher ones.

## 7.2 Workflow
[Figure 2: request workflow diagram – ARCHITECTURE.md §5.2] Every request passes: dependency check → configuration validation → directory/log/catalogue initialisation → lock → module work in a temporary location → verification/rename → catalogue update → log line → exit code.

## 7.3 Data stores
`backups/` (archives and snapshots, plus `catalogue.db`), `checksums/` (one `.sha256` per backup), `logs/autovault.log` and `cron.log`, `restore/` (one new folder per restore). The catalogue is a pipe-delimited text file (`ID|TYPE|NAME|EPOCH|CREATED|SIZE|DELTA|PARENT|SOURCE|VERIFY|VERIFIED_AT`) edited with `awk` and replaced atomically.

## 7.4 Incremental backup design
`rsync -a --link-dest=<previous snapshot> source/ new/` produces a directory that looks complete: unchanged files are hard links (no extra space), new/modified files are real copies, deleted files are absent. The first run is the baseline; the catalogue stores the parent so the chain `#2 → #3 → #4 → #5` is known. Because every snapshot is self-contained, restoring it needs no replay of earlier increments, and a failed run can never damage the previous snapshot (it is only read). Disk use ≈ one full copy + changed data.

# 8. Implementation
| Module | Responsibility (main functions) |
|---|---|
| `autovault.sh` | argument parsing, start-up, `main_menu`, `run_scheduled_backup`, Ctrl+C trap |
| `config.sh` | `config_load` (parser, no `source`/`eval`), `config_validate` |
| `utils.sh` | exit-code constants, `check_dependencies`, `path_is_inside`, `av_lock`, temp tracking |
| `ui.sh` | Swiss-minimal terminal styling: palette, layout helpers, progress bar, prompts |
| `logger.sh` | `log_msg`, log viewer functions |
| `catalogue.sh` | `cat_*` metadata functions, `list_backups`, `select_backup` |
| `backup.sh` | `backup_preflight`, `backup_full`, `backup_incremental`, `backup_snapshot_stats` |
| `verify.sh` | `checksum_create_*`, `verify_backup`, `verify_all` |
| `restore.sh` | `restore_validate_archive`, `restore_show_chain`, `restore_backup` |
| `cleanup.sh` | `cleanup_plan` (retention + chain rules), `cleanup_delete_set`, `cleanup_run` |
| `scheduler.sh` | `scheduler_install/show/remove`, `scheduler_valid_expr` |

About 2,000 lines of Bash plus a 600-line test suite. Key techniques: `PIPESTATUS` for `tar | gzip`, write-to-temp-then-rename, `mktemp`, `flock`, associative arrays for the retention graph, `awk` for catalogue updates, `trap` for cleanup. Security decisions are tabulated in ARCHITECTURE.md §8.

# 9. Testing and Results
The suite `tests/run_tests.sh` executes 34 tests (422 checks) inside a sandbox with a separate configuration; it never touches real data. **Result: 422 passed, 0 failed** (as root and as an unprivileged user; also with the real crontab). ShellCheck reports no findings for the application scripts. Real output is in `docs/TEST_RESULTS.txt` [Figure 3].

| Test | Scenario | Result |
|---|---|---|
| 01 | successful full backup | PASS |
| 02–05 | incremental baseline; new, modified, deleted files | PASS |
| 06–07 | listing; verification | PASS |
| 08 | corrupted / tampered / added / missing-checksum detection | PASS |
| 09–10 | restore (full); incremental chain restore | PASS |
| 11 | ≥ 10 backup sets | PASS |
| 12 | retention + chain protection | PASS |
| 13 | cron install/run/remove | PASS |
| 14–17 | invalid source; permissions; missing dependency; invalid menu input | PASS |
| 18 | all menu options | PASS |
| 24–29 | single-file restore, restore by date, dry run, remote copy, alerts, new menu entries | PASS |
| 30–32 | history ledger and audit, restore drill, rescue kit and `recover.sh` | PASS |
| 33 | Vault Health score | PASS |
| 19–21 | malicious archives; config injection; spaces/lock/Ctrl+C | PASS |
| 22 | `bash -n`, ShellCheck | PASS |

Development issues found and fixed by the tests: (1) retention decided "newest copy" by catalogue line order rather than creation time; (2) manual `--full` triggered automatic cleanup (now only the scheduled `--backup` does); (3) the menu slept on empty input without a terminal.

# 10. Limitations
Local storage only; no encryption; incremental snapshots are uncompressed; shared hard-linked files mean silent corruption of one shared file affects several snapshots (detected, not repaired); one source per configuration; restore by ID only; free-disk-space check not automatically tested.

# 11. Future Scope
GPG encryption, multiple profiles, ransomware / anomaly guard, file history, systemd timers, size-based retention, par2 self-repair.

# 12. Conclusion
AutoVault meets the proposed objectives: it creates and catalogues full and incremental backups, proves their integrity with SHA-256, restores them safely, enforces retention without breaking backup chains, runs unattended through cron and records everything in a log – all in Bash and standard Linux tools, validated by an automated test suite.

# 13. Work Plan (4-day Gantt, from the proposal)
| Task | Day 1 | Day 2 | Day 3 | Day 4 |
|---|---|---|---|---|
| Requirements & folder structure | ● | | | |
| Backup creation & configuration | ● | ● | | |
| Checksum verification & logging | | ● | | |
| Restore & retention cleanup | | ● | ● | |
| Cron automation | | | ● | |
| Testing & error handling | | | ● | ● |
| README, screenshots & presentation | | | | ● |

# 14. References
[1] GNU Project. *GNU Bash Reference Manual.* [2] GNU Project. *GNU tar Manual.* [3] rsync Project. *rsync documentation* (`--link-dest`, hard-link snapshots). [4] NIST. *FIPS 180-4 Secure Hash Standard (SHA-256).* [5] Linux man-pages: crontab(5), cron(8), find(1), sha256sum(1), flock(1), rsync(1). [6] ShellCheck – static analysis for shell scripts. [7] CSET-213 project proposal and idea template.
