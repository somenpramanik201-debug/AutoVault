# AutoVault – Step-by-Step Guide for Kali Linux (beginner friendly)

Every command below was executed in a clean home directory while preparing this guide; the sample output is real (timestamps/paths differ on your machine). Lines starting with `$` are what you type.

> **Golden rule:** use the dedicated test folder `~/autovault-testdata` for everything below. Never point AutoVault's *restore* or *cleanup* experiments at your real Documents folder.

## Stage 0 – Install the tools

Kali usually has `tar`, `gzip`, `sha256sum` and `find`, but not always `rsync` and `cron`.

```bash
$ sudo apt update
$ sudo apt install -y rsync cron shellcheck git zip unzip
$ sudo systemctl enable --now cron        # start the cron service now and at every boot
$ systemctl is-active cron                # should print: active
```

## Stage 1 – Get the project and set permissions

```bash
$ cd ~
$ unzip autovault.zip                     # creates ~/autovault   (or: git clone <your repo> autovault)
$ cd ~/autovault
$ chmod +x autovault.sh modules/*.sh tests/*.sh
$ ls -l autovault.sh                      # -rwxr-xr-x  ...  autovault.sh
```

Starting from an empty folder instead? The structure is created by `mkdir -p ~/autovault/{config,modules,backups,checksums,logs,restore,tests,docs}` and each file is then created with `nano <path>` and pasted from the delivered sources (see "File list" in the README). The zip already contains everything.

## Stage 2 – Create safe test data

```bash
$ mkdir -p ~/autovault-testdata/{docs,src}
$ echo "Project notes v1" > ~/autovault-testdata/docs/notes.txt
$ seq 1 500 > ~/autovault-testdata/docs/numbers.txt
$ printf '#!/bin/bash\necho "hello"\n' > ~/autovault-testdata/src/hello.sh
$ chmod 755 ~/autovault-testdata/src/hello.sh
$ find ~/autovault-testdata -type f
```

## Stage 3 – Configure

Point `SOURCE_DIR` at the test folder (one `sed` command, or edit with `nano config/autovault.conf`):

```bash
$ sed -i 's|^SOURCE_DIR=.*|SOURCE_DIR="$HOME/autovault-testdata"|' config/autovault.conf
$ grep -E '^[A-Z_]+=' config/autovault.conf
```

Key settings: `SOURCE_DIR`, `BACKUP_DIR`, `CHECKSUM_DIR`, `RESTORE_DIR`, `LOG_FILE`, `RETENTION_DAYS` (7), `COMPRESSION` (gzip), `CRON_SCHEDULE` ("0 20 * * *"). The file is *parsed*, not executed; allowed variables inside values are `$HOME` and `$AUTOVAULT_HOME` only. A wrong value stops AutoVault with a clear message (exit code 2).

## Stage 4 – Start the application

```bash
$ ./autovault.sh                 # interactive menu
$ ./autovault.sh --help          # all command-line options
$ ./autovault.sh --version
```

Menu: `1` Full backup · `2` Incremental · `3` List · `4` Verify · `5` Restore · `6` Cleanup · `7` Schedule · `8` Logs · `9` Exit. Press `Ctrl+C` during an operation: that operation is cancelled, its temporary files are removed, the lock is released and you return to the menu. `Ctrl+C` at the menu prompt leaves AutoVault. Every action also exists as a command-line option so you can script it (shown below with the equivalent option).

## Stage 5 – Full backup  (menu 1 / `--full`)

```bash
$ ./autovault.sh --full
```
```
AUTOVAULT / BACKUP ENGINE
Creating a full backup (tar + gzip)
────────────────────────────────────────────────────────────────────────────
  Source            /home/kali/autovault-testdata
  Destination       /home/kali/autovault/backups
  Compression       GZIP

  1/5   Validating source and destination
  2/5   Creating archive (tar + gzip)
  Progress  [████████████████████████████████████████] 100%  6 / 6 files
  3/5   Testing the new archive
  4/5   Generating SHA-256 checksum
  5/5   Updating backup catalogue

  ok    BACKUP COMPLETED

  Backup ID         1
  File              backup_2026-11-30_11-02-24.tar.gz
  Files processed   6
  Archive size      1.2 KB
  Checksum          SHA-256  backup_2026-11-30_11-02-24.tar.gz.sha256
  Duration          0s
  Integrity         VERIFIED  (SHA-256)
```
```bash
$ ls -l ~/autovault/backups ~/autovault/checksums
$ cat ~/autovault/checksums/*.sha256        # "<64 hex digits>  backup_....tar.gz"
```

## Stage 6 – Incremental backup  (menu 2 / `--incremental`)

First run = baseline; later runs store only what changed.

```bash
$ ./autovault.sh --incremental                           # baseline (copies everything)
$ echo "extra" > ~/autovault-testdata/docs/new.txt       # NEW file
$ echo "more"  >> ~/autovault-testdata/docs/notes.txt    # MODIFIED file
$ rm ~/autovault-testdata/docs/numbers.txt               # DELETED file
$ ./autovault.sh --incremental
```
```
  ok    BACKUP COMPLETED

  Backup ID         3   (after #2)
  Snapshot size     53 B   (new data stored: 28 B)
  Changes           1 new, 1 modified, 1 deleted, 1 unchanged
      ~ modified  docs/notes.txt
      + new       docs/new.txt
      - deleted   docs/numbers.txt
```
See the hard links yourself (same inode number = no extra disk space):
```bash
$ ls -li ~/autovault/backups/incr_*/src/hello.sh
1147010 -rwxr-xr-x 2 kali kali 25 Nov 30 11:14 .../incr_2026-11-30_11-14-10/src/hello.sh
1147010 -rwxr-xr-x 2 kali kali 25 Nov 30 11:14 .../incr_2026-11-30_11-14-11/src/hello.sh
```
(same inode `1147010` and link count `2` in both snapshots: one copy on disk)

## Stage 7 – List backups  (menu 3 / `--list`)

```bash
$ ./autovault.sh --list
```
```
ID   BACKUP NAME                        TYPE              CREATED             SIZE (new data)        INTEGRITY
1    backup_2026-11-30_11-14-10.tar.gz  Full              2026-11-30 11:14:10 1.2 KB                 VERIFIED
2    incr_2026-11-30_11-14-10           Incr (baseline)   2026-11-30 11:14:10 1.9 KB (+1.9 KB)       VERIFIED
3    incr_2026-11-30_11-14-11           Incr (after #2)   2026-11-30 11:14:11 53 B (+28 B)           VERIFIED
```

## Stage 8 – Verify integrity  (menu 4 / `--verify`)

```bash
$ ./autovault.sh --verify 1            # one backup  (also: latest, all)
$ ./autovault.sh --verify all
```

**Demonstrate corruption detection on a TEST backup:**
```bash
$ cp ~/autovault/backups/backup_*.tar.gz /tmp/good-copy.tar.gz       # safety copy
$ echo "tamper" >> ~/autovault/backups/backup_*.tar.gz               # damage it
$ ./autovault.sh --verify 1 ; echo "exit code: $?"
[  FAILED  ] Backup #1 integrity check FAILED: SHA-256 mismatch (stored 66c5046d..., actual 2e9489ca...)
exit code: 5
$ ./autovault.sh --restore 1           # refuses: "Restore aborted: the backup is corrupted"
$ cp /tmp/good-copy.tar.gz ~/autovault/backups/backup_*.tar.gz       # repair
$ ./autovault.sh --verify 1            # VERIFIED again
```

## Stage 9 – Restore  (menu 5 / `--restore ID`)

```bash
$ rm ~/autovault-testdata/docs/notes.txt          # "disaster"
$ ./autovault.sh --restore 1
  ok    RESTORE COMPLETED

  Restored to       /home/kali/autovault/restore/restore_1_20261130_110225
$ ls -R ~/autovault/restore/
$ cp ~/autovault/restore/restore_1_*/autovault-testdata/docs/notes.txt ~/autovault-testdata/docs/   # bring the file back
```
Files always go into a **new** folder, so nothing is overwritten; you copy back what you need. Incremental restore works the same (`--restore 3` prints the chain `#2 -> #3`).

## Stage 10 – Retention cleanup  (menu 6 / `--cleanup`)

AutoVault never deletes your *only* copy, so create a second full backup first, then make #1 look 10 days old (test helper) and clean up:
```bash
$ ./autovault.sh --full
$ bash tests/backdate.sh 1 10                     # test helper: pretend backup #1 is 10 days old
$ ./autovault.sh --cleanup                        # shows the list and asks y/N
$ ./autovault.sh --cleanup --yes                  # no question (what scheduled runs use)
```
Old backups that a younger incremental snapshot still depends on are listed as *"Expired but KEPT"*.

## Stage 11 – Schedule with cron  (menu 7 / `--install-cron`)

```bash
$ ./autovault.sh --install-cron "0 20 * * *"      # every day 20:00
$ ./autovault.sh --show-cron
$ crontab -l                                      # your own view: one line ending in  # AUTOVAULT
$ ./autovault.sh --remove-cron                    # removes only the AutoVault line
```
The installed line: `0 20 * * * '/home/kali/autovault/autovault.sh' --backup >> '/home/kali/autovault/logs/cron.log' 2>&1 # AUTOVAULT`.

**Demo for the examiner:** show the line, then run the same command by hand, then show the log:
```bash
$ /home/kali/autovault/autovault.sh --backup >> /home/kali/autovault/logs/cron.log 2>&1
$ tail ~/autovault/logs/cron.log
```
For a live "it really fired" demo temporarily use `./autovault.sh --install-cron "* * * * *"` (every minute), wait 60 s, check `tail ~/autovault/logs/cron.log`, then `--remove-cron`.

Cron syntax: `minute hour day-of-month month day-of-week` – `*` = every, `*/15` = every 15, `1-5` = range, `0,30` = list. Examples: `30 2 * * 1` Mondays 02:30 · `0 */6 * * *` every 6 h · `0 9 1 * *` 1st of month 09:00. (Menu 7 → option 8 shows this help.)

## Stage 12 – Logs  (menu 8 / `--logs N`)

```bash
$ ./autovault.sh --logs 15
[2026-11-30 11:02:24] [BACKUP] Full backup started: source=... file=backup_2026-11-30_11-02-24.tar.gz
[2026-11-30 11:02:24] [SUCCESS] Backup created: ID=1 file=backup_...tar.gz size=1220B
[2026-11-30 11:02:24] [VERIFY] Integrity verified: ID=1 name=backup_...tar.gz
$ grep -E 'ERROR|WARN' ~/autovault/logs/autovault.log
```

## Stage 12b – Extra features

**Restore one file or folder**
```bash
./autovault.sh --restore 3 --path docs/report.txt     # path is relative to the source folder
./autovault.sh --restore latest --path docs
```
In the menu (5) you are asked "Only one file or folder?" after choosing the backup. The result goes into `restore/restore_<ID>_<time>_partial/`.

**Restore by date**
```bash
./autovault.sh --restore --date 2026-11-30            # newest backup made on or before that day
./autovault.sh --restore --date "2026-11-30 14:30" --path docs/report.txt
```
In the menu type `date` instead of an ID.

**Dry run** – add `--dry-run` (or `-n`) to `--full`, `--incremental`, `--backup`, `--restore`, `--cleanup` or `--sync-remote` to see what would happen. Nothing is created, restored, deleted or copied.

**Remote copy (menu 9 / `--sync-remote`)** – set in the configuration file:
```
REMOTE_TARGET="user@server:/srv/autovault"   # or a folder such as /media/usb/autovault
REMOTE_SYNC="yes"                            # also copy after every scheduled backup
```
For `user@host` targets set up ssh key login first (`ssh-copy-id user@host`) and connect once manually so the host key is known. The copy is checked by checksum afterwards.

**Alerts** – `ALERT_ON="failure"` (default), `ALERT_EMAIL="you@example.com"` (needs `mail`, `mailx` or `sendmail`), `ALERT_DESKTOP="yes"`. Every alert is also appended to `logs/alerts.log`. Try it with `./autovault.sh --test-alert`.

**History audit (`--audit`)** – every backup and deletion is chained in `backups/ledger.chain`.
```bash
./autovault.sh --audit            # full: chain, head file, catalogue, and every backup on disk
./autovault.sh --audit quick      # chain, head and catalogue only
```
`AUDIT PASSED` prints a *chain head*; write it down somewhere safe. `BROKEN`, `TRUNCATED`, `DELETED`, `MISSING`, `UNRECORDED` or `ALTERED` means exit 5 and history was changed outside AutoVault. In the menu type `audit` at the verify prompt (menu 4).

**Restore drill (`--drill`)** – proves a backup can really be restored, not only that its checksum matches.
```bash
./autovault.sh --drill            # newest backup, DRILL_FILES random files (default 5)
./autovault.sh --drill all        # every backup
./autovault.sh --drill 3 --dry-run
```
Files are restored into a temporary folder that is deleted afterwards. Set `DRILL_AFTER_BACKUP="yes"` to drill after every scheduled backup. In the menu type `drill` at the verify prompt.

**Rescue kit** – `backups/RESCUE/` contains `recover.sh`, `README_RECOVERY.txt` and `BACKUP_INDEX.txt`. If Linux is lost, mount the drive that holds `backups/` and `checksums/` (any Linux live USB), then:
```bash
cd /media/usb/backups/RESCUE
./recover.sh find                      # look for AutoVault backups on drives
./recover.sh list
./recover.sh verify all
./recover.sh restore latest ~/recovered
./recover.sh restore 3 ~/recovered docs/report.txt
```
It needs only bash, tar, sha256sum, cp and awk, and refuses damaged backups and unsafe paths. In AutoVault: `./autovault.sh --find-backups`, `--rescue-kit`, or menu 9 → 5 / 6. Switch it off with `RESCUE_KIT="no"`.

**Vault Health score (`--health`)** – one number for how safe your data is.
```bash
./autovault.sh --health
```
Seven checks add up to 100: freshness 25 (≤ 26 h full marks), integrity 20, restore proof 15 (a passed drill within 30 days), history 15, second copy 15, schedule 5, rescue kit 5. The screen lists every check with its points and a short "how to improve" list. Grades: EXCELLENT ≥ 90, GOOD ≥ 75, FAIR ≥ 50, else AT RISK. A failed integrity check, damaged history or failed drill is CRITICAL: the grade is AT RISK and the exit code is 5 whatever the score is. The command changes nothing. It also appears on the dashboard, and at the menu 4 prompt type `health`.

## Stage 13 – Run the complete test suite

```bash
$ bash tests/run_tests.sh               # 34 tests / 422 checks, ~1 minute, uses a sandbox only
$ bash tests/run_tests.sh --real-cron   # additionally tests against your real crontab (restored afterwards)
$ bash -n autovault.sh modules/*.sh     # syntax check (silence = OK)
$ shellcheck -x autovault.sh modules/*.sh   # static analysis (silence = OK)
$ git init && git add . && git commit -m "AutoVault v1.0"     # optional version control
```

## Troubleshooting

| Message | Meaning / fix |
|---|---|
| `Missing required command(s): rsync` (exit 3) | `sudo apt install -y rsync` (the message prints the exact command) |
| `Source directory does not exist` (exit 6) | fix `SOURCE_DIR` in `config/autovault.conf` or use `--source DIR` |
| `BACKUP_DIR / CHECKSUM_DIR is inside SOURCE_DIR` | choose a source that does not contain `~/autovault` (not `~` itself) |
| `Another AutoVault operation is already running` | wait for the other run (cron or a second terminal) to finish |
| `The cron service does not appear to be running` | `sudo systemctl enable --now cron` |
| `Not enough free disk space` | free space or change `BACKUP_DIR` to a bigger disk |
| Nothing deleted by cleanup | backups are younger than `RETENTION_DAYS`, are the newest of their type, or are needed by a newer snapshot |
