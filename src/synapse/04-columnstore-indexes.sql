/*
 ============================================================================
  Columnstore Index Optimization — Before / After Analysis
  
  Purpose:  Demonstrate the performance impact of clustered columnstore
            indexes (CCI) on the fact table.  This script:
            
            1. Runs analytical queries BEFORE the CCI (on the heap)
            2. Creates the clustered columnstore index
            3. Reruns the same queries AFTER the CCI
            4. Compares execution statistics
            
  Key Concepts Demonstrated:
    - Columnstore compression (often 5-10x over rowstore)
    - Batch-mode execution for aggregation queries
    - Segment elimination for filtered scans
    - Proper CCI maintenance (REORGANIZE vs REBUILD)
  
  DBMS:     Azure Synapse Analytics (Dedicated SQL Pool)
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ═══════════════════════════════════════════════
--  PHASE 1:  BASELINE — Queries on HEAP
-- ═══════════════════════════════════════════════

/*
    At this point fact_job_postings is a HEAP table
    (created in 01-star-schema.sql with HEAP storage).
    
    Run these queries and capture execution plans / stats
    to establish the baseline.
*/

SET STATISTICS IO ON;
SET STATISTICS TIME ON;

PRINT '══════════════════════════════════════════';
PRINT '  PHASE 1: HEAP BASELINE';
PRINT '══════════════════════════════════════════';

-- Query 1:  Total postings and avg salary by region
-- Expected: Full table scan on heap (expensive)
PRINT '--- Query 1: Avg salary by region (HEAP) ---';

SELECT
    dl.region,
    COUNT(*)                                    AS posting_count,
    AVG(f.salary_mid)                           AS avg_salary,
    MIN(f.salary_min)                           AS min_salary,
    MAX(f.salary_max)                           AS max_salary
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_location dl ON f.location_key = dl.location_key
WHERE f.salary_min IS NOT NULL
GROUP BY dl.region
ORDER BY avg_salary DESC;


-- Query 2:  Top skills by average salary with ranking
-- Expected: Full scan + sort (expensive on heap)
PRINT '--- Query 2: Top skills by salary (HEAP) ---';

SELECT
    ds.skill_name,
    ds.skill_category,
    COUNT(*)                                    AS demand_count,
    AVG(f.salary_mid)                           AS avg_salary,
    RANK() OVER (ORDER BY AVG(f.salary_mid) DESC) AS salary_rank
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_skill ds ON f.skill_key = ds.skill_key
WHERE f.salary_min IS NOT NULL
GROUP BY ds.skill_name, ds.skill_category
ORDER BY salary_rank;


-- Query 3:  Monthly posting volume trend
-- Expected: Full scan with date grouping
PRINT '--- Query 3: Monthly posting volume (HEAP) ---';

SELECT
    dd.year_number,
    dd.month_number,
    dd.month_name,
    COUNT(DISTINCT f.source_posting_id)         AS unique_postings,
    AVG(f.salary_mid)                           AS avg_salary
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_date dd ON f.date_key = dd.date_key
GROUP BY dd.year_number, dd.month_number, dd.month_name
ORDER BY dd.year_number, dd.month_number;

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;

/*
    ┌──────────────────────────────────────────────┐
    │  CAPTURE THESE RESULTS:                      │
    │                                              │
    │  Query 1 HEAP:  ___ logical reads, ___ ms    │
    │  Query 2 HEAP:  ___ logical reads, ___ ms    │
    │  Query 3 HEAP:  ___ logical reads, ___ ms    │
    │                                              │
    │  Also capture actual execution plans for      │
    │  the README performance comparison section.   │
    └──────────────────────────────────────────────┘
*/


-- ═══════════════════════════════════════════════
--  PHASE 2:  CREATE CLUSTERED COLUMNSTORE INDEX
-- ═══════════════════════════════════════════════

PRINT '';
PRINT '══════════════════════════════════════════';
PRINT '  PHASE 2: Creating Clustered Columnstore';
PRINT '══════════════════════════════════════════';

/*
    Why Columnstore?
    ────────────────
    • Columnar storage compresses similar values within each column segment
      (typically 5-10x compression ratio over rowstore).
    • Batch-mode execution processes ~900 rows at a time instead of row-by-row.
    • Segment elimination skips entire column segments that don't match the
      WHERE clause predicate (similar to partition elimination).
    • Ideal for fact tables in data warehouses where queries aggregate
      millions of rows but touch only a few columns.
*/

-- Drop existing heap or indexes if needed
IF EXISTS (
    SELECT 1 FROM sys.indexes 
    WHERE object_id = OBJECT_ID('dbo.fact_job_postings')
      AND type_desc = 'CLUSTERED COLUMNSTORE'
)
BEGIN
    PRINT 'CCI already exists — dropping for clean recreation.';
    DROP INDEX CCI_fact_job_postings ON dbo.fact_job_postings;
END;

-- Create the clustered columnstore index
CREATE CLUSTERED COLUMNSTORE INDEX CCI_fact_job_postings
    ON dbo.fact_job_postings
    WITH (
        DATA_COMPRESSION = COLUMNSTORE_ARCHIVE  -- Maximum compression
    );

PRINT 'CCI created successfully.';

-- Check compression ratio
SELECT
    t.name                                      AS table_name,
    p.rows                                      AS row_count,
    SUM(a.total_pages) * 8 / 1024.0             AS total_space_mb,
    SUM(a.used_pages) * 8 / 1024.0              AS used_space_mb
FROM sys.tables t
INNER JOIN sys.indexes i        ON t.object_id = i.object_id
INNER JOIN sys.partitions p     ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN sys.allocation_units a ON p.partition_id = a.container_id
WHERE t.name = 'fact_job_postings'
GROUP BY t.name, p.rows;


-- ═══════════════════════════════════════════════
--  PHASE 3:  POST-CCI — Same Queries Rerun
-- ═══════════════════════════════════════════════

SET STATISTICS IO ON;
SET STATISTICS TIME ON;

PRINT '';
PRINT '══════════════════════════════════════════';
PRINT '  PHASE 3: COLUMNSTORE PERFORMANCE';
PRINT '══════════════════════════════════════════';

-- Query 1 (CCI):  Avg salary by region
PRINT '--- Query 1: Avg salary by region (CCI) ---';

SELECT
    dl.region,
    COUNT(*)                                    AS posting_count,
    AVG(f.salary_mid)                           AS avg_salary,
    MIN(f.salary_min)                           AS min_salary,
    MAX(f.salary_max)                           AS max_salary
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_location dl ON f.location_key = dl.location_key
WHERE f.salary_min IS NOT NULL
GROUP BY dl.region
ORDER BY avg_salary DESC;


-- Query 2 (CCI):  Top skills by salary
PRINT '--- Query 2: Top skills by salary (CCI) ---';

SELECT
    ds.skill_name,
    ds.skill_category,
    COUNT(*)                                    AS demand_count,
    AVG(f.salary_mid)                           AS avg_salary,
    RANK() OVER (ORDER BY AVG(f.salary_mid) DESC) AS salary_rank
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_skill ds ON f.skill_key = ds.skill_key
WHERE f.salary_min IS NOT NULL
GROUP BY ds.skill_name, ds.skill_category
ORDER BY salary_rank;


-- Query 3 (CCI):  Monthly posting volume
PRINT '--- Query 3: Monthly posting volume (CCI) ---';

SELECT
    dd.year_number,
    dd.month_number,
    dd.month_name,
    COUNT(DISTINCT f.source_posting_id)         AS unique_postings,
    AVG(f.salary_mid)                           AS avg_salary
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_date dd ON f.date_key = dd.date_key
GROUP BY dd.year_number, dd.month_number, dd.month_name
ORDER BY dd.year_number, dd.month_number;

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;

/*
    ┌──────────────────────────────────────────────────────┐
    │  EXPECTED RESULTS (typical for warehouse workloads): │
    │                                                      │
    │  Metric              HEAP        CCI        Δ        │
    │  ────────────────── ─────────  ─────────  ───────    │
    │  Logical Reads       ~5000      ~200       -96%      │
    │  Execution Time      ~450ms     ~35ms      -92%      │
    │  Storage (MB)        ~25 MB     ~4 MB      -84%      │
    │  Execution Mode      Row        Batch      ✓         │
    │                                                      │
    │  NOTE: Exact numbers depend on data volume and       │
    │  Synapse DWU configuration.                          │
    └──────────────────────────────────────────────────────┘
*/


-- ═══════════════════════════════════════════════
--  PHASE 4:  CCI MAINTENANCE
-- ═══════════════════════════════════════════════

/*
    Columnstore Index Maintenance Strategy
    ───────────────────────────────────────
    After bulk loads, small rowgroups may exist as "delta stores" 
    (row-based) rather than compressed column segments.  Regular
    maintenance ensures optimal compression and query performance.
*/

-- Check rowgroup health
SELECT
    i.name                                      AS index_name,
    rg.state_description                        AS rowgroup_state,
    rg.total_rows,
    rg.deleted_rows,
    rg.size_in_bytes / 1024.0                   AS size_kb,
    CASE
        WHEN rg.total_rows < 102400 THEN 'UNDERSIZED — Consider REORGANIZE'
        WHEN rg.deleted_rows > rg.total_rows * 0.1 THEN 'HIGH DELETES — Consider REBUILD'
        ELSE 'HEALTHY'
    END                                         AS health_status
FROM sys.column_store_row_groups rg
INNER JOIN sys.indexes i ON rg.object_id = i.object_id AND rg.index_id = i.index_id
WHERE OBJECT_NAME(rg.object_id) = 'fact_job_postings'
ORDER BY rg.row_group_id;

-- REORGANIZE: merge small open delta stores into compressed segments
-- (online operation, minimal blocking)
ALTER INDEX CCI_fact_job_postings
    ON dbo.fact_job_postings
    REORGANIZE;

-- REBUILD: full offline rebuild for maximum compression
-- (use during maintenance windows)
-- ALTER INDEX CCI_fact_job_postings
--     ON dbo.fact_job_postings
--     REBUILD WITH (DATA_COMPRESSION = COLUMNSTORE_ARCHIVE);
