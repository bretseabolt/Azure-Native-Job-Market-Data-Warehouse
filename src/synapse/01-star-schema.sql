/*
 ============================================================================
  Azure Synapse Analytics — Star Schema DDL
  
  Purpose:  Dimensional model for the Job Market Data Warehouse.
            Star schema with one fact table and five dimension tables.
            Designed for Synapse Analytics Dedicated SQL Pool.
  
  Pattern:  Kimball-style star schema
  Grain:    One row per job posting
  
  DBMS:     Azure Synapse Analytics (Dedicated SQL Pool)
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ═══════════════════════════════════════════════
--  DIMENSION TABLES
-- ═══════════════════════════════════════════════

-- ─────────────────────────────────────────────
--  dim_date  —  Standard date dimension
--               Supports fiscal calendar (July start)
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.dim_date', 'U') IS NOT NULL DROP TABLE dbo.dim_date;

CREATE TABLE dbo.dim_date
(
    date_key            INT             NOT NULL,   -- YYYYMMDD surrogate key
    full_date           DATE            NOT NULL,
    day_of_week         TINYINT         NOT NULL,   -- 1=Mon .. 7=Sun
    day_name            VARCHAR(10)     NOT NULL,
    day_of_month        TINYINT         NOT NULL,
    day_of_year         SMALLINT        NOT NULL,
    week_of_year        TINYINT         NOT NULL,
    month_number        TINYINT         NOT NULL,
    month_name          VARCHAR(10)     NOT NULL,
    quarter_number      TINYINT         NOT NULL,   -- Calendar quarter
    year_number         SMALLINT        NOT NULL,
    fiscal_quarter      TINYINT         NOT NULL,   -- Fiscal quarter (July=Q1)
    fiscal_year         SMALLINT        NOT NULL,
    is_weekend          BIT             NOT NULL,
    is_holiday          BIT             NOT NULL DEFAULT 0
)
WITH
(
    DISTRIBUTION = REPLICATE,
    CLUSTERED INDEX (date_key)
);


-- ─────────────────────────────────────────────
--  dim_company  —  Employer / hiring company
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.dim_company', 'U') IS NOT NULL DROP TABLE dbo.dim_company;

CREATE TABLE dbo.dim_company
(
    company_key         INT             NOT NULL,   -- Surrogate key
    company_name        NVARCHAR(200)   NOT NULL,
    size_category       NVARCHAR(30)    NULL,       -- Startup, SMB, Enterprise
    industry_name       NVARCHAR(120)   NULL,
    -- SCD Type 1 metadata
    source_company_id   INT             NULL,       -- NK from PostgreSQL
    effective_date      DATE            NOT NULL DEFAULT GETDATE(),
    is_current          BIT             NOT NULL DEFAULT 1
)
WITH
(
    DISTRIBUTION = REPLICATE,
    CLUSTERED INDEX (company_key)
);


-- ─────────────────────────────────────────────
--  dim_location  —  Geographic hierarchy
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.dim_location', 'U') IS NOT NULL DROP TABLE dbo.dim_location;

CREATE TABLE dbo.dim_location
(
    location_key        INT             NOT NULL,   -- Surrogate key
    city                NVARCHAR(120)   NOT NULL,
    state_province      NVARCHAR(80)    NULL,
    metro_area          NVARCHAR(120)   NULL,
    region              NVARCHAR(60)    NULL,       -- Northeast, Southeast, etc.
    country             NVARCHAR(80)    NOT NULL DEFAULT 'United States',
    -- SCD metadata
    source_location_id  INT             NULL,
    effective_date      DATE            NOT NULL DEFAULT GETDATE(),
    is_current          BIT             NOT NULL DEFAULT 1
)
WITH
(
    DISTRIBUTION = REPLICATE,
    CLUSTERED INDEX (location_key)
);


-- ─────────────────────────────────────────────
--  dim_skill  —  Technical skill / competency
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.dim_skill', 'U') IS NOT NULL DROP TABLE dbo.dim_skill;

CREATE TABLE dbo.dim_skill
(
    skill_key           INT             NOT NULL,   -- Surrogate key
    skill_name          NVARCHAR(100)   NOT NULL,
    skill_category      NVARCHAR(80)    NULL,       -- Language, Framework, Cloud, etc.
    -- SCD metadata
    source_skill_id     INT             NULL,
    effective_date      DATE            NOT NULL DEFAULT GETDATE(),
    is_current          BIT             NOT NULL DEFAULT 1
)
WITH
(
    DISTRIBUTION = REPLICATE,
    CLUSTERED INDEX (skill_key)
);


-- ─────────────────────────────────────────────
--  dim_seniority  —  Career level
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.dim_seniority', 'U') IS NOT NULL DROP TABLE dbo.dim_seniority;

CREATE TABLE dbo.dim_seniority
(
    seniority_key       INT             NOT NULL,   -- Surrogate key
    level_name          NVARCHAR(50)    NOT NULL,
    level_rank          TINYINT         NOT NULL,   -- 1-5 ordinal
    source_seniority_id INT             NULL,
    effective_date      DATE            NOT NULL DEFAULT GETDATE(),
    is_current          BIT             NOT NULL DEFAULT 1
)
WITH
(
    DISTRIBUTION = REPLICATE,
    CLUSTERED INDEX (seniority_key)
);

-- Pre-populate seniority (static dimension)
INSERT INTO dbo.dim_seniority (seniority_key, level_name, level_rank, source_seniority_id)
VALUES
    (1, 'Junior',    1, 1),
    (2, 'Mid',       2, 2),
    (3, 'Senior',    3, 3),
    (4, 'Lead',      4, 4),
    (5, 'Principal', 5, 5);


-- ═══════════════════════════════════════════════
--  FACT TABLE
-- ═══════════════════════════════════════════════

-- ─────────────────────────────────────────────
--  fact_job_postings
--  Grain:  One row per job posting per skill
--          (bridge pattern for many-to-many)
--
--  NOTE: The table is initially created as a HEAP
--        to support fast bulk loading. A clustered
--        columnstore index is applied afterward in
--        04-columnstore-indexes.sql for analytical
--        query performance.
-- ─────────────────────────────────────────────
IF OBJECT_ID('dbo.fact_job_postings', 'U') IS NOT NULL DROP TABLE dbo.fact_job_postings;

CREATE TABLE dbo.fact_job_postings
(
    -- Surrogate key
    posting_fact_id     BIGINT          IDENTITY(1,1)   NOT NULL,

    -- Dimension foreign keys
    date_key            INT             NOT NULL,       -- → dim_date
    company_key         INT             NOT NULL,       -- → dim_company
    location_key        INT             NOT NULL,       -- → dim_location
    skill_key           INT             NOT NULL,       -- → dim_skill
    seniority_key       INT             NOT NULL,       -- → dim_seniority

    -- Degenerate dimension
    external_posting_id NVARCHAR(120)   NULL,           -- Adzuna job ID

    -- Measures
    salary_min          DECIMAL(12,2)   NULL,
    salary_max          DECIMAL(12,2)   NULL,
    salary_mid          AS (salary_min + salary_max) / 2.0  PERSISTED,
    is_remote           BIT             NOT NULL DEFAULT 0,

    -- ETL metadata
    source_posting_id   INT             NULL,           -- NK from PostgreSQL
    etl_load_date       DATETIME2       NOT NULL DEFAULT GETDATE()
)
WITH
(
    DISTRIBUTION = HASH(posting_fact_id),
    HEAP                                                -- CCI applied in step 04
);


-- ═══════════════════════════════════════════════
--  ETL CONTROL TABLE
-- ═══════════════════════════════════════════════

IF OBJECT_ID('dbo.etl_control', 'U') IS NOT NULL DROP TABLE dbo.etl_control;

CREATE TABLE dbo.etl_control
(
    pipeline_name       NVARCHAR(128)   NOT NULL,
    last_run_date       DATETIME2       NOT NULL DEFAULT '1900-01-01',
    last_watermark      NVARCHAR(200)   NULL,
    rows_loaded         BIGINT          DEFAULT 0,
    status              NVARCHAR(20)    DEFAULT 'PENDING',  -- PENDING, RUNNING, SUCCESS, FAILED
    updated_at          DATETIME2       NOT NULL DEFAULT GETDATE()
)
WITH
(
    DISTRIBUTION = REPLICATE,
    CLUSTERED INDEX (pipeline_name)
);

INSERT INTO dbo.etl_control (pipeline_name)
VALUES ('PL_IngestJobData');
