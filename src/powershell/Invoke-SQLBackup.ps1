<#
.SYNOPSIS
    Automated SQL Server backup with Azure Blob Storage upload and retention management.

.DESCRIPTION
    Demonstrates PowerShell automation for SQL Server administration:
    - Full and differential database backups using the SqlServer module
    - Backup compression and checksum verification
    - Upload to Azure Blob Storage for disaster recovery
    - Retention policy enforcement (configurable age-based cleanup)
    - Structured logging throughout

.PARAMETER ServerInstance
    SQL Server instance name. Default: localhost.

.PARAMETER DatabaseName
    Database to back up. Default: jobmarket_dw.

.PARAMETER BackupType
    "Full" or "Differential". Default: Full.

.PARAMETER BackupRoot
    Local directory for backup files. Default: C:\Backups\SQLServer.

.PARAMETER StorageAccountName
    Azure Storage account for offsite upload. Optional.

.PARAMETER ContainerName
    Azure Blob container name. Default: sql-backups.

.PARAMETER RetentionDays
    Number of days to retain local backups. Default: 30.

.PARAMETER LogPath
    Log file path. Default: ../../logs/backup.log.

.EXAMPLE
    # Full backup to local + Azure Blob
    .\Invoke-SQLBackup.ps1 -BackupType Full -StorageAccountName "stgbackups"

    # Differential backup, local only
    .\Invoke-SQLBackup.ps1 -BackupType Differential

    # Scheduled via Task Scheduler (weekly full, daily diff):
    # Full:  .\Invoke-SQLBackup.ps1 -BackupType Full
    # Diff:  .\Invoke-SQLBackup.ps1 -BackupType Differential

.NOTES
    Author:  Bret Seabolt
    Created: 2026-03-18
    Requires: SqlServer module, Az.Storage module (for cloud upload)
#>

[CmdletBinding()]
param(
    [string]$ServerInstance = "localhost",
    [string]$DatabaseName = "jobmarket_dw",
    [ValidateSet("Full", "Differential")]
    [string]$BackupType = "Full",
    [string]$BackupRoot = "C:\Backups\SQLServer",
    [string]$StorageAccountName = "",
    [string]$ContainerName = "sql-backups",
    [int]$RetentionDays = 30,
    [string]$LogPath = (Join-Path $PSScriptRoot "..\..\logs\backup.log")
)

# ──────────────────────────────────────────────
#  Logging
# ──────────────────────────────────────────────

$LogDir = Split-Path $LogPath -Parent
if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "[$timestamp] [$Level] $Message"
    Write-Host $entry
    Add-Content -Path $LogPath -Value $entry
}

# ──────────────────────────────────────────────
#  Prerequisites
# ──────────────────────────────────────────────

Write-Log "=== SQL Server Backup Started ==="
Write-Log "Server: $ServerInstance | Database: $DatabaseName | Type: $BackupType"

# Ensure SqlServer module is available
if (-not (Get-Module -ListAvailable -Name SqlServer)) {
    Write-Log "SqlServer module not found. Installing..." -Level "WARN"
    Install-Module -Name SqlServer -Force -AllowClobber -Scope CurrentUser
}
Import-Module SqlServer -ErrorAction Stop

# Create backup directory structure
$dateFolder = Get-Date -Format "yyyy-MM-dd"
$backupDir = Join-Path $BackupRoot $DatabaseName $dateFolder
if (-not (Test-Path $backupDir)) {
    New-Item -Path $backupDir -ItemType Directory -Force | Out-Null
    Write-Log "Created backup directory: $backupDir"
}

# ──────────────────────────────────────────────
#  Perform Backup
# ──────────────────────────────────────────────

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$backupSuffix = if ($BackupType -eq "Full") { "FULL" } else { "DIFF" }
$backupFileName = "${DatabaseName}_${backupSuffix}_${timestamp}.bak"
$backupPath = Join-Path $backupDir $backupFileName

try {
    $backupParams = @{
        ServerInstance = $ServerInstance
        Database       = $DatabaseName
        BackupFile     = $backupPath
        Checksum       = $true
        CompressionOption = "On"
    }

    if ($BackupType -eq "Differential") {
        $backupParams.Add("Incremental", $true)
    }

    Write-Log "Starting $BackupType backup -> $backupPath"
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    Backup-SqlDatabase @backupParams

    $stopwatch.Stop()
    $fileSizeMB = [Math]::Round((Get-Item $backupPath).Length / 1MB, 2)

    Write-Log "$BackupType backup completed successfully."
    Write-Log "  File: $backupFileName"
    Write-Log "  Size: $fileSizeMB MB (compressed)"
    Write-Log "  Duration: $($stopwatch.Elapsed.ToString('mm\:ss'))"
}
catch {
    Write-Log "Backup FAILED: $($_.Exception.Message)" -Level "ERROR"
    exit 1
}

# ──────────────────────────────────────────────
#  Verify Backup Integrity
# ──────────────────────────────────────────────

try {
    Write-Log "Verifying backup integrity (RESTORE VERIFYONLY)..."

    $verifySql = "RESTORE VERIFYONLY FROM DISK = N'$backupPath' WITH CHECKSUM;"
    Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $verifySql -ErrorAction Stop

    Write-Log "Backup verification PASSED."
}
catch {
    Write-Log "Backup verification FAILED: $($_.Exception.Message)" -Level "ERROR"
    # Don't exit — the backup might still be usable
}

# ──────────────────────────────────────────────
#  Upload to Azure Blob Storage (optional)
# ──────────────────────────────────────────────

if ($StorageAccountName) {
    try {
        Write-Log "Uploading to Azure Blob Storage: $StorageAccountName/$ContainerName"

        if (-not (Get-Module -ListAvailable -Name Az.Storage)) {
            Write-Log "Az.Storage module not found. Installing..." -Level "WARN"
            Install-Module -Name Az.Storage -Force -AllowClobber -Scope CurrentUser
        }
        Import-Module Az.Storage -ErrorAction Stop

        $context = New-AzStorageContext -StorageAccountName $StorageAccountName -UseConnectedAccount
        $blobName = "$DatabaseName/$dateFolder/$backupFileName"

        Set-AzStorageBlobContent `
            -File $backupPath `
            -Container $ContainerName `
            -Blob $blobName `
            -Context $context `
            -Force | Out-Null

        Write-Log "Upload complete: $blobName"
    }
    catch {
        Write-Log "Azure upload FAILED: $($_.Exception.Message)" -Level "ERROR"
        # Don't exit — local backup is still valid
    }
}
else {
    Write-Log "Azure upload skipped (no StorageAccountName provided)."
}

# ──────────────────────────────────────────────
#  Retention Policy — Cleanup Old Backups
# ──────────────────────────────────────────────

try {
    Write-Log "Enforcing retention policy: $RetentionDays days"

    $cutoffDate = (Get-Date).AddDays(-$RetentionDays)
    $dbBackupRoot = Join-Path $BackupRoot $DatabaseName

    if (Test-Path $dbBackupRoot) {
        $oldFiles = Get-ChildItem -Path $dbBackupRoot -Recurse -File -Filter "*.bak" |
            Where-Object { $_.LastWriteTime -lt $cutoffDate }

        if ($oldFiles.Count -gt 0) {
            foreach ($file in $oldFiles) {
                Remove-Item -Path $file.FullName -Force
                Write-Log "  Removed expired backup: $($file.Name)"
            }
            Write-Log "Cleaned up $($oldFiles.Count) expired backup(s)."

            # Remove empty date folders
            Get-ChildItem -Path $dbBackupRoot -Directory |
                Where-Object { (Get-ChildItem $_.FullName -Recurse -File).Count -eq 0 } |
                Remove-Item -Force -Recurse
        }
        else {
            Write-Log "No expired backups found."
        }
    }
}
catch {
    Write-Log "Retention cleanup error: $($_.Exception.Message)" -Level "WARN"
}

Write-Log "=== SQL Server Backup Finished ==="
