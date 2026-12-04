# AutoVault – Requirements, Design Decisions and Architecture

This document covers Phases 1–3 of the development plan: what the two PDFs require, where they leave gaps, and the architecture that results.

## 1. Understanding of the project

AutoVault is a **terminal-only Linux backup and disaster-recovery utility written in Bash** that glues together standard tools (`tar`, `gzip`, `rsync`, `sha256sum`, `find`, `cron`) into one controlled workflow. The proposal's key idea: *verification and recovery are first-class stages* – a backup only counts if it can be verified and restored.

## 2. Requirements checklist (from both PDFs + master prompt)

| # | Requirement (source) | Where implemented | Tested by |
|---|---|---|---|
| R1 | Full timestamped `tar.gz` backups (Guide §7, Proposal §2) | `backup.sh › backup_full` | Test 01 |
| R2 | Incremental backup using rsync (Proposal §2/§6) | `backup.sh › backup_incremental` | Tests 02-05 |
| R3 | SHA-256 checksum per backup, VERIFIED/FAILED, detect tampering (Obj. 2) | `verify.sh` | Tests 07-08 |
| R4 | Catalogue with timestamps and status (Guide §2) | `catalogue.sh` (`catalogue.db`) | Tests 06, 11 |
| R5 | List / verify / restore / delete backups (Guide §2) | menu 3/4/5/6 | Tests 06-12 |
| R6 | Restore, safely, into restore dir (Obj. 3) | `restore.sh` | Tests 09-10, 19 |
| R7 | Retention cleanup via `RETENTION_DAYS` (Obj. 3) | `cleanup.sh` | Test 12 |
| R8 | Cron scheduling, `./autovault.sh --backup >> logs/cron.log 2>&1` (Guide §9) | `scheduler.sh`, `autovault.sh --backup` | Test 13 |
| R9 | Central log with timestamps, `>>` (Guide §5) | `logger.sh` | all |
| R10 | Config file, no hard-coded paths (Guide §6) | `config/autovault.conf`, `config.sh` | Test 20 |
| R11 | Startup dependency check with clear error (Proposal §6 note) | `utils.sh › check_dependencies` | Test 16 |
| R12 | ≥ 10 catalogued backup sets; ≥ 1 tampered backup detected; 1 automated backup; 1 verified restore (Proposal §4) | – | Tests 08, 09, 10, 11, 13 |
| R13 | interactive menu (1-9, 0 = Exit) | `autovault.sh › main_menu` | Tests 17-18, 29 |
| R14+ | single-file restore, restore by date, dry run, remote copy, alerts | `restore.sh`, `catalogue.sh › cat_find_by_date`, `backup.sh › backup_dry_run`, `remote.sh`, `alert.sh` | Tests 24-29 |
| R14 | Input validation, quoting, no `eval`, safe temp files, exit codes, no sudo | everywhere | Tests 14-21 |
| R15 | Invalid source, permissions, missing dependency, invalid menu input | | Tests 14-17 |

## 3. Gaps and inconsistencies found in the PDFs (and how they are resolved)

| # | Finding | Resolution |
|---|---|---|
| G1 | Guide Step 5 uses `find -mtime +7 -delete` on `*.tar.gz`. File **mtime** can change (copying, restoring) and it knows nothing about checksums, metadata or incremental chains. | Retention is driven by the **catalogue creation time**. `find` is still used – for stale temp files and for building snapshot manifests. |
| G2 | The Guide stores only a checksum *file* but says nothing about *which* backup it belongs to or its status. | Checksum file name = backup name + `.sha256`; status is stored in the catalogue. |
| G3 | Guide Step 2 archives `$HOME/Documents` with an absolute path; `tar` then stores `home/user/Documents/...`. | We archive with `-C parent basename`, so the archive holds `Documents/...` and restores cleanly anywhere. |
| G4 | Guide Step 4 extracts an archive blindly (`tar -xzf`). A crafted archive could write outside the target ("tar slip"). | Contents are validated before extraction (absolute paths, `..`, write-through-symlink are refused). |
| G5 | Guide's `if [ $status -eq 0 ]` pattern would register a backup as successful even if only `gzip` failed in a pipe. | `set -o pipefail` + `PIPESTATUS` for `tar \| gzip`; the archive is read back and checksummed before it is catalogued. |
| G6 | "Incremental" is not specified anywhere beyond "tar/rsync". A plain `rsync` copy is *synchronisation*, not a restorable history. | rsync **hard-link snapshots** (`--link-dest`) – see §6. |
| G7 | The master prompt says "never delete a full backup if an incremental depends on it", but with hard-link snapshots no *physical* dependency exists. | We keep the *logical* dependency in the catalogue (`PARENT`) and still enforce the rule (see §7). Conservative, and teaches the concept. |
| G8 | Proposal: "keep 3-4 day scope". Config/loader, catalogue, utils are extra modules. | Added only `utils.sh`, `config.sh`, `catalogue.sh` (explained below); everything else matches the proposed tree. |
| G9 | Target platform in the Guide is Fedora/Ubuntu/Debian; the prompt says Kali. | Pure Bash + coreutils; Kali needs `rsync` and `cron` installed (not always present by default). |

## 4. Folder structure and the purpose of every file

```
autovault/
├── autovault.sh          main program: menu + CLI dispatcher
├── config/autovault.conf settings (parsed, never executed)
├── modules/
│   ├── utils.sh          [added] exit codes, dependency check, safe-path helpers, lock, temp tracking
│   ├── ui.sh             [added] terminal styling: palette, layout, progress, prompts (presentation only)
│   ├── alert.sh          [added] failure / success alerts: alerts.log, e-mail, desktop popup
│   ├── remote.sh         [added] verified push-only copy of backups to a second location
│   ├── config.sh         [added] safe config parser + validator
│   ├── logger.sh         logging + log viewer
│   ├── catalogue.sh      [added] metadata database + backup listing
│   ├── backup.sh         full + incremental backup
│   ├── verify.sh         SHA-256 create / verify
│   ├── ledger.sh         hash-chained history + --audit
│   ├── drill.sh          restore drills
│   ├── rescue.sh         rescue kit + drive finder
│   ├── health.sh         Vault Health score (read-only)
│   ├── restore.sh        safe restore
│   ├── cleanup.sh        retention policy
│   └── scheduler.sh      cron integration
├── backups/              archives (*.tar.gz), snapshots (incr_*/), catalogue.db, .seq, lock file
├── checksums/            one <backup-name>.sha256 per backup
├── logs/                 autovault.log (events), cron.log (output of scheduled runs)
├── restore/              restore_<ID>_<time>/ folders
├── tests/run_tests.sh    automated test suite (34 tests, 422 checks)
├── docs/                 this documentation
├── README.md
└── .gitignore            keeps backups/logs out of Git
```

| File | Stores / does | Accessed by | Interacts with |
|---|---|---|---|
| `autovault.sh` | nothing persistent; start-up, menu, CLI | user, cron | loads every module |
| `config/autovault.conf` | all paths and policy settings | `config.sh` (read) | every module via global variables |
| `utils.sh` | helper functions | all | – |
| `ui.sh` | nothing (terminal output only) | all (formatting) | `utils.sh` |
| `alert.sh` | `alerts.log` | scheduled run, `verify.sh`, `remote.sh` | `utils.sh`, `logger.sh` |
| `remote.sh` | `<REMOTE_TARGET>/backups`, `/checksums` | menu 9, `--sync-remote`, scheduled run | `utils.sh`, `logger.sh`, `alert.sh` |
| `ledger.sh` | `backups/ledger.chain`, `checksums/ledger.head` | backup / cleanup (record), `--audit`, scheduled run | `catalogue.sh`, `alert.sh`, `logger.sh` |
| `drill.sh` | `logs/last_drill.txt`, temp folder `restore/.drill_*` | `--drill`, verify menu, scheduled run | `verify.sh`, `catalogue.sh`, `alert.sh` |
| `rescue.sh` | `backups/RESCUE/*` | backup, cleanup, `--rescue-kit`, `--find-backups` | `catalogue.sh`, `logger.sh` |
| `health.sh` | nothing (read-only) | `--health`, dashboard, verify menu | `catalogue.sh`, `ledger.sh` (hash helper), `drill.sh` (state file) |
| `config.sh` | – | `autovault.sh` | `utils.sh` (messages), `scheduler.sh` (cron-expression check) |
| `logger.sh` | appends `[time] [LEVEL] message` to `autovault.log` | all (write), user (view) | – |
| `catalogue.sh` | `backups/catalogue.db`, `.seq` | backup (add), verify (status), restore/cleanup (read/remove) | – |
| `backup.sh` | writes archives/snapshots | `autovault.sh` | `verify.sh` (checksum), `catalogue.sh`, `logger.sh` |
| `verify.sh` | writes/reads `checksums/*.sha256` | backup, restore, `autovault.sh` | `catalogue.sh` (status) |
| `restore.sh` | writes `restore/restore_*` | `autovault.sh` | `verify.sh` first, `catalogue.sh` |
| `cleanup.sh` | deletes backups + checksums + catalogue lines | `autovault.sh`, scheduled run | `catalogue.sh` |
| `scheduler.sh` | the user's crontab (only the tagged line) | `autovault.sh` | `crontab`, `logger.sh` |

### Catalogue format (`backups/catalogue.db`)
Pipe-delimited, one line per **successful** backup: `ID|TYPE|NAME|EPOCH|CREATED|SIZE|DELTA|PARENT|SOURCE|VERIFY|VERIFIED_AT`.
Why a file and not filename parsing? Filenames cannot carry the parent, verification status, source path or "new data stored" figure. Why not a database? The assignment forbids it; a text file is `grep`/`awk`-friendly and demonstrates Bash text processing.

## 5. Architecture diagrams

### 5.1 Module architecture

```mermaid
flowchart TD
    U([User / cron]) --> M["autovault.sh<br/>menu + CLI dispatcher"]
    M --> CFG["config.sh<br/>reads config/autovault.conf"]
    M --> B["backup.sh"]
    M --> V["verify.sh"]
    M --> R["restore.sh"]
    M --> C["cleanup.sh"]
    M --> S["scheduler.sh"]
    M --> L["logger.sh"]
    B -->|"tar + gzip / rsync"| BK[("backups/")]
    B --> V
    V -->|sha256sum| CK[("checksums/")]
    B --> CAT["catalogue.sh"]
    V --> CAT
    R --> CAT
    C --> CAT
    CAT --- DB[("backups/catalogue.db")]
    R -->|verify first| V
    R -->|"tar -x / rsync"| RS[("restore/")]
    C -->|"find / rm (guarded)"| BK
    C --> CK
    S -->|crontab| CR{{"cron daemon"}}
    CR -->|"autovault.sh --backup"| M
    B & V & R & C & S --> L
    L -->|">>"| LOG[("logs/autovault.log")]
    CR -->|">> cron.log 2>&1"| CL[("logs/cron.log")]
    U2["utils.sh<br/>(helpers for all modules)"] -.-> B & V & R & C & S & CAT
```

### 5.2 How a user request travels (workflow)

```mermaid
flowchart TD
    A([Start autovault.sh]) --> B[Locate AUTOVAULT_HOME, source modules]
    B --> C{Arguments?}
    C -- "--help / --version" --> Z1([Print and exit])
    C -- none --> D
    C -- "--backup, --list, --restore ..." --> D
    D[Check dependencies] -->|missing| E1([Exit 3 + apt hint])
    D --> F[Parse + validate config]
    F -->|invalid| E2([Exit 2])
    F --> G[Create dirs, open log, init catalogue]
    G -->|not writable| E3([Exit 4])
    G --> H{Interactive?}
    H -- yes --> I[Show menu, read choice]
    I -->|invalid| I
    I -->|1-8| J
    I -->|9 / Ctrl+D| Z2([Goodbye, exit 0])
    H -- "no: CLI action" --> J
    J["Take lock (flock)"] -->|busy| E4([Refuse, exit 1])
    J --> K[Run module: validate - work in TEMP - verify - rename - catalogue]
    K --> L2[Write log line]
    L2 --> M2[Print result and exit code]
    M2 -->|menu| I
```

### 5.3 Backup safety pipeline (full backup)

```mermaid
flowchart LR
    P[Preflight:<br/>source, perms,<br/>space, paths] --> T["tar | gzip → .tmp_ file"]
    T --> RB[Read-back test<br/>tar -tf]
    RB --> MV["mv → final name<br/>(atomic rename)"]
    MV --> SH[sha256sum → checksums/]
    SH --> CT[Add catalogue line]
    CT --> VF[Auto-verify]
    T -. failure .-> X[Remove temp,<br/>log ERROR,<br/>NOT catalogued]
    RB -. failure .-> X
    SH -. failure .-> X
```

## 6. How the incremental backup works (rsync hard-link snapshots)

```
source/ ──rsync --link-dest=incr_T1──▶ incr_T2/     (T2 > T1)
```

* **First run** (no usable previous snapshot): rsync copies everything → a *baseline* snapshot `incr_T1/`. It is recorded as `INCR` with `PARENT=-`.
* **Next run**: `rsync -a --link-dest=<previous snapshot> source/ new_snapshot/`.
  * file **unchanged** (same size/time/permissions) → *hard link* to the previous snapshot's file: **0 extra bytes**;
  * file **new or modified** → a real copy (the old version stays in the old snapshot);
  * file **deleted** in the source → simply **not present** in the new snapshot (still present in older ones).
* Each snapshot looks like a complete copy, so **any snapshot can be restored on its own**. `PARENT` in the catalogue records the chain `#2 → #3 → #4 → #5`.
* Work happens in `.tmp_incr_...`; the directory is renamed only after rsync succeeded and the manifest was written. An interrupted run therefore never damages the previous snapshot (rsync only *reads* it).
* A snapshot's integrity is protected by a **manifest** (`checksums/incr_*.sha256`, SHA-256 of every file). Verification rebuilds it and diffs, so modified, deleted **and added** files are detected.

**Storage implications.** Disk use ≈ one full copy + the changed data of every later run. The listing shows both: `Size` (logical) and `(+new data actually stored)`. Snapshots are *not* compressed (hard links need real files); full backups are.

**Restoration.** `restore.sh` verifies the chosen snapshot, prints the chain it belongs to (`#2 -> #3 -> #4 -> #5`), copies it with `rsync -a`, and then checks every restored file against the manifest. Because hard links make each snapshot self-contained, no "replay" of earlier increments is needed, and deleting an old snapshot does not break newer ones.

**Caveat (documented limitation).** Hard-linked files share one inode: silent corruption of a file *shared* by several snapshots affects all of them (Test 08 shows this: a corrupted shared file makes #4 and #5 fail). The checksum manifests detect it; for real protection keep a second copy on another disk.

## 7. Retention rules (`cleanup.sh`)

A set is deleted only if **all** hold: older than `RETENTION_DAYS` (catalogue time) · no *kept* backup lists it as `PARENT` (repeated until stable, so a whole old chain stays while its newest member is young) · it is not the newest backup of its type · its name matches the strict AutoVault pattern and resolves to exactly `BACKUP_DIR/<name>`. Manual cleanup shows the list and asks; `--cleanup --yes` (used after scheduled runs) does not.

## 8. Security decisions

| Decision | Reason |
|---|---|
| Config is **parsed**, not `source`d; whitelist of keys; no `eval` anywhere | a tampered config cannot execute code (Test 20) |
| Every variable quoted, `--` before paths, `mktemp` temp files in the destination, atomic `mv` | spaces/odd names are safe; half-written backups never appear |
| `umask 077` | backups of private files are not world-readable |
| No `sudo` needed | only the user's own files and `~/autovault` are touched |
| Backup directory may not be inside the source; filesystem root refused | prevents recursive self-backup / huge accidental backups |
| Catalogue names validated by regex before any path is built | a tampered catalogue cannot make cleanup delete foreign files (Test 12) |
| Restore: verify first, new directory every time, archive scanned for `/`, `..`, symlink write-through | no overwrite of originals, tar-slip defence (Test 19) |
| `flock` lock around every writer | cron and a manual run cannot corrupt the catalogue |
| Cron line: strict 5-field regex, single-quoted absolute paths, tagged comment | no injection via the schedule; unrelated jobs are never touched |
| `set -u` and `pipefail`, but not `set -e` | explicit exit codes per failure type; `-e` would abort the menu on the first non-zero status |

### Ledger format (`backups/ledger.chain`)
`SEQ|EPOCH|EVENT|ID|NAME|ARTIFACT_SHA256|PREV_HASH|HASH` with `HASH = sha256(PREV|SEQ|EPOCH|EVENT|ID|NAME|ART)`; the first `PREV_HASH` is 64 zeros. Events: `CREATE`, `DELETE`, `ADOPT` (backups that existed before the ledger, trusted once). The artifact hash is the archive hash (full) or the manifest hash (snapshot). `checksums/ledger.head` stores `SEQ HASH` of the newest entry in a different folder, so truncation and deletion of the ledger are visible. Limit: a consistent rewrite of ledger, head and all backups is undetectable without an external copy of the head hash.

### Health score (`health.sh`)
Weights: freshness 25, integrity 20, restore proof 15, history 15, second copy 15, schedule 5, rescue kit 5. It uses its own read-only copy of the ledger chain check, because `ledger_audit` prints, logs, alerts and may repair the head file, which a score must not do. Critical findings override the number (grade AT RISK, exit 5).

## 9. Exit codes

`0` success · `1` general failure · `2` bad usage/config · `3` missing dependency · `4` permission problem · `5` integrity failure · `6` not found · `130` interrupted (Ctrl+C).

## 10. Implementation strategy (order the code was written and why)

`utils` → `config` → `logger` → `catalogue` → `verify` → `backup` → `restore` → `cleanup` → `scheduler` → `autovault.sh` → `tests`. Lower layers never call higher ones, so each module could be tested alone; no function name or configuration variable was renamed between steps (the shared names are listed in `docs/VIVA_QA.md`, section "Function reference").
