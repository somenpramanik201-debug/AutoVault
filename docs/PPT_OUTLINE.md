# AutoVault – Presentation Outline (≈ 14 slides, 10-12 minutes)

Tip: one idea per slide, one terminal screenshot per technical slide (see SCREENSHOTS_CHECKLIST.md). Speaker notes are the bullet points.

| # | Slide | Content / what to say | Visual |
|---|---|---|---|
| 1 | **Title** | AutoVault – Automated Linux Backup, Integrity Verification & Disaster Recovery using Bash · CSET-213 · team names, faculty | ASCII banner screenshot |
| 2 | **Introduction** | Data loss causes: deletion, disk failure, corruption, malware. Linux has the tools; people lack a consistent, *verified* workflow. | one icon row |
| 3 | **Problem statement** | Manual backups are inconsistent; unverified; old ones pile up; careless restore overwrites data. | before/after list |
| 4 | **Objectives** | ≥10 catalogued backups · detect a tampered backup · restore + retention + cron with one automated run and one verified restore | 3 numbered boxes |
| 5 | **Existing problem** | Plain `tar`/`cp` scripts: no checksum, no catalogue, `find -mtime -delete` ignores backup chains, blind `tar -x` allows path traversal | comparison table: plain script vs AutoVault |
| 6 | **Proposed solution** | One menu / CLI tying tar, rsync, sha256sum, find, cron; verification and recovery are first-class steps | menu screenshot |
| 7 | **System architecture** | Module diagram: `autovault.sh` → backup / verify / restore / cleanup / scheduler / logger (+ catalogue, config, utils) | Mermaid diagram 5.1 |
| 8 | **Technologies used** | Bash, tar+gzip, rsync, sha256sum, find, awk/sed/grep, flock, cron, Git | tool → purpose table |
| 9 | **Module explanation** | one line per module; show the workflow diagram (request → validate → temp → verify → rename → catalogue → log) | Mermaid diagram 5.2 |
| 10 | **Implementation highlights** | (a) safe write: temp → read-back → atomic `mv` → checksum → catalogue; (b) incremental with `rsync --link-dest` and hard links (show `ls -li` inode); (c) chain-aware retention; (d) tar-slip defence | 2 code snippets + inode screenshot |
| 11 | **Testing** | 34 tests / 422 checks; all 16 required scenarios + security tests; ShellCheck clean | test-suite summary screenshot |
| 12 | **Results / live demo** | create → list → verify → tamper → FAILED → restore blocked → repair → restore OK → cron line + `cron.log` | demo screenshots in order |
| 13 | **Conclusion + limitations** | objectives met; local only, no encryption, shared hard links caveat | 3 bullets |
| 14 | **Future scope** | remote rsync over ssh, GPG encryption, single-file restore, email alerts, systemd timers · *Thank you / Questions* | – |

## Suggested 3-minute live demo script (practice it!)
1. `./autovault.sh` – show menu, enter `abc` (invalid input handled).
2. Option 1 → full backup → VERIFIED.
3. Edit a test file → option 2 (incremental) → show `~ modified`.
4. Option 3 → listing.
5. `echo x >> backups/backup_*.tar.gz` → option 4 → **FAILED**.
6. Option 5 on that ID → refused. Restore a good ID → show `diff -r`.
7. Option 7 → show the cron line; run it by hand; `tail logs/cron.log`.
8. Option 8 → log lines.
