/*
 ============================================================================
  SQL Server Restore Runbook
  
  Purpose:  Step-by-step procedures for database recovery scenarios.
            This runbook covers the most common disaster recovery
            situations and can be executed sequentially.
            
  Scenarios Covered:
    A. Full restore from latest backup
    B. Full + Differential restore
    C. Point-in-time recovery (FULL + DIFF + LOG chain)
    D. Single-table recovery via backup (alternate DB restore)
    E. Post-restore validation
    
  DBMS:     SQL Server 2019+ / Azure SQL Managed Instance
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ═══════════════════════════════════════════════
--  SCENARIO A:  Restore from Full Backup Only
-- ═══════════════════════════════════════════════

/*
    When to use:  Complete database loss, acceptable to lose all 
                  changes since the last full backup.
    
    Data loss window:  Up to 7 days (if weekly fulls).
*/

-- Step 1: Set database to single-user mode (disconnect all sessions)
USE master;
GO

ALTER DATABASE [jobmarket_dw] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
GO

-- Step 2: Restore from the latest full backup
RESTORE DATABASE [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\FULL_20260315_020000.bak'
WITH
    REPLACE,                -- Overwrite the existing database
    RECOVERY,               -- Bring database online immediately
    STATS = 5;              -- Progress every 5%
GO

-- Step 3: Return to multi-user
ALTER DATABASE [jobmarket_dw] SET MULTI_USER;
GO


-- ═══════════════════════════════════════════════
--  SCENARIO B:  Full + Differential Restore
-- ═══════════════════════════════════════════════

/*
    When to use:  Full + latest daily differential.
                  Faster than replaying all transaction logs.
    
    Data loss window:  Up to 1 day (since last diff).
*/

ALTER DATABASE [jobmarket_dw] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
GO

-- Step 1: Restore full backup with NORECOVERY (keep DB in restoring state)
RESTORE DATABASE [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\FULL_20260315_020000.bak'
WITH
    REPLACE,
    NORECOVERY,             -- CRITICAL: leaves DB ready for next restore
    STATS = 5;
GO

-- Step 2: Apply latest differential (also with NORECOVERY if logs follow)
RESTORE DATABASE [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\DIFF_20260317_020000.bak'
WITH
    RECOVERY,               -- Bring online at this point
    STATS = 5;
GO

ALTER DATABASE [jobmarket_dw] SET MULTI_USER;
GO


-- ═══════════════════════════════════════════════
--  SCENARIO C:  Point-in-Time Recovery (PITR)
-- ═══════════════════════════════════════════════

/*
    When to use:  Need to recover to an exact moment in time.
                  E.g., a bad DELETE was run at 10:32 AM — recover 
                  to 10:31 AM.
    
    Requirements: Full + Diff + unbroken log chain.
    Data loss:    Only changes AFTER the STOPAT time.
*/

-- Step 0: If database is still online, take a tail-log backup first
-- (captures any transactions not yet backed up)
BACKUP LOG [jobmarket_dw]
TO DISK = N'C:\Backups\SQLServer\jobmarket_dw\LOG_TAIL.trn'
WITH
    NORECOVERY,             -- Takes DB offline for restore sequence
    COMPRESSION,
    CHECKSUM;
GO

-- Step 1: Restore full backup (NORECOVERY)
RESTORE DATABASE [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\FULL_20260315_020000.bak'
WITH
    REPLACE,
    NORECOVERY,
    STATS = 5;
GO

-- Step 2: Restore differential (NORECOVERY)
RESTORE DATABASE [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\DIFF_20260317_020000.bak'
WITH
    NORECOVERY,
    STATS = 5;
GO

-- Step 3: Restore each log backup in order (NORECOVERY)
RESTORE LOG [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\LOG_20260318_080000.trn'
WITH NORECOVERY;
GO

RESTORE LOG [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\LOG_20260318_081500.trn'
WITH NORECOVERY;
GO

RESTORE LOG [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\LOG_20260318_083000.trn'
WITH NORECOVERY;
GO

-- Step 4: Restore the final log with STOPAT for point-in-time
RESTORE LOG [jobmarket_dw]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\LOG_20260318_084500.trn'
WITH
    STOPAT = '2026-03-18T10:31:00',  -- ← Recover up to this exact moment
    RECOVERY;                         -- Bring database online
GO

ALTER DATABASE [jobmarket_dw] SET MULTI_USER;
GO


-- ═══════════════════════════════════════════════
--  SCENARIO D:  Single-Table Recovery (Alternate DB)
-- ═══════════════════════════════════════════════

/*
    When to use:  Only one table was corrupted or accidentally 
                  modified. Don't want to restore entire database.
    
    Approach:  Restore backup to a different database name,
               then copy the needed table(s) back.
*/

-- Step 1: Restore full backup to an alternate database
RESTORE DATABASE [jobmarket_dw_recovery]
FROM DISK = N'C:\Backups\SQLServer\jobmarket_dw\FULL_20260315_020000.bak'
WITH
    MOVE N'jobmarket_dw'     TO N'C:\SQLData\jobmarket_dw_recovery.mdf',
    MOVE N'jobmarket_dw_log' TO N'C:\SQLData\jobmarket_dw_recovery_log.ldf',
    RECOVERY,
    STATS = 5;
GO

-- Step 2: Copy the needed table from recovery DB to production
-- (example: recovering dim_company after accidental truncation)
INSERT INTO [jobmarket_dw].dbo.dim_company
SELECT * FROM [jobmarket_dw_recovery].dbo.dim_company;
GO

-- Step 3: Cleanup — drop the recovery database
DROP DATABASE [jobmarket_dw_recovery];
GO


-- ═══════════════════════════════════════════════
--  SCENARIO E:  Post-Restore Validation
-- ═══════════════════════════════════════════════

/*
    After ANY restore operation, run these validation checks
    to confirm database integrity and data consistency.
*/

-- E1. Database integrity check
DBCC CHECKDB ('jobmarket_dw') WITH NO_INFOMSGS, ALL_ERRORMSGS;
GO

-- E2. Verify all tables are accessible
SELECT
    s.name + '.' + t.name                       AS table_name,
    p.rows                                      AS row_count,
    SUM(a.total_pages) * 8 / 1024               AS total_space_mb
FROM sys.tables t
INNER JOIN sys.schemas s        ON t.schema_id = s.schema_id
INNER JOIN sys.indexes i        ON t.object_id = i.object_id
INNER JOIN sys.partitions p     ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN sys.allocation_units a ON p.partition_id = a.container_id
WHERE t.is_ms_shipped = 0
GROUP BY s.name, t.name, p.rows
ORDER BY s.name, t.name;
GO

-- E3. Verify dimension-fact referential integrity
SELECT 'dim_company orphans' AS check_name,
    COUNT(*) AS orphan_count
FROM dbo.fact_job_postings f
WHERE f.company_key NOT IN (SELECT company_key FROM dbo.dim_company)
  AND f.company_key <> -1

UNION ALL

SELECT 'dim_location orphans',
    COUNT(*)
FROM dbo.fact_job_postings f
WHERE f.location_key NOT IN (SELECT location_key FROM dbo.dim_location)
  AND f.location_key <> -1

UNION ALL

SELECT 'dim_skill orphans',
    COUNT(*)
FROM dbo.fact_job_postings f
WHERE f.skill_key NOT IN (SELECT skill_key FROM dbo.dim_skill)
  AND f.skill_key <> -1

UNION ALL

SELECT 'dim_date orphans',
    COUNT(*)
FROM dbo.fact_job_postings f
WHERE f.date_key NOT IN (SELECT date_key FROM dbo.dim_date);
GO

-- E4. Verify ETL control table status
SELECT * FROM dbo.etl_control;
GO

PRINT 'Post-restore validation complete. Review results above.';
