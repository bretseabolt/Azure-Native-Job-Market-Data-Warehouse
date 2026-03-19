/*
 ============================================================================
  Synapse Staging Tables
  
  Purpose:  Landing zone for Azure Data Factory Copy Activities.
            HEAP tables (no indexes) for maximum bulk-load throughput.
            Truncated before each pipeline run (truncate-and-reload).
  
  DBMS:     Azure Synapse Analytics (Dedicated SQL Pool)
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ─────────────────────────────────────────────
--  stg_companies
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.stg_companies', 'U') IS NOT NULL DROP TABLE dbo.stg_companies;

CREATE TABLE dbo.stg_companies
(
    company_id      INT             NULL,
    company_name    NVARCHAR(200)   NULL,
    size_category   NVARCHAR(30)    NULL,
    industry_id     INT             NULL,
    industry_name   NVARCHAR(120)   NULL
)
WITH (DISTRIBUTION = ROUND_ROBIN, HEAP);


-- ─────────────────────────────────────────────
--  stg_locations
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.stg_locations', 'U') IS NOT NULL DROP TABLE dbo.stg_locations;

CREATE TABLE dbo.stg_locations
(
    location_id     INT             NULL,
    city            NVARCHAR(120)   NULL,
    state_province  NVARCHAR(80)    NULL,
    country         NVARCHAR(80)    NULL,
    metro_area      NVARCHAR(120)   NULL,
    region          NVARCHAR(60)    NULL
)
WITH (DISTRIBUTION = ROUND_ROBIN, HEAP);


-- ─────────────────────────────────────────────
--  stg_skills
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.stg_skills', 'U') IS NOT NULL DROP TABLE dbo.stg_skills;

CREATE TABLE dbo.stg_skills
(
    skill_id        INT             NULL,
    skill_name      NVARCHAR(100)   NULL,
    category_name   NVARCHAR(80)    NULL
)
WITH (DISTRIBUTION = ROUND_ROBIN, HEAP);


-- ─────────────────────────────────────────────
--  stg_job_postings
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.stg_job_postings', 'U') IS NOT NULL DROP TABLE dbo.stg_job_postings;

CREATE TABLE dbo.stg_job_postings
(
    posting_id      INT             NULL,
    external_id     NVARCHAR(120)   NULL,
    title           NVARCHAR(300)   NULL,
    company_id      INT             NULL,
    location_id     INT             NULL,
    seniority_id    INT             NULL,
    salary_min      DECIMAL(12,2)   NULL,
    salary_max      DECIMAL(12,2)   NULL,
    is_remote       BIT             NULL,
    posted_date     DATE            NULL
)
WITH (DISTRIBUTION = ROUND_ROBIN, HEAP);


-- ─────────────────────────────────────────────
--  stg_posting_skills  (junction)
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.stg_posting_skills', 'U') IS NOT NULL DROP TABLE dbo.stg_posting_skills;

CREATE TABLE dbo.stg_posting_skills
(
    posting_id      INT             NULL,
    skill_id        INT             NULL,
    is_required     BIT             NULL
)
WITH (DISTRIBUTION = ROUND_ROBIN, HEAP);


-- ─────────────────────────────────────────────
--  Truncation procedure (called at pipeline start)
-- ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_TruncateStaging
AS
BEGIN
    SET NOCOUNT ON;
    TRUNCATE TABLE dbo.stg_companies;
    TRUNCATE TABLE dbo.stg_locations;
    TRUNCATE TABLE dbo.stg_skills;
    TRUNCATE TABLE dbo.stg_job_postings;
    TRUNCATE TABLE dbo.stg_posting_skills;

    PRINT 'All staging tables truncated.';
END;
GO
