<#
org-backup.ps1 - Google Drive backup for one organization (rclone, read-only)

Windows PowerShell version of org-backup.sh. An example script,
generalized from a working setup used by several small nonprofits.
It copies each of the organization's Shared Drives from Google Drive
to a local backup folder on an external drive. Only new/changed
files are transferred. Files that would be overwritten are preserved
first in a dated versions folder (_versions\<Drive>\<date>\), so a
bad run - including one that copies ransomware-encrypted files from
Drive - does not destroy the previous good copies.

This script NEVER deletes anything, on either side.

Before using it, fill in the four things marked EDIT below:
  1. CONFIG  - path to this organization's encrypted rclone config
  2. DRIVE   - the backup drive's volume label, and the backup
               folder's name on it
  3. REMOTE  - the name of the base remote inside that config
  4. DRIVES  - the Shared Drives: name and Drive ID, smallest first,
               largest last. Get the IDs from:
               rclone --config <config> backend drives <remote>:

Usage (from a PowerShell window in the folder holding this script):
  .\org-backup.ps1                      back up all drives
  .\org-backup.ps1 -Only "Board"        back up one drive only
  .\org-backup.ps1 -DryRun              report what WOULD change, copy nothing
  .\org-backup.ps1 -DryRun -Only "Board"
  .\org-backup.ps1 -Skip "Archive"      skip one or more named drives
  .\org-backup.ps1 -BackupRoot "E:\"    if the drive is not found by its label

If Windows refuses to run the script ("running scripts is disabled"),
allow local scripts for your user account once:
  Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned
or run this one time with:
  powershell -ExecutionPolicy Bypass -File .\org-backup.ps1

Requirements (see the companion runbook):
  - The external backup drive plugged in (found by its volume label).
  - rclone installed (see below).
  - An encrypted rclone config for THIS organization, whose remote
    signs in with read-only (drive.readonly) scope, copied to the
    EDIT 1 location (pass -ConfigPath if it lives somewhere else).
  - Its passphrase, kept in your password manager - the password
    manager entry is the succession kit: passphrase, credentials,
    and an attached copy of the config file itself.

Installing rclone on Windows (only needed if it is not already there):
  Easiest, using winget (built into current Windows 10/11):
      winget install Rclone.Rclone
    Then CLOSE and reopen PowerShell, and check:
      rclone version
  Manual alternative:
    1. Download the Windows 64-bit ZIP from https://rclone.org/downloads/
    2. Extract rclone.exe to a folder such as C:\rclone
    3. Add that folder to the user PATH (Settings > System > About >
       Advanced system settings > Environment Variables > Path).
    4. Reopen PowerShell and check:  rclone version
  WinFsp is NOT needed: this script only copies files; it never mounts
  a drive.

The passphrase is asked for once (typed invisibly) and held only in
this PowerShell process's memory. It is cleared when the script ends.
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [string]$Only,
    [string[]]$Skip,
    [string]$BackupRoot,
    [string]$ConfigPath
)

$ErrorActionPreference = 'Continue'

# --- Settings -------------------------------------------------------------
# EDIT 1: this organization's encrypted rclone config.
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $env:USERPROFILE '.config\rclone\tenants\example-org.conf'
}
# EDIT 2: the backup drive's volume label, and the backup folder's
# name on it. (Or pass -BackupRoot "E:\" to point at the drive
# directly and skip the label lookup.)
$VolumeLabel = 'BackupDrive'
$BackupFolderName = 'ExampleOrg_Google_Drive_Backup'
# EDIT 3: the base remote's name inside that config. Name it after the
# organization - never "drive".
$Remote = 'exampleorg'
$Today = Get-Date -Format 'yyyy-MM-dd'
$Stamp = Get-Date -Format 'yyyy-MM-dd-HHmmss'

# EDIT 4: the Shared Drives - name and Drive ID, smallest first,
# largest last.
$Drives = @(
    @{ Name = 'General'; Id = 'REPLACE_WITH_DRIVE_ID_1' }
    @{ Name = 'Board';   Id = 'REPLACE_WITH_DRIVE_ID_2' }
    @{ Name = 'Archive'; Id = 'REPLACE_WITH_DRIVE_ID_3' }
)

function Show-RcloneInstallHelp {
    Write-Host ''
    Write-Host 'STOP: rclone was not found on this computer.'
    Write-Host ''
    Write-Host 'Install it once, in a PowerShell window:'
    Write-Host '    winget install Rclone.Rclone'
    Write-Host 'Then close and reopen PowerShell and run this script again.'
    Write-Host ''
    Write-Host 'No winget? Download the Windows 64-bit ZIP from'
    Write-Host 'https://rclone.org/downloads/ , extract rclone.exe to C:\rclone,'
    Write-Host 'add C:\rclone to your user PATH, reopen PowerShell, and check'
    Write-Host 'with:  rclone version'
    Write-Host '(WinFsp is not needed - this script never mounts a drive.)'
}

function Write-Log {
    param([string]$Text = '')
    $Text | Tee-Object -FilePath $script:Log -Append
}

# --- Pre-flight checks ------------------------------------------------------
$rcloneCmd = Get-Command 'rclone.exe' -ErrorAction SilentlyContinue
if (-not $rcloneCmd) { $rcloneCmd = Get-Command 'rclone' -ErrorAction SilentlyContinue }
if (-not $rcloneCmd) {
    Show-RcloneInstallHelp
    exit 1
}
$Rclone = $rcloneCmd.Source

if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    Write-Host "STOP: rclone config not found: $ConfigPath"
    Write-Host 'Copy the encrypted config file from the succession kit into'
    Write-Host 'that folder first (create the folders if they are not there).'
    exit 1
}

if (-not $BackupRoot) {
    $vol = [System.IO.DriveInfo]::GetDrives() |
        Where-Object { $_.IsReady -and $_.VolumeLabel -eq $VolumeLabel } |
        Select-Object -First 1
    if (-not $vol) {
        Write-Host "STOP: backup drive not found - no ready drive labelled $VolumeLabel."
        Write-Host 'Is the backup drive plugged in? Or pass its root, e.g.'
        Write-Host '    .\org-backup.ps1 -BackupRoot "E:\"'
        exit 1
    }
    $BackupRoot = $vol.RootDirectory.FullName
}
$Base = Join-Path $BackupRoot $BackupFolderName
New-Item -ItemType Directory -Force -Path $Base | Out-Null

# --- Passphrase (once, invisible, memory only) ------------------------------
$SetPassphrase = $false
if (-not $env:RCLONE_CONFIG_PASS) {
    $secure = Read-Host 'Config passphrase (from your password manager, typing is invisible)' -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        $env:RCLONE_CONFIG_PASS = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    $SetPassphrase = $true
}

# --- Logging ------------------------------------------------------------------
$LogDir = Join-Path $Base '_logs'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$script:Log = Join-Path $LogDir "backup-$Stamp.log"
$modeNote = if ($DryRun) { ' (DRY RUN - nothing will be copied)' } else { '' }
Write-Log "Backup - $Stamp$modeNote"

$DoneList = @()
$FailedList = @()
$RanAny = $false

function Invoke-DriveBackup {
    param([string]$Name, [string]$Id)

    $dest = Join-Path $Base $Name
    $versions = Join-Path (Join-Path (Join-Path $Base '_versions') $Name) $Today
    Write-Log ''
    Write-Log "=== $Name ==="

    # --modify-window 2s: backup drives are often exFAT, which stores
    # modification times to 2-second granularity; without this, files
    # look changed on every run. It is harmless on other filesystems.
    $rcloneArgs = @('--config', $ConfigPath, 'copy', "${Remote}:", $dest,
              '--drive-team-drive', $Id, '--modify-window', '2s', '-v')
    if ($DryRun) {
        $rcloneArgs += '--dry-run'
    } else {
        $rcloneArgs += @('--backup-dir', $versions)
    }

    & $Rclone @rcloneArgs 2>&1 | Tee-Object -FilePath $script:Log -Append
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        $script:DoneList += $Name
    } else {
        $script:FailedList += $Name
        Write-Log "!! $Name FAILED (rclone exit $rc) - other drives continue."
    }
}

foreach ($d in $Drives) {
    if ($Only -and $Only -ne $d.Name) { continue }
    if ($Skip -and ($Skip -contains $d.Name)) {
        Write-Log "Skipped by request: $($d.Name)"
        continue
    }
    $RanAny = $true
    Invoke-DriveBackup -Name $d.Name -Id $d.Id
}

if ($Only -and -not $RanAny) {
    Write-Log "No drive named `"$Only`". Check the spelling against the script's drive list."
    $FailedList += '(no such drive)'
}

Write-Log ''
Write-Log '================ SUMMARY ================'
Write-Log ("Completed: " + ($DoneList -join '; '))
if ($FailedList.Count -gt 0) {
    Write-Log ("FAILED: " + ($FailedList -join '; '))
    Write-Log 'Re-run just the failed drive: .\org-backup.ps1 -Only "<drive name>"'
} else {
    Write-Log 'All drives completed.'
}
Write-Log "Log: $script:Log"

# --- Free-space report --------------------------------------------------------
# Appends this run's free space to a running history and reports the
# rate of use. Full real runs only: a dry run copies nothing (it would
# fake a zero-use sample) and a single-drive or skip run is not
# comparable to a full run. When space eventually runs low, prune
# _versions by hand - whole date folders, oldest first, always sparing
# the newest few. The script itself never deletes.
if (-not $DryRun -and -not $Only -and -not $Skip) {
    try {
        $rootPath = [System.IO.Path]::GetPathRoot($Base)
        $di = New-Object -TypeName 'System.IO.DriveInfo' -ArgumentList $rootPath
        $freeKiB = [int64]($di.AvailableFreeSpace / 1KB)
        $hist = Join-Path $LogDir 'free-space-history.tsv'
        $when = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Add-Content -LiteralPath $hist -Value ("{0}`t{1}" -f $when, $freeKiB)

        $rows = @()
        foreach ($line in (Get-Content -LiteralPath $hist)) {
            $parts = $line -split "`t"
            if ($parts.Count -eq 2) {
                $rows += [pscustomobject]@{ When = $parts[0]; FreeKiB = [double]$parts[1] }
            }
        }
        $gib = 1048576.0
        $n = $rows.Count
        if ($n -ge 1) {
            Write-Log ("Free space on the backup drive: {0:N1} GiB" -f ($rows[$n - 1].FreeKiB / $gib))
            if ($n -ge 2) {
                $used = ($rows[$n - 2].FreeKiB - $rows[$n - 1].FreeKiB) / $gib
                if ($used -ge 0) {
                    Write-Log ("Used since the last run ({0}): {1:N2} GiB" -f $rows[$n - 2].When, $used)
                } else {
                    Write-Log ("Free space grew by {0:N2} GiB since the last run ({1}) - pruning?" -f (-$used), $rows[$n - 2].When)
                }
                $k = [Math]::Min($n - 1, 5)
                $avg = ($rows[$n - 1 - $k].FreeKiB - $rows[$n - 1].FreeKiB) / $k / $gib
                if ($avg -gt 0) {
                    Write-Log ("Average over the last {0} runs: {1:N2} GiB used per run" -f $k, $avg)
                }
            } else {
                Write-Log 'First recorded run - no usage rate yet.'
            }
        }
    } catch {
        Write-Log "Free-space report skipped: $($_.Exception.Message)"
    }
}

# --- macOS sidecar (cruft) check ----------------------------------------------
# If the backup drive is exFAT and also gets plugged into Macs, Finder
# and other Mac apps scatter sidecar files through it: .DS_Store
# files and a ._ twin for each file whose extended attributes have
# nowhere else to live. rclone never creates them and they are
# harmless, but they are not backup content, and they make
# verification comparisons noisy - when comparing by hand, leave
# them out:
#   rclone check ... --exclude "._*" --exclude ".DS_Store"
# This check only counts and reports. Like everything else in this
# script, it never deletes; removing sidecars by hand is safe.
if (-not $DryRun) {
    $cruft = @(Get-ChildItem -LiteralPath $Base -Recurse -Force -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq '.DS_Store' -or $_.Name -like '._*' }).Count
    if ($cruft -gt 0) {
        Write-Log "macOS sidecar files (.DS_Store / ._) under the backup folder: $cruft - Finder artifacts, not backup content; harmless."
    }
}

Write-Host 'You can now safely remove the backup drive (use Eject / Safely Remove Hardware).'

if ($SetPassphrase) {
    Remove-Item Env:RCLONE_CONFIG_PASS -ErrorAction SilentlyContinue
}

if ($FailedList.Count -gt 0) { exit 1 } else { exit 0 }
