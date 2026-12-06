# rclone-google-drive-backup
# Google Drive Backup with rclone — Runbook (one per organization)

Eric R. Hall, Hall Technology Consulting, 2026

*A generic example runbook, generalized from a working setup used by several small nonprofits. It accompanies the example script `org-backup.sh`. Adapt the names, paths, and cadences to your organization, and keep one filled-in copy per organization you back up.*

## The shape of it

Every organization ("tenant") gets a completely separate backup, with nothing shared between tenants:

- Its own **encrypted** rclone config file: `~/.config/rclone/tenants/<tenant>.conf`  
- Its own Google **OAuth client**, owned by an account in that organization  
- Its own **sign-in** (an account in that organization), scope **drive.readonly** — the backup can read Drive but can never change or delete anything in it  
- Its own **base remote**, named after the tenant (for example `exampleorg`) — never `drive`  
- Its own **password manager entry**, holding the config passphrase, the client ID and secret, the sign-in account, the config file location, and an attached copy of the config file  
- Its own **script**, `~/scripts/<tenant>-backup.sh` (with a spare copy kept in the backup folder)  
- Its own **backup folder** on the external drive: `/Volumes/<BackupDrive>/<Tenant>_Google_Drive_Backup/`

Inside the backup folder: one folder per Shared Drive holding the current copy, `_versions/<Drive>/<date>/` holding the previous copy of anything a run replaced, and `_logs/` holding one log per run.

The script **never deletes anything, on either side**. A file renamed or moved in Drive leaves its old copy sitting in the backup; that is deliberate. When a file changes in Drive, the old local copy is moved into `_versions` before the new one lands — so if Drive ever fills with ransomware-encrypted files and a backup runs before anyone notices, the good versions survive. How far back that protection reaches depends on how many dated folders have been kept; retention is managed by pruning the dated folders by hand (see Routine checks), never by the script.

Google Docs, Sheets, Slides and Drawings are saved in rclone's default export formats (.docx, .xlsx, .pptx, .svg). Everything saved — current copies and `_versions` alike — is in those ordinary Office formats, which open in Word, Excel, LibreOffice or Pages with no Google account involved. That is deliberate: the whole backup stays usable if Google access is ever lost.

**Known limitation — Google-native files.** A Doc, Sheet or Slide has no fixed file in Drive. The export is generated fresh at each download and is not reliably identical from one download to the next, and the native file carries no checksum for rclone to check it against — so rclone cannot prove the file unchanged, and a large share of a drive's native files re-export on every run, changed or not. Measured on one tenant in November 2026: 808 of the 809 files replaced in one full run were .docx/.xlsx re-exports, alongside thousands of timestamp-only updates. Consequences a successor should expect — none of them faults: a run takes minutes even when nothing really changed; the "changed files" count in a log is mostly this churn; and `_versions` grows a little on every run, which is accepted — retention is handled by pruning its dated folders by hand (see Routine checks), not by limiting what the script saves. Treat the saved versions of native files as a safety net against a bad overwrite, not as an edit history — a native file's real revision history lives in Drive itself, and it survives any one person's account being deleted, because a Shared Drive owns its files. What the local export copy covers is the history and the file being lost together: a deleted file, a deleted Shared Drive, or the organization losing its Workspace. Uploaded files (PDFs, Office files, images) have real checksums and behave conventionally: they transfer, and version, only when they genuinely change. If clean per-file version history for native documents ever becomes a hard requirement, rclone cannot provide it and a different tool (a Workspace backup service that versions through Google's API) would be needed; for these tenants the judgement is that a current, complete, independent copy matters more and the cost of a true API-based 3rd party service is usually prohibitive for the size of the organization. not by limiting what the script saves.

Treat the saved versions of native files as a safety net against a bad overwrite, not as an edit history — a native file's real revision history lives in Drive itself, and it survives any one person's account being deleted, because a Shared Drive owns its files. What the local export copy covers is the history and the file being lost together: a deleted file, a deleted Shared Drive, or the organization losing its Workspace. Uploaded files (PDFs, Office files, images) have real checksums and behave conventionally. These files transfer, and version, only when they genuinely change. If clean per-file version history for native documents ever becomes a hard requirement, rclone cannot provide it and a different tool (a Workspace backup service that versions through Google's API) would be needed; for these tenants the judgement is that a current, complete, independent copy matters more and the cost of a true API-based 3rd party service is usually prohibitive for the size of the organization.

**Not covered:** Google Forms, Sites and Jamboards (they don't export), comments and version history inside Docs, sharing permissions, Gmail and Calendar — and Google Groups, which have their own lane at the end of this runbook. The backup is only as current as the last run.

## 

## Per-tenant reference

Fill in one row per tenant as it is set up.

| Tenant | Config file | Base remote | Combine remote | Sign-in account | Backup folder | Script |
| :---- | :---- | :---- | :---- | :---- | :---- | :---- |
| Example org | \~/.config/rclone/tenants/example-org.conf | Example org | — (script uses drive IDs) | [backup@example.org](mailto:backup@example.org) | ExampleOrg\_Google\_Drive\_Backup | org-backup.sh |

Password manager entries are named "rclone — `<domain>" (for example, "rclone — example.org").`

## One-time setup, per tenant

Do this once per tenant, signed in as an account in that organization that can see every Shared Drive to be backed up.

1. **Install rclone**

   1. On Mac OS: `brew install rclone`, then `rclone version` to confirm.

   2. In Windows Powershell: `winget install Rclone.Rclone` If it asks, accept source arguments or add Append the `--accept-source-agreements --accept-package-agreements` flags to proceed seamlessly.

2. **Create the tenant's own OAuth client** (rclone's built-in client is shared by all users and gets throttled).

   1. In Google Cloud Console (console.cloud.google.com), signed in as an organization admin account, create a project owned by the organization (name it for the tenant, e.g. "Example Org rclone backup") and enable the **Google Drive API**.  
   2. Set up the OAuth consent screen with audience **Internal**, so no Google verification is needed.  
   3. Create credentials of type **OAuth client ID → Desktop app**.  
   4. **Immediately** save the client ID and secret in the tenant's password manager entry. Do not rely on finding them later as this is not possible. They also live inside the encrypted config, but the password manager is the record of choice.  
3. **Create the tenant's encrypted config file and its base remote.**

   1. Run `rclone --config ~/.config/rclone/tenants/<tenant>.conf config`.  
   2. Choose **s** and set a configuration password — unique to this tenant. Save it in the password manager entry now.  
   3. Choose **n** (new remote) and name it after the tenant. Never name it `drive`.  
   4. Storage type: **drive**. Paste the tenant's client ID and secret. Scope: **drive.readonly**.  
   5. Accept the defaults for the advanced settings, then let it open a browser and sign in as the tenant's account.  
   6. When asked about a Shared Drive, answer **n**. The next steps handle Shared Drives.  
   7. Quit the config menu. Then finish the password manager entry: passphrase, client ID and secret, sign-in account, config file location and attach a copy of the `.conf` file itself, if your password manager supports attachments (KeePass/Strongbox, 1Password and paid Bitwarden do; Apple Passwords and Google Password Manager do not). If yours doesn't, keep the file in a folder named in the entry instead — the file is encrypted, so the passphrase in the entry is what protects it. **Re-attach a fresh copy whenever the config changes** (new remote, reconnect, aliases added); config \+ passphrase together are everything needed to run the backup from a different computer.  
4. **List the Shared Drives.** Run:

```
rclone --config ~/.config/rclone/tenants/<tenant>.conf backend drives <tenant>: -o config
```

   It prints a config block for each Shared Drive (an "alias" remote) and a final "combine" block that joins them. **Treat this output as a reference for drive names and IDs only. Useful when using the script to backup individual drives. Do not paste the blocks into the config file.** The file is encrypted, and plain text appended to it makes the whole config unreadable. The next step adds the same remotes the safe way.

5. **Create one alias remote per Shared Drive, plus the combine.** For each printed block, run one command like:

```
rclone --config ~/.config/rclone/tenants/<tenant>.conf config create "Board" alias remote "exampleorg,team_drive=REPLACE_WITH_DRIVE_ID,root_folder_id=:"
```

   using that drive's exact name and `team_drive` ID from step 4\. Then create the combine, named **`<tenant>-alldrives`**:

```
rclone --config ~/.config/rclone/tenants/<tenant>.conf config create <tenant>-alldrives combine upstreams '"Drive One=Drive One:" "Drive Two=Drive Two:"'
```

   listing every alias from the printed combine block, in the same form. Decide deliberately about test drives: leave them out of both the aliases and the combine if they should not be part of the tenant's backup picture. You will be asked for the configuration password as the commands run; that is expected.

6. **Check it.**

```
rclone --config ~/.config/rclone/tenants/<tenant>.conf lsd <tenant>-alldrives:
```

   You should see one folder per Shared Drive. (`rclone --config <path> listremotes` shows every remote in the config if a name needs checking.)

   The aliases and the combine are for looking at the tenant's drives by name. The backup script itself works from the base remote plus each drive's ID (step 4's output is where those IDs come from), so record the name-and-ID list in the tenant's drive list file.

7. **Create the tenant's backup script.** Do this after the combine checks out (step 6\) and before the first scripted run — the raw combine command is a stopgap, not the finished setup, because it overwrites changed files in place with no `_versions` safety net. Start from the example script (`org-backup.sh`) and fill in the tenant's own config path, base remote name, backup folder, and drive list (smallest first, largest last), plus any per-drive exclusions the tenant has decided on. Then `chmod +x ~/scripts/<tenant>-backup.sh` (copying the file onto the Mac drops the executable bit), put a spare copy in the backup folder, and prove it with the script's own `--dry-run` before its first real run.

**When a new Shared Drive is created later:** repeat steps 4–7 for the new drive — create its alias, recreate the combine with the complete upstreams list including the new drive, and add the drive (name and ID) to the script's drive list. Then re-attach the updated config to the password manager entry.

## The backup script

One script per tenant: `~/scripts/<tenant>-backup.sh` on the backup computer, with a spare copy in the backup folder itself. Moving a script onto the computer does not preserve its executable bit (Mac) — after copying, run `chmod +x ~/scripts/<tenant>-backup.sh` (or invoke it with `bash`). This step isn't necessary for PowerShell — Windows has no executable bit — but a Windows machine may refuse to run the script until its execution policy allows local scripts: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once. A generic example script accompanies this runbook — [org-backup.sh](org-backup.sh) — the same script with the tenant-specific values left as marked placeholders. Start from it rather than from a blank page.

What the script does:

* Checks the external drive is mounted and the tenant's config file exists, and stops with a plain message if not.  
* Asks for the config passphrase once (typing invisible), holds it only in that Terminal window's memory, and clears it when the script ends.  
* For each drive in its list, runs `rclone copy <tenant>: <backup folder>/<Drive>` with `--drive-team-drive <id>`; on real runs it passes `--backup-dir <backup folder>/_versions/<Drive>/<date>` so replaced files are preserved first. One drive failing does not stop the others; the end-of-run summary names any failures, and a single drive can be re-run by name.  
* Writes a full log to `_logs/backup-<date-time>.log` in the backup folder.  
* At the end of a full real run (not a dry run, not a single-drive run), records the backup drive's free space in `_logs/free-space-history.tsv` and reports it in the summary: free space now, how much was used since the last run, and the average use per run over the last five runs. That rate is the early warning for pruning — see Routine checks.  
* On real runs, counts the macOS sidecar files under the backup folder and reports the count in the log when there are any. Finder and other Mac apps create these on drives that aren't Mac-formatted (exFAT, say): a `.DS_Store` file in folders they open, and a `._` twin for files whose extended attributes have nowhere else to live. They are not backup content and rclone never creates them; the script only counts them — it never deletes them. To remove them yourself: `find "/Volumes/<BackupDrive>/<Tenant>_Google_Drive_Backup" \( -name '._*' -o -name '.DS_Store' \) -type f -delete`

Usage:

```
~/scripts/<tenant>-backup.sh               # all drives
~/scripts/<tenant>-backup.sh "Drive Name"   # one drive only
~/scripts/<tenant>-backup.sh --dry-run      # report what WOULD change, copy nothing
```

## Running a backup

Runs are started by hand in Terminal or Powershell; no tenant is on an automatic schedule yet. (A schedule can be added per tenant once that organization has approved the arrangement.)

1. Plug in the external drive and confirm the tenant's backup folder is there.  
2. For a new tenant, or after any setup change, do a dry run first and read what it proposes.  
3. Be sure to edit the script to target the correct mounted drive when plugged in.  
4. Run the script; type the passphrase when asked.  
5. Read the summary at the end. "All drives completed" is success. A failed drive names itself — re-run just it by name.  
6. **Stop condition:** if a dry run suddenly shows thousands of files changing on a drive that should be quiet, *do not run the real backup*. That pattern is what an encryption attack (or a mass accidental edit, or pointing at the wrong remote) looks like. Leave everything as it is and investigate. A few hundred Google-native re-exports (see the limitation note) are normal and are not this alarm; the alarm is thousands of *uploaded* files changing, or a transfer size far beyond the usual few tens of megabytes.  
7. Eject the external drive.

## Routine checks

| How often | Check | What good looks like |
| :---- | :---- | :---- |
| After every run | The summary at the end of the run, and the newest log in `_logs/` | "All drives completed"; no ERROR lines beyond a one-off network error |
| Monthly | Open a few recent files from the per-drive folders | They open and match what's in Drive |
| Quarterly | Do a practice restore (next section) | You can find and open an old version |
| Quarterly | Check free disk space on the backup drive | Plenty of room for growth plus `_versions` |
| After every run | The free-space report at the end of the summary | Free space shrinking at the usual per-run rate. A sudden jump in the rate is worth a look before the next run |
| When comparing the backup against Drive by hand (e.g. `rclone check`) | Exclude the macOS sidecars: `--exclude "._*" --exclude ".DS_Store"` | The comparison reflects backup content only, not Finder artifacts |
| When free space runs low | Prune `_versions` by hand: delete whole date folders, oldest first, always sparing the newest few | Done by a person, folder by folder — never automatic, and the script itself never deletes |

## Restoring files

- **This is a manual process** as the script does not handle restores.  
- **Most recent copy** of any file: in the backup folder, in that Shared Drive's folder.  
- **Older version of a changed or damaged file:** look in `_versions/<Drive>/` for the dated folder from the run that replaced it. How far back the dated folders reach depends on when they were last pruned by hand.  
- **Find every saved version of a file:** `find "/Volumes/<BackupDrive>/<Tenant>_Google_Drive_Backup/_versions" -name "Budget*"`  
- **Put a file back into Drive:** upload it through the drive.google.com web page. A .docx, .xlsx or .pptx can be opened as a Google file from there. The backup remote is read-only by design, so rclone itself can't write back.  
- **Whole Shared Drive lost:** upload that drive's folder from the backup into a new Shared Drive, then re-apply the sharing (sharing isn't part of the backup) — and treat the new drive as a new Shared Drive in the setup steps, so the alias, combine and script include it.

## Troubleshooting

| Symptom | Likely cause | Fix |
| :---- | :---- | :---- |
| `didn't find section in config file ("drive")` or a similar name | Wrong remote name, or the command pointed at the wrong config. The remote's name goes before the colon | Run `rclone --config <path> listremotes` on the same config to see the names it actually holds, and use the tenant's name |
| Script stops at the start: config not found | The config file is missing from `~/.config/rclone/tenants/` | Restore it from the copy attached to the tenant's password manager entry, to exactly that location |
| Passphrase rejected | Each tenant has its own passphrase | Use the one in that tenant's password manager entry |
| invalid\_grant or token errors in the log | The sign-in expired or was revoked | `rclone --config <path> config reconnect <tenant>:` and sign in in the browser as the tenant's account |
| Access needs to be revoked (lost computer, role change) | — | Sign in as the tenant's account → Google Account → Security → Third-party access → remove the rclone entry. The backup stops until reconnected by whoever then holds the role |
| rateLimitExceeded / repeated 403 errors | Too many requests, or the remote fell back to rclone's shared client | Usually clears on its own; if it persists, confirm the remote uses the tenant's own OAuth client (step 2\) |
| "external drive not found" | Drive unplugged or renamed | Plug it in, or fix the mount path in the script |
| A Shared Drive is missing from the backup | It was created after setup | Do the "new Shared Drive" steps under setup |
| One file errors on every run, everything else clean | A single problem file (permissions, a blocked export) | Note it in the tenant's drive list as a known exception so it isn't re-investigated each run |

## The Groups lane (Takeout, separate from rclone)

rclone does not see Google Groups. Where a tenant's Groups matter, cover them separately with a scheduled [Google Takeout](https://support.google.com/accounts/answer/3024190?hl=en) from an org-controlled account (for example: every 2 months, delivered with "Add to Drive," pulled down to the backup drive, and the Drive copy then deleted). Two conditions make that export complete:

- **An org-controlled account is an Owner of every group.** Only a group's owners can download its messages and membership; managers and members cannot. A Workspace admin can set roles in the Admin console if a group is missing its org owner.  
- **Conversation history is ON in every group.** Messages sent while history is off are never archived in the group and no export can recover them as group records.

Deleting a group destroys its messages permanently — not even Google Vault will preserve them. Repeat the ownership \+ history check whenever a group is created or people change roles.

## Handing off to someone else

The password manager entry is the succession kit. Handing over a tenant's backup means handing over:

☐ This runbook and the tenant's script.  
☐ The tenant's password manager entry: config passphrase, OAuth client ID and secret, sign-in account, config file location, and the attached copy of the config file (confirmed current).  
☐ Custody of the sign-in account itself, transferred per the organization's own process — the backup's sign-in rides on that account.  
☐ If the tenant uses the Groups lane: confirmation that the incoming holder's org account is an Owner of every group, with conversation history on.

The incoming holder restores the config on their computer, plugs in the backup drive, and runs one backup **while the outgoing person watches**. If they can run it from this runbook alone, the handover is complete. Update the password manager entry to name the new holder.Generic script to backup a Google Drive
