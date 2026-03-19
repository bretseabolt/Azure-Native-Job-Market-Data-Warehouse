/*
 ============================================================================
  PostgreSQL Source OLTP Schema — Job Market Data
  
  Purpose:  Normalized transactional schema representing the operational
            source system.  Feeds the Azure Data Factory pipeline which
            extracts data into the Synapse Analytics star-schema warehouse.
            
  DBMS:     PostgreSQL 15+
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ─────────────────────────────────────────────
-- 1.  Schema container
-- ─────────────────────────────────────────────
CREATE SCHEMA IF NOT EXISTS job_market;
SET search_path TO job_market, public;

-- ─────────────────────────────────────────────
-- 2.  Lookup / Reference Tables
-- ─────────────────────────────────────────────

CREATE TABLE job_market.industries (
    industry_id     SERIAL          PRIMARY KEY,
    industry_name   VARCHAR(120)    NOT NULL UNIQUE,
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

CREATE TABLE job_market.seniority_levels (
    seniority_id    SERIAL          PRIMARY KEY,
    level_name      VARCHAR(50)     NOT NULL UNIQUE,   -- Junior, Mid, Senior, Lead, Principal
    level_rank      SMALLINT        NOT NULL UNIQUE,   -- 1‑5 ordinal for sorting
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

INSERT INTO job_market.seniority_levels (level_name, level_rank) VALUES
    ('Junior',    1),
    ('Mid',       2),
    ('Senior',    3),
    ('Lead',      4),
    ('Principal', 5);

CREATE TABLE job_market.skill_categories (
    category_id     SERIAL          PRIMARY KEY,
    category_name   VARCHAR(80)     NOT NULL UNIQUE,   -- Language, Framework, Cloud, Database, etc.
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

INSERT INTO job_market.skill_categories (category_name) VALUES
    ('Language'),
    ('Framework'),
    ('Cloud Platform'),
    ('Database'),
    ('DevOps / CI-CD'),
    ('Data Engineering'),
    ('Soft Skill');

-- ─────────────────────────────────────────────
-- 3.  Core Entity Tables
-- ─────────────────────────────────────────────

CREATE TABLE job_market.companies (
    company_id      SERIAL          PRIMARY KEY,
    company_name    VARCHAR(200)    NOT NULL,
    size_category   VARCHAR(30),            -- Startup, SMB, Enterprise
    industry_id     INT             REFERENCES job_market.industries(industry_id),
    website_url     VARCHAR(500),
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_companies_industry ON job_market.companies(industry_id);

CREATE TABLE job_market.locations (
    location_id     SERIAL          PRIMARY KEY,
    city            VARCHAR(120)    NOT NULL,
    state_province  VARCHAR(80),
    country         VARCHAR(80)     NOT NULL DEFAULT 'United States',
    metro_area      VARCHAR(120),
    region          VARCHAR(60),             -- Northeast, Southeast, West, etc.
    latitude        NUMERIC(9,6),
    longitude       NUMERIC(9,6),
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_locations_state ON job_market.locations(state_province);
CREATE INDEX idx_locations_metro  ON job_market.locations(metro_area);

CREATE TABLE job_market.skills (
    skill_id        SERIAL          PRIMARY KEY,
    skill_name      VARCHAR(100)    NOT NULL UNIQUE,
    category_id     INT             REFERENCES job_market.skill_categories(category_id),
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_skills_category ON job_market.skills(category_id);

CREATE TABLE job_market.job_postings (
    posting_id      SERIAL          PRIMARY KEY,
    external_id     VARCHAR(120)    UNIQUE,              -- Adzuna job ID
    title           VARCHAR(300)    NOT NULL,
    description     TEXT,
    company_id      INT             NOT NULL REFERENCES job_market.companies(company_id),
    location_id     INT             NOT NULL REFERENCES job_market.locations(location_id),
    seniority_id    INT             REFERENCES job_market.seniority_levels(seniority_id),
    salary_min      NUMERIC(12,2),
    salary_max      NUMERIC(12,2),
    salary_currency CHAR(3)         DEFAULT 'USD',
    employment_type VARCHAR(30)     DEFAULT 'Full-time', -- Full-time, Contract, Part-time
    is_remote       BOOLEAN         DEFAULT FALSE,
    posted_date     DATE            NOT NULL,
    expiry_date     DATE,
    source_api      VARCHAR(60)     DEFAULT 'Adzuna',
    raw_json        JSONB,                               -- Original API response for lineage
    created_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_postings_company   ON job_market.job_postings(company_id);
CREATE INDEX idx_postings_location  ON job_market.job_postings(location_id);
CREATE INDEX idx_postings_seniority ON job_market.job_postings(seniority_id);
CREATE INDEX idx_postings_posted    ON job_market.job_postings(posted_date);
CREATE INDEX idx_postings_salary    ON job_market.job_postings(salary_min, salary_max);

-- ─────────────────────────────────────────────
-- 4.  Junction Table  (many-to-many)
-- ─────────────────────────────────────────────

CREATE TABLE job_market.posting_skills (
    posting_id      INT     NOT NULL REFERENCES job_market.job_postings(posting_id) ON DELETE CASCADE,
    skill_id        INT     NOT NULL REFERENCES job_market.skills(skill_id) ON DELETE CASCADE,
    is_required     BOOLEAN DEFAULT TRUE,    -- Required vs. nice-to-have
    PRIMARY KEY (posting_id, skill_id)
);

CREATE INDEX idx_posting_skills_skill ON job_market.posting_skills(skill_id);

-- ─────────────────────────────────────────────
-- 5.  Watermark table for incremental loads
-- ─────────────────────────────────────────────

CREATE TABLE job_market.etl_watermarks (
    table_name      VARCHAR(128)    PRIMARY KEY,
    last_loaded_at  TIMESTAMPTZ     NOT NULL DEFAULT '1900-01-01'::TIMESTAMPTZ,
    rows_loaded     BIGINT          DEFAULT 0,
    updated_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

INSERT INTO job_market.etl_watermarks (table_name) VALUES
    ('job_postings'),
    ('companies'),
    ('locations'),
    ('skills'),
    ('posting_skills');

-- ─────────────────────────────────────────────
-- 6.  Trigger:  auto-update updated_at columns
-- ─────────────────────────────────────────────

CREATE OR REPLACE FUNCTION job_market.fn_set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_companies_updated
    BEFORE UPDATE ON job_market.companies
    FOR EACH ROW EXECUTE FUNCTION job_market.fn_set_updated_at();

CREATE TRIGGER trg_postings_updated
    BEFORE UPDATE ON job_market.job_postings
    FOR EACH ROW EXECUTE FUNCTION job_market.fn_set_updated_at();
