/*
 ============================================================================
  Synapse Stored Procedures — Staging → Dimension / Fact Loads
  
  Purpose:  ELT merge procedures that move data from staging tables into
            the star schema.  Called by ADF after Copy Activities complete.
            
  Pattern:  SCD Type 1 for dimensions (overwrite with latest values)
            Insert-only for fact table (immutable grain)
  
  DBMS:     Azure Synapse Analytics (Dedicated SQL Pool)
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ═══════════════════════════════════════════════
--  DIMENSION LOADS
-- ═══════════════════════════════════════════════

-- ─────────────────────────────────────────────
--  usp_Load_DimDate
--  Populate the date dimension for a range of years.
--  Idempotent: safe to re-run.
-- ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Load_DimDate
    @StartYear  INT = 2020,
    @EndYear    INT = 2030
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @CurrentDate DATE = CAST(CONCAT(@StartYear, '-01-01') AS DATE);
    DECLARE @EndDate     DATE = CAST(CONCAT(@EndYear,   '-12-31') AS DATE);

    WHILE @CurrentDate <= @EndDate
    BEGIN
        DECLARE @DateKey INT = CAST(FORMAT(@CurrentDate, 'yyyyMMdd') AS INT);
        
        IF NOT EXISTS (SELECT 1 FROM dbo.dim_date WHERE date_key = @DateKey)
        BEGIN
            INSERT INTO dbo.dim_date
            (
                date_key, full_date,
                day_of_week, day_name, day_of_month, day_of_year,
                week_of_year, month_number, month_name,
                quarter_number, year_number,
                fiscal_quarter, fiscal_year,
                is_weekend
            )
            VALUES
            (
                @DateKey,
                @CurrentDate,
                DATEPART(WEEKDAY, @CurrentDate),
                DATENAME(WEEKDAY, @CurrentDate),
                DAY(@CurrentDate),
                DATEPART(DAYOFYEAR, @CurrentDate),
                DATEPART(WEEK, @CurrentDate),
                MONTH(@CurrentDate),
                DATENAME(MONTH, @CurrentDate),
                DATEPART(QUARTER, @CurrentDate),
                YEAR(@CurrentDate),
                -- Fiscal quarter (July = Q1)
                CASE
                    WHEN MONTH(@CurrentDate) >= 7 THEN ((MONTH(@CurrentDate) - 7) / 3) + 1
                    ELSE ((MONTH(@CurrentDate) + 5) / 3) + 1
                END,
                -- Fiscal year
                CASE
                    WHEN MONTH(@CurrentDate) >= 7 THEN YEAR(@CurrentDate) + 1
                    ELSE YEAR(@CurrentDate)
                END,
                CASE WHEN DATEPART(WEEKDAY, @CurrentDate) IN (1, 7) THEN 1 ELSE 0 END
            );
        END;

        SET @CurrentDate = DATEADD(DAY, 1, @CurrentDate);
    END;

    PRINT CONCAT('dim_date populated: ', @StartYear, ' through ', @EndYear);
END;
GO


-- ─────────────────────────────────────────────
--  usp_Load_DimCompany
--  SCD Type 1: Insert new companies, update
--  changed attributes for existing ones.
-- ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Load_DimCompany
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @RowsInserted INT = 0;
    DECLARE @RowsUpdated  INT = 0;

    -- Update existing companies (SCD Type 1: overwrite)
    UPDATE dim
    SET
        dim.company_name  = stg.company_name,
        dim.size_category = stg.size_category,
        dim.industry_name = stg.industry_name,
        dim.effective_date = GETDATE()
    FROM dbo.dim_company dim
    INNER JOIN dbo.stg_companies stg
        ON dim.source_company_id = stg.company_id
    WHERE dim.is_current = 1
      AND (
            dim.company_name  <> stg.company_name
         OR dim.size_category <> stg.size_category
         OR ISNULL(dim.industry_name, '') <> ISNULL(stg.industry_name, '')
      );

    SET @RowsUpdated = @@ROWCOUNT;

    -- Insert new companies
    INSERT INTO dbo.dim_company
    (
        company_key, company_name, size_category, industry_name,
        source_company_id, effective_date, is_current
    )
    SELECT
        -- Generate surrogate key from max existing + row_number
        ISNULL((SELECT MAX(company_key) FROM dbo.dim_company), 0) + ROW_NUMBER() OVER (ORDER BY stg.company_id),
        stg.company_name,
        stg.size_category,
        stg.industry_name,
        stg.company_id,
        GETDATE(),
        1
    FROM dbo.stg_companies stg
    WHERE NOT EXISTS (
        SELECT 1 FROM dbo.dim_company dim
        WHERE dim.source_company_id = stg.company_id
          AND dim.is_current = 1
    );

    SET @RowsInserted = @@ROWCOUNT;

    PRINT CONCAT('dim_company — Inserted: ', @RowsInserted, ', Updated: ', @RowsUpdated);
END;
GO


-- ─────────────────────────────────────────────
--  usp_Load_DimLocation
--  SCD Type 1
-- ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Load_DimLocation
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @RowsInserted INT = 0;
    DECLARE @RowsUpdated  INT = 0;

    -- Update existing
    UPDATE dim
    SET
        dim.city           = stg.city,
        dim.state_province = stg.state_province,
        dim.metro_area     = stg.metro_area,
        dim.region         = stg.region,
        dim.country        = stg.country,
        dim.effective_date = GETDATE()
    FROM dbo.dim_location dim
    INNER JOIN dbo.stg_locations stg
        ON dim.source_location_id = stg.location_id
    WHERE dim.is_current = 1
      AND (
            dim.city           <> stg.city
         OR dim.state_province <> stg.state_province
         OR ISNULL(dim.region, '') <> ISNULL(stg.region, '')
      );

    SET @RowsUpdated = @@ROWCOUNT;

    -- Insert new
    INSERT INTO dbo.dim_location
    (
        location_key, city, state_province, metro_area, region, country,
        source_location_id, effective_date, is_current
    )
    SELECT
        ISNULL((SELECT MAX(location_key) FROM dbo.dim_location), 0) + ROW_NUMBER() OVER (ORDER BY stg.location_id),
        stg.city, stg.state_province, stg.metro_area, stg.region, stg.country,
        stg.location_id, GETDATE(), 1
    FROM dbo.stg_locations stg
    WHERE NOT EXISTS (
        SELECT 1 FROM dbo.dim_location dim
        WHERE dim.source_location_id = stg.location_id
          AND dim.is_current = 1
    );

    SET @RowsInserted = @@ROWCOUNT;

    PRINT CONCAT('dim_location — Inserted: ', @RowsInserted, ', Updated: ', @RowsUpdated);
END;
GO


-- ─────────────────────────────────────────────
--  usp_Load_DimSkill
--  SCD Type 1
-- ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Load_DimSkill
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @RowsInserted INT = 0;

    -- Update existing
    UPDATE dim
    SET
        dim.skill_name     = stg.skill_name,
        dim.skill_category = stg.category_name,
        dim.effective_date = GETDATE()
    FROM dbo.dim_skill dim
    INNER JOIN dbo.stg_skills stg
        ON dim.source_skill_id = stg.skill_id
    WHERE dim.is_current = 1
      AND (
            dim.skill_name     <> stg.skill_name
         OR dim.skill_category <> stg.category_name
      );

    -- Insert new
    INSERT INTO dbo.dim_skill
    (
        skill_key, skill_name, skill_category,
        source_skill_id, effective_date, is_current
    )
    SELECT
        ISNULL((SELECT MAX(skill_key) FROM dbo.dim_skill), 0) + ROW_NUMBER() OVER (ORDER BY stg.skill_id),
        stg.skill_name, stg.category_name,
        stg.skill_id, GETDATE(), 1
    FROM dbo.stg_skills stg
    WHERE NOT EXISTS (
        SELECT 1 FROM dbo.dim_skill dim
        WHERE dim.source_skill_id = stg.skill_id
          AND dim.is_current = 1
    );

    SET @RowsInserted = @@ROWCOUNT;

    PRINT CONCAT('dim_skill — Inserted: ', @RowsInserted);
END;
GO


-- ═══════════════════════════════════════════════
--  FACT LOAD
-- ═══════════════════════════════════════════════

-- ─────────────────────────────────────────────
--  usp_Load_FactJobPostings
--  Looks up surrogate keys from dimensions,
--  inserts fact rows (insert-only grain).
-- ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Load_FactJobPostings
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @RowsInserted INT = 0;

    INSERT INTO dbo.fact_job_postings
    (
        date_key, company_key, location_key, skill_key, seniority_key,
        external_posting_id, salary_min, salary_max, is_remote,
        source_posting_id
    )
    SELECT
        -- Date dimension lookup
        CAST(FORMAT(stg_p.posted_date, 'yyyyMMdd') AS INT)     AS date_key,

        -- Company dimension lookup (with unknown member fallback)
        ISNULL(dc.company_key, -1)                              AS company_key,

        -- Location dimension lookup
        ISNULL(dl.location_key, -1)                             AS location_key,

        -- Skill dimension lookup
        ISNULL(ds.skill_key, -1)                                AS skill_key,

        -- Seniority dimension lookup
        ISNULL(dn.seniority_key, -1)                            AS seniority_key,

        -- Degenerate dimension
        stg_p.external_id,

        -- Measures
        stg_p.salary_min,
        stg_p.salary_max,
        ISNULL(stg_p.is_remote, 0),

        -- Source NK
        stg_p.posting_id

    FROM dbo.stg_job_postings stg_p

    -- Join to staging junction for skill grain
    INNER JOIN dbo.stg_posting_skills stg_ps
        ON stg_p.posting_id = stg_ps.posting_id

    -- Dimension lookups
    LEFT JOIN dbo.dim_company dc
        ON dc.source_company_id = stg_p.company_id
        AND dc.is_current = 1

    LEFT JOIN dbo.dim_location dl
        ON dl.source_location_id = stg_p.location_id
        AND dl.is_current = 1

    LEFT JOIN dbo.dim_skill ds
        ON ds.source_skill_id = stg_ps.skill_id
        AND ds.is_current = 1

    LEFT JOIN dbo.dim_seniority dn
        ON dn.source_seniority_id = stg_p.seniority_id
        AND dn.is_current = 1

    -- Avoid re-loading already-processed postings
    WHERE NOT EXISTS (
        SELECT 1 FROM dbo.fact_job_postings f
        WHERE f.source_posting_id = stg_p.posting_id
          AND f.skill_key = ISNULL(ds.skill_key, -1)
    );

    SET @RowsInserted = @@ROWCOUNT;

    -- Update ETL control table
    UPDATE dbo.etl_control
    SET
        last_run_date  = GETDATE(),
        rows_loaded    = rows_loaded + @RowsInserted,
        status         = 'SUCCESS',
        updated_at     = GETDATE()
    WHERE pipeline_name = 'PL_IngestJobData';

    PRINT CONCAT('fact_job_postings — Inserted: ', @RowsInserted, ' rows.');
END;
GO


-- ═══════════════════════════════════════════════
--  MASTER LOAD ORCHESTRATOR
-- ═══════════════════════════════════════════════

CREATE OR ALTER PROCEDURE dbo.usp_RunFullLoad
AS
BEGIN
    SET NOCOUNT ON;

    PRINT '═══════════════════════════════════════';
    PRINT '  Starting Full DW Load';
    PRINT '  ' + CONVERT(VARCHAR(30), GETDATE(), 121);
    PRINT '═══════════════════════════════════════';

    -- 1. Load dimensions first (dependencies for fact)
    EXEC dbo.usp_Load_DimDate @StartYear = 2020, @EndYear = 2030;
    EXEC dbo.usp_Load_DimCompany;
    EXEC dbo.usp_Load_DimLocation;
    EXEC dbo.usp_Load_DimSkill;

    -- 2. Load fact table (depends on all dimensions)
    EXEC dbo.usp_Load_FactJobPostings;

    PRINT '';
    PRINT '═══════════════════════════════════════';
    PRINT '  Full DW Load Complete';
    PRINT '  ' + CONVERT(VARCHAR(30), GETDATE(), 121);
    PRINT '═══════════════════════════════════════';
END;
GO
