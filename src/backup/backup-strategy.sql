/*
 ============================================================================
  SQL Server Backup Strategy
  
  Purpose:  Define and implement a comprehensive backup strategy for the
            Job Market Data Warehouse, covering:
            
            - Full backups (weekly)
            - Differential backups (daily)
            - Transaction log backups (every 15 minutes)
            - Backup compression and checksum verification
            - Maintenance plans (index rebuild, stats update, integrity check)
            
  Recovery Model: FULL
  RPO Target:     15 minutes (via log backups)
  RTO Target:     < 1 hour (full + diff + logs)
  
  DBMS:     SQL Server 2019+ / Azure SQL Managed Instance
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ═══════════════════════════════════════════════
--  1.  CONFIGURE RECOVERY MODEL
-- ═══════════════════════════════════════════════

/*
    Recovery Models Comparison:
    ════════════════════════════════════════════════════════════════
    SIMPLE          No log backups possible. Log auto-truncated at
                    checkpoint. Point-in-time recovery NOT possible.
                    Use for: dev/test databases.
    
    FULL            All transactions logged. Point-in-time recovery
                    possible via log chain. Requires regular log
                    backups to prevent log growth.
                    Use for: production data warehouses.
    
    BULK_LOGGED     Like FULL, but minimally logs bulk operations
                    (BCP, BULK INSERT, SELECT INTO).
                    Use for: bulk load windows in production.
    ════════════════════════════════════════════════════════════════
*/

-- Set the database to FULL recovery model for production
ALTER DATABASE [jobmarket_dw] SET RECOVERY FULL;
GO

-- Verify the setting
SELECT 
    name                AS database_name,
    recovery_model_desc AS recovery_model,
    state_desc          AS status,
    log_reuse_wait_desc AS log_reuse_wait
FROM sys.databases
WHERE name = 'jobmarket_dw';
GO


-- ═══════════════════════════════════════════════
--  2.  FULL BACKUP (Weekly — Sunday 2:00 AM)
-- ═══════════════════════════════════════════════

/*
    Full backup captures the entire database at a point in time.
    This is the anchor for the differential and log backup chain.
    
    Options used:
    - COMPRESSION:  Reduces backup size by 60-80%
    - CHECKSUM:     Validates page integrity during backup
    - STATS = 10:   Progress reporting every 10%
    - FORMAT:       Creates new media set (overwrites header)
*/

DECLARE @BackupPath NVARCHAR(500);
DECLARE @Timestamp  NVARCHAR(20) = FORMAT(GETDATE(), 'yyyyMMdd_HHmmss');

SET @BackupPath = N'C:\Backups\SQLServer\jobmarket_dw\FULL_' + @Timestamp + N'.bak';

BACKUP DATABASE [jobmarket_dw]
TO DISK = @BackupPath
WITH
    COMPRESSION,                    -- ~70% size reduction
    CHECKSUM,                       -- Page-level integrity verification
    STATS = 10,                     -- Progress every 10%
    FORMAT,                         -- New media set
    MEDIANAME = N'JobMarketDW_Full',
    MEDIADESCRIPTION = N'Full backup of Job Market Data Warehouse',
    NAME = N'jobmarket_dw - Full Backup',
    DESCRIPTION = N'Weekly full database backup';
GO

-- Verify the backup immediately
DECLARE @VerifyPath NVARCHAR(500);
SET @VerifyPath = N'C:\Backups\SQLServer\jobmarket_dw\FULL_' + FORMAT(GETDATE(), 'yyyyMMdd_HHmmss') + N'.bak';

RESTORE VERIFYONLY
FROM DISK = @VerifyPath
WITH CHECKSUM;
GO


-- ═══════════════════════════════════════════════
--  3.  DIFFERENTIAL BACKUP (Daily — 2:00 AM)
-- ═══════════════════════════════════════════════

/*
    Differential backup captures all changes since the last FULL backup.
    Smaller and faster than full backups.
    Recovery: Full + Latest Diff + Logs after Diff.
*/

DECLARE @DiffPath NVARCHAR(500);
SET @DiffPath = N'C:\Backups\SQLServer\jobmarket_dw\DIFF_' + FORMAT(GETDATE(), 'yyyyMMdd_HHmmss') + N'.bak';

BACKUP DATABASE [jobmarket_dw]
TO DISK = @DiffPath
WITH
    DIFFERENTIAL,                   -- Only changes since last full
    COMPRESSION,
    CHECKSUM,
    STATS = 10,
    NAME = N'jobmarket_dw - Differential Backup',
    DESCRIPTION = N'Daily differential backup';
GO


-- ═══════════════════════════════════════════════
--  4.  TRANSACTION LOG BACKUP (Every 15 minutes)
-- ═══════════════════════════════════════════════

/*
    Log backups enable point-in-time recovery (PITR).
    Each backup captures all committed transactions since the last log backup.
    Also prevents transaction log file from growing indefinitely.
    
    RPO: 15 minutes (worst case data loss)
*/

DECLARE @LogPath NVARCHAR(500);
SET @LogPath = N'C:\Backups\SQLServer\jobmarket_dw\LOG_' + FORMAT(GETDATE(), 'yyyyMMdd_HHmmss') + N'.trn';

BACKUP LOG [jobmarket_dw]
TO DISK = @LogPath
WITH
    COMPRESSION,
    CHECKSUM,
    STATS = 10,
    NAME = N'jobmarket_dw - Transaction Log Backup',
    DESCRIPTION = N'15-minute transaction log backup';
GO


-- ═══════════════════════════════════════════════
--  5.  BACKUP HISTORY & MONITORING
-- ═══════════════════════════════════════════════

-- View recent backup history
SELECT TOP 20
    bs.database_name,
    bs.backup_start_date,
    bs.backup_finish_date,
    DATEDIFF(SECOND, bs.backup_start_date, bs.backup_finish_date) AS duration_seconds,
    CASE bs.type
        WHEN 'D' THEN 'Full'
        WHEN 'I' THEN 'Differential'
        WHEN 'L' THEN 'Log'
    END                                         AS backup_type,
    CAST(bs.backup_size / 1048576.0 AS DECIMAL(10,2))  AS backup_size_mb,
    CAST(bs.compressed_backup_size / 1048576.0 AS DECIMAL(10,2)) AS compressed_size_mb,
    CAST(1 - (bs.compressed_backup_size * 1.0 / bs.backup_size) AS DECIMAL(5,2)) AS compression_ratio,
    bmf.physical_device_name                    AS backup_file_path
FROM msdb.dbo.backupset bs
INNER JOIN msdb.dbo.backupmediafamily bmf 
    ON bs.media_set_id = bmf.media_set_id
WHERE bs.database_name = 'jobmarket_dw'
ORDER BY bs.backup_start_date DESC;


-- ═══════════════════════════════════════════════
--  6.  MAINTENANCE PLAN 
-- ═══════════════════════════════════════════════

/*
    Run these maintenance tasks in sequence during the weekly 
    maintenance window (Sunday 1:00 AM, before the full backup).
*/

-- 6a. Database integrity check
DBCC CHECKDB ('jobmarket_dw') WITH NO_INFOMSGS, DATA_PURITY;
GO

-- 6b. Rebuild fragmented indexes (>30% fragmentation)
DECLARE @RebuildSQL NVARCHAR(MAX) = '';

SELECT @RebuildSQL = @RebuildSQL +
    'ALTER INDEX ' + QUOTENAME(i.name) + 
    ' ON ' + QUOTENAME(s.name) + '.' + QUOTENAME(t.name) + 
    ' REBUILD WITH (ONLINE = OFF, DATA_COMPRESSION = PAGE);' + CHAR(13)
FROM sys.dm_db_index_physical_stats(DB_ID('jobmarket_dw'), NULL, NULL, NULL, 'LIMITED') ips
INNER JOIN sys.indexes i    ON ips.object_id = i.object_id AND ips.index_id = i.index_id
INNER JOIN sys.tables t     ON i.object_id = t.object_id
INNER JOIN sys.schemas s    ON t.schema_id = s.schema_id
WHERE ips.avg_fragmentation_in_percent > 30
  AND ips.page_count > 1000
  AND i.name IS NOT NULL;

IF LEN(@RebuildSQL) > 0
BEGIN
    PRINT 'Rebuilding fragmented indexes...';
    EXEC sp_executesql @RebuildSQL;
END
ELSE
    PRINT 'No indexes require rebuilding.';
GO

-- 6c. Update statistics on all tables
EXEC sp_updatestats;
GO

PRINT 'Maintenance plan complete.';
