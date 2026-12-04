# AutoVault

**Automated Linux Backup, Integrity Verification and Disaster Recovery System using Bash**
Linux & Shell Programming (CSET-213) · School of CSET, Bennett University · Academic year 2026-27

## Introduction
Data is lost through accidental deletion, hardware failure, corruption or malware. Linux has excellent tools for archiving, synchronising, hashing and scheduling, but using them correctly needs several commands and discipline. AutoVault wraps `tar`, `gzip`, `rsync`, `sha256sum`, `find` and `cron` in one modular, menu-driven Bash application that treats **verification and recovery as first-class steps**.

## Problem statement
Manual backups are inconsistent, are rarely verified, are never cleaned up and are only discovered to be broken when a restore is needed. AutoVault provides a lightweight command-line system that creates timestamped backups, verifies them, manages old ones, schedules itself, logs everything and restores data safely.

## Objectives
1. Create and catalogue timestamped full and incremental backups (≥ 10 sets in testing).
2. Verify every backup with SHA-256 and detect tampering (demonstrated on a TEST backup).
3. Restore data safely, apply a retention policy, and automate with cron – with one automated backup and one verified restoration demonstrated.

## Features
| Menu | Feature | Highlights |
|---|---|---|
| 1 | Full backup | `tar`+`gzip`, temp file → read-back test → atomic rename → checksum → catalogue; failures are never registered |
| 2 | Incremental backup | rsync **hard-link snapshots** (`--link-dest`): new / modified / deleted files handled, previous snapshot never touched |
| 3 | List backups | ID, name, type, time, size (+ new data stored), integrity status – from a catalogue, not filename parsing |
| 4 | Verify | SHA-256 for archives; per-file manifest for snapshots; `VERIFIED` / `FAILED`, exit code 5 |
| 5 | Restore | verifies first, validates archive (no path traversal), restores into a **new** folder, checks the result |
| 6 | Cleanup | `RETENTION_DAYS`, shows list + asks, deletes checksums/metadata too, protects chains and the newest copy |
| 7 | Schedule | install / view / remove one tagged cron line, no duplicates, other jobs untouched, daemon check |
| 8 | Logs | `[time] [LEVEL] message` log, tail / filter / errors-only / summary |
| 9 | Remote Copy & Alerts | copy backups to a second location and verify the copy; preview it; send a test alert |
| 0 | Exit | clean exit; `Ctrl+C` and `Ctrl+D` handled gracefully |

**Added later (all optional, off by default):**

| Feature | Use |
|---|---|
| Single file / folder restore | `--restore 3 --path docs/report.txt` (menu 5 asks for the path) |
| Restore by date | `--restore --date 2026-11-30` (or `"2026-11-30 14:30"`): newest backup at or before that moment |
| Dry run | `--dry-run` with `--full`, `--incremental`, `--backup`, `--restore`, `--cleanup`, `--sync-remote`: shows the real plan, changes nothing |
| Remote copy | `REMOTE_TARGET` (`user@host:/path` over ssh, or any folder / USB / NAS mount), `--sync-remote`, `REMOTE_SYNC=yes` for an automatic copy after every scheduled `--backup`. Push only, never deletes on the target, verified by checksum |
| Alerts | `ALERT_ON` (`failure` / `always` / `never`), `ALERT_EMAIL`, `ALERT_DESKTOP`, always an `alerts.log`. Sent only by unattended runs (`--backup`), `--verify` and `--sync-remote`; never by the menu, manual runs or a dry run. `--test-alert` tries every channel |
| History ledger | Every backup and every retention deletion is chained (`ledger.chain`, SHA-256 of the previous entry, head kept in `checksums/ledger.head`). `--audit [quick|full]` detects edited, removed, inserted or truncated history, a deleted ledger, catalogue changes and backups changed on disk (even if their `.sha256` file was changed too). The scheduled `--backup` runs a quick audit and refuses to delete anything if it fails |
| Restore drill | `--drill [ID|latest|all]` really restores a random sample of files (`DRILL_FILES`, default 5) into a temporary folder and compares them (SHA-256 from the manifest for snapshots, live source for full backups). `DRILL_AFTER_BACKUP=yes` drills after each scheduled backup. Last result is on the dashboard |
| Rescue kit | `backups/RESCUE/` holds a standalone `recover.sh` (bash, tar, sha256sum, cp, awk only: no AutoVault needed), `README_RECOVERY.txt` and `BACKUP_INDEX.txt`; refreshed after every backup and cleanup (`RESCUE_KIT=yes`). `--find-backups` (also `recover.sh find`) searches mounted drives and lists unmounted partitions. `--rescue-kit` rewrites it |
| Vault Health score | `--health` (also dashboard row and the word `health` at the verify prompt): one 0-100 score from seven observed checks: freshness 25, integrity 20, restore proof 15, history 15, second copy 15, schedule 5, rescue kit 5. Shows a breakdown and advice. A failed integrity check, damaged history or failed drill is CRITICAL: grade AT RISK and exit 5. Read-only |

CLI for scripts and cron: `./autovault.sh --backup | --full | --incremental | --list | --verify [ID|latest|all] | --restore [ID|latest] [--path P] [--date D] | --cleanup [--yes] | --install-cron ["m h dom mon dow"] | --show-cron | --remove-cron | --logs [N] | --sync-remote | --test-alert | --audit [quick|full] | --drill [ID|latest|all] | --rescue-kit | --find-backups | --health | --dry-run | --config FILE | --source DIR | --help`.

## Technologies used
Bash 5 · tar · gzip · rsync · sha256sum · find · awk · sed · sort · grep · flock · cron/crontab · Git (optional). No Python, no database, no web framework.

## System requirements
Linux with Bash ≥ 4.4 (tested: Bash 5.2, Debian-family; target: Kali). Packages: `tar gzip rsync coreutils findutils gawk sed grep diffutils util-linux cron`. On Kali: `sudo apt install -y rsync cron`. Normal user – **no sudo needed** except to start the cron service once.

## Architecture
```
User/cron ─▶ autovault.sh ─┬─ backup.sh ───▶ backups/ (tar.gz, incr_* snapshots)
 (menu or CLI)             ├─ verify.sh ───▶ checksums/ (*.sha256)
                           ├─ restore.sh ──▶ restore/
                           ├─ cleanup.sh ──▶ retention rules
                           ├─ scheduler.sh ▶ crontab
                           ├─ catalogue.sh ▶ backups/catalogue.db   (metadata)
                           └─ logger.sh ───▶ logs/autovault.log
        config/autovault.conf ─ config.sh      utils.sh = shared helpers
                                               ui.sh    = terminal styling (Swiss minimal)
```
Full diagrams (Mermaid), the incremental-chain explanation, retention rules and security decisions: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Project folder structure
```
autovault/
├── autovault.sh                 main program (menu + CLI)
├── config/autovault.conf        settings
├── modules/  utils.sh ui.sh config.sh logger.sh alert.sh remote.sh ledger.sh drill.sh rescue.sh health.sh catalogue.sh
│             backup.sh verify.sh restore.sh cleanup.sh scheduler.sh
├── backups/  checksums/  logs/  restore/        runtime data (git-ignored)
├── tests/    run_tests.sh  backdate.sh
├── docs/     ARCHITECTURE.md USER_GUIDE.md PROJECT_REPORT.md PPT_OUTLINE.md
│             SCREENSHOTS_CHECKLIST.md VIVA_QA.md TEST_RESULTS.txt UI_REDESIGN.md
├── README.md  .gitignore
```

## Installation
```bash
sudo apt update && sudo apt install -y rsync cron shellcheck
sudo systemctl enable --now cron
cd ~ && unzip autovault.zip && cd autovault
chmod +x autovault.sh modules/*.sh tests/*.sh
```

## Execution
```bash
./autovault.sh                # interactive menu
./autovault.sh --backup       # what cron runs
```
Edit `config/autovault.conf` first (set `SOURCE_DIR`; use a test folder while learning). Full walkthrough with expected output: [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md).

## Usage examples
```bash
./autovault.sh --full                      # full backup (verified automatically)
./autovault.sh --incremental               # incremental snapshot
./autovault.sh --list
./autovault.sh --verify all
./autovault.sh --restore 3                 # into restore/restore_3_<time>/
./autovault.sh --restore 3 --path docs/report.txt   # just one file or folder
./autovault.sh --restore --date 2026-11-30 # state as of that day
./autovault.sh --incremental --dry-run     # preview, nothing is created
./autovault.sh --sync-remote               # second copy, verified
./autovault.sh --cleanup                   # asks before deleting
./autovault.sh --install-cron "0 20 * * *" # daily 20:00
./autovault.sh --source ~/other-dir --full # one-off source
```
**Exit codes:** 0 ok · 1 error · 2 usage/config · 3 missing dependency · 4 permission · 5 integrity failure · 6 not found · 130 interrupted.

## Testing results
`bash tests/run_tests.sh` runs 34 tests (422 checks) in a sandbox. **Result on the delivered code: 422 passed, 0 failed**, both as root and as an unprivileged user (425 with the optional real-crontab test). ShellCheck is clean for all application scripts. Full real output: [`docs/TEST_RESULTS.txt`](docs/TEST_RESULTS.txt).

| # | Scenario | Result |
|---|---|---|
| 01–05 | full backup; incremental baseline; new / modified / deleted file detection | PASS |
| 06–07 | listing; SHA-256 verification | PASS |
| 08 | corrupted archive, tampered / extended snapshot, missing checksum → FAILED (exit 5), restore refused | PASS |
| 09–10 | restore full; incremental chain restore (each snapshot = exact historical state) | PASS |
| 11 | ≥ 10 sets catalogued, names unique, all verify | PASS |
| 12 | retention incl. chain protection, newest-copy rule, tampered catalogue | PASS |
| 13 | cron install / no duplicates / other jobs kept / run under `env -i` / remove / injection rejected | PASS |
| 14–17 | invalid source; permissions (run as unprivileged user); missing dependency; invalid menu input | PASS |
| 18 | all nine menu options driven through the real menu | PASS |
| 19–21 | malicious archives refused; config never executed; spaces, lock, Ctrl+C | PASS |
| 22–23 | Swiss-minimal UI: dashboard, colour rules, narrow / ASCII terminals, real progress bar and Ctrl+C in a pseudo-terminal | PASS |
| 24 | single-file / folder restore from full and incremental backups; `..`, absolute and unknown paths refused | PASS |
| 25 | restore by date (dates, times, bad input, option mixes, menu) | PASS |
| 26 | dry run for backup, incremental, restore, cleanup, scheduled run: nothing on disk changes | PASS |
| 27 | remote copy: identical copy, repair of a damaged copy, never deletes, bad targets, ssh command line, automatic copy after `--backup` | PASS |
| 28 | alerts: file, e-mail, desktop settings; failing / corrupted / always / never; none from manual runs, menu, dry run | PASS |
| 29 | new menu entries and dashboard rows | PASS |
| 30 | history ledger and `--audit`: clean chain; edited / removed / truncated / deleted ledger; catalogue and disk tampering; adopted old vaults; cleanup stays green; scheduled run skips cleanup on tamper | PASS |
| 31 | restore drill: full and snapshot, `all`, dry run, caught mismatch, damaged / missing archive, `DRILL_AFTER_BACKUP`, config checks | PASS |
| 32 | rescue kit: `recover.sh` run with an empty environment from a copied drive (list, verify, restore, single file, unsafe paths, damaged backup, find), `--find-backups`, `--rescue-kit`, `RESCUE_KIT=no`, kit copied by remote sync | PASS |
| 33 | Vault Health: exact scores at every stage, read-only, critical findings and exit 5, aged backup / drill, local and ssh second copy, cron stub, dashboard and menu | PASS |
| 34 | `bash -n` + ShellCheck | PASS |

Not tested automatically: the free-disk-space check (needs a full disk) – the code path exists and is reviewed only.

## Terminal interface
The interface follows a Swiss-minimal design: a dashboard home screen, one consistent layout for every operation, real progress only. Details, colour palette and environment switches (`NO_COLOR`, `AUTOVAULT_COLOR`, `AUTOVAULT_PROGRESS`): [`docs/UI_REDESIGN.md`](docs/UI_REDESIGN.md).

## Limitations
* Local backups only – no remote/cloud copy, no encryption, no compression of incremental snapshots.
* Hard-linked files are shared between snapshots: silent corruption of a shared file affects all snapshots that contain it (detected by verification, not repaired). Keep a second copy elsewhere.
* Incremental snapshots protect regular-file content in the manifest; symlinks and permissions are preserved by rsync but not hashed.
* One backup source per configuration; file names containing `|`, `%` or newlines in the *source directory path* are rejected (catalogue/cron safety).
* Cron schedules use the system time zone; a missed run (machine off) is not repeated.
* The ledger proves that history was not changed *inconsistently*. An attacker who rewrites the ledger, the head file and every backup together cannot be detected; keep a copy of the chain head (shown by `--audit`) somewhere else, e.g. printed or in an e-mail.
* A drill proves a full-backup file against the live source only if that file is unchanged since the backup (mtime at or before the backup, same size); otherwise only size is compared. A live file with a preserved old date and different content of the same size is reported as DIFFERENT.
* `recover.sh find` and `--find-backups` only look for an AutoVault catalogue on mounted drives (depth 4) and list unmounted partitions with mount hints; they cannot read an unmounted or encrypted disk. If the whole disk is lost the rescue kit is lost too: keep the remote copy.
* The health score is a checklist of evidence with fixed, non-scientific weights. It does not re-hash backups, never connects to an ssh target (it trusts the log of the last successful copy), and judges a local second copy by presence only.
* Not tested: ssh to a real host (stand-in rsync/ssh only), real e-mail, `notify-send`, NTFS targets, Kali itself (Debian-family sandbox).

## Future scope
GPG encryption, multiple sources/profiles, ransomware / anomaly guard, per-file history (`--history`),  `systemd` timer alternative, size-based retention, a second integrity layer (par2) for self-repair.
