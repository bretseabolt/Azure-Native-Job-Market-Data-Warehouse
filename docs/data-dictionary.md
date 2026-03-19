# Data Dictionary

Complete schema reference for both the PostgreSQL source (OLTP) and Synapse target (DW) databases.

---

## PostgreSQL Source Schema (`job_market`)

### `industries`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `industry_id` | SERIAL (PK) | NO | Auto-incrementing surrogate key |
| `industry_name` | VARCHAR(120) | NO | Industry sector name (e.g., "Technology", "Finance") |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |

### `seniority_levels`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `seniority_id` | SERIAL (PK) | NO | Surrogate key |
| `level_name` | VARCHAR(50) | NO | Human-readable name: Junior, Mid, Senior, Lead, Principal |
| `level_rank` | SMALLINT | NO | Ordinal for sorting (1–5) |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |

### `skill_categories`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `category_id` | SERIAL (PK) | NO | Surrogate key |
| `category_name` | VARCHAR(80) | NO | Category: Language, Framework, Cloud Platform, Database, DevOps, Data Engineering, Soft Skill |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |

### `companies`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `company_id` | SERIAL (PK) | NO | Surrogate key |
| `company_name` | VARCHAR(200) | NO | Employer name |
| `size_category` | VARCHAR(30) | YES | Startup, SMB, or Enterprise |
| `industry_id` | INT (FK) | YES | → `industries.industry_id` |
| `website_url` | VARCHAR(500) | YES | Company website |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |
| `updated_at` | TIMESTAMPTZ | NO | Last modification (trigger-maintained) |

### `locations`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `location_id` | SERIAL (PK) | NO | Surrogate key |
| `city` | VARCHAR(120) | NO | City name |
| `state_province` | VARCHAR(80) | YES | State or province abbreviation |
| `country` | VARCHAR(80) | NO | Default: "United States" |
| `metro_area` | VARCHAR(120) | YES | Metropolitan statistical area |
| `region` | VARCHAR(60) | YES | US region: Northeast, Southeast, Midwest, West |
| `latitude` | NUMERIC(9,6) | YES | Geographic latitude |
| `longitude` | NUMERIC(9,6) | YES | Geographic longitude |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |

### `skills`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `skill_id` | SERIAL (PK) | NO | Surrogate key |
| `skill_name` | VARCHAR(100) | NO | Skill name (e.g., "Python", "SQL Server") |
| `category_id` | INT (FK) | YES | → `skill_categories.category_id` |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |

### `job_postings`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `posting_id` | SERIAL (PK) | NO | Surrogate key |
| `external_id` | VARCHAR(120) | YES | Adzuna job ID (natural key) |
| `title` | VARCHAR(300) | NO | Job posting title |
| `description` | TEXT | YES | Full job description text |
| `company_id` | INT (FK) | NO | → `companies.company_id` |
| `location_id` | INT (FK) | NO | → `locations.location_id` |
| `seniority_id` | INT (FK) | YES | → `seniority_levels.seniority_id` |
| `salary_min` | NUMERIC(12,2) | YES | Minimum salary (annual USD) |
| `salary_max` | NUMERIC(12,2) | YES | Maximum salary (annual USD) |
| `salary_currency` | CHAR(3) | YES | Default: "USD" |
| `employment_type` | VARCHAR(30) | YES | Full-time, Contract, Part-time |
| `is_remote` | BOOLEAN | YES | Whether the role allows remote work |
| `posted_date` | DATE | NO | Date the posting was published |
| `expiry_date` | DATE | YES | Date the posting expires |
| `source_api` | VARCHAR(60) | YES | Default: "Adzuna" |
| `raw_json` | JSONB | YES | Original API response for data lineage |
| `created_at` | TIMESTAMPTZ | NO | Row creation timestamp |
| `updated_at` | TIMESTAMPTZ | NO | Last modification (trigger-maintained) |

### `posting_skills` (Junction)
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `posting_id` | INT (PK/FK) | NO | → `job_postings.posting_id` |
| `skill_id` | INT (PK/FK) | NO | → `skills.skill_id` |
| `is_required` | BOOLEAN | YES | TRUE = required, FALSE = nice-to-have |

### `etl_watermarks`
| Column | Type | Nullable | Description |
|--------|------|----------|-------------|
| `table_name` | VARCHAR(128) (PK) | NO | Source table name being tracked |
| `last_loaded_at` | TIMESTAMPTZ | NO | Timestamp of last successful ETL load |
| `rows_loaded` | BIGINT | YES | Cumulative rows loaded |
| `updated_at` | TIMESTAMPTZ | NO | Last watermark update |

---

## Synapse Target Schema (`dbo`)

### `dim_date`
| Column | Type | Distribution | Description |
|--------|------|-------------|-------------|
| `date_key` | INT (PK) | REPLICATE | Surrogate key (YYYYMMDD format) |
| `full_date` | DATE | | Calendar date |
| `day_of_week` | TINYINT | | 1=Monday through 7=Sunday |
| `day_name` | VARCHAR(10) | | e.g., "Monday" |
| `day_of_month` | TINYINT | | 1–31 |
| `day_of_year` | SMALLINT | | 1–366 |
| `week_of_year` | TINYINT | | ISO week number |
| `month_number` | TINYINT | | 1–12 |
| `month_name` | VARCHAR(10) | | e.g., "January" |
| `quarter_number` | TINYINT | | Calendar quarter (1–4) |
| `year_number` | SMALLINT | | Four-digit year |
| `fiscal_quarter` | TINYINT | | Fiscal quarter (July = Q1) |
| `fiscal_year` | SMALLINT | | Fiscal year |
| `is_weekend` | BIT | | 1 = Saturday or Sunday |
| `is_holiday` | BIT | | 1 = observed holiday |

### `dim_company`
| Column | Type | Distribution | Description |
|--------|------|-------------|-------------|
| `company_key` | INT (PK) | REPLICATE | Surrogate key |
| `company_name` | NVARCHAR(200) | | Company / employer name |
| `size_category` | NVARCHAR(30) | | Startup, SMB, Enterprise |
| `industry_name` | NVARCHAR(120) | | Denormalized from `industries` |
| `source_company_id` | INT | | Natural key from PostgreSQL |
| `effective_date` | DATE | | SCD effective date |
| `is_current` | BIT | | 1 = active record |

### `dim_location`
| Column | Type | Distribution | Description |
|--------|------|-------------|-------------|
| `location_key` | INT (PK) | REPLICATE | Surrogate key |
| `city` | NVARCHAR(120) | | City name |
| `state_province` | NVARCHAR(80) | | State abbreviation |
| `metro_area` | NVARCHAR(120) | | Metro statistical area |
| `region` | NVARCHAR(60) | | US region |
| `country` | NVARCHAR(80) | | Default: "United States" |
| `source_location_id` | INT | | Natural key from PostgreSQL |
| `effective_date` | DATE | | SCD effective date |
| `is_current` | BIT | | 1 = active record |

### `dim_skill`
| Column | Type | Distribution | Description |
|--------|------|-------------|-------------|
| `skill_key` | INT (PK) | REPLICATE | Surrogate key |
| `skill_name` | NVARCHAR(100) | | Skill name |
| `skill_category` | NVARCHAR(80) | | Category label |
| `source_skill_id` | INT | | Natural key from PostgreSQL |
| `effective_date` | DATE | | SCD effective date |
| `is_current` | BIT | | 1 = active record |

### `dim_seniority`
| Column | Type | Distribution | Description |
|--------|------|-------------|-------------|
| `seniority_key` | INT (PK) | REPLICATE | Surrogate key |
| `level_name` | NVARCHAR(50) | | Junior, Mid, Senior, Lead, Principal |
| `level_rank` | TINYINT | | Ordinal (1–5) |
| `source_seniority_id` | INT | | Natural key from PostgreSQL |
| `effective_date` | DATE | | SCD effective date |
| `is_current` | BIT | | 1 = active record |

### `fact_job_postings`
| Column | Type | Distribution | Description |
|--------|------|-------------|-------------|
| `posting_fact_id` | BIGINT IDENTITY (PK) | HASH | Auto-increment surrogate key |
| `date_key` | INT (FK) | | → `dim_date.date_key` |
| `company_key` | INT (FK) | | → `dim_company.company_key` |
| `location_key` | INT (FK) | | → `dim_location.location_key` |
| `skill_key` | INT (FK) | | → `dim_skill.skill_key` |
| `seniority_key` | INT (FK) | | → `dim_seniority.seniority_key` |
| `external_posting_id` | NVARCHAR(120) | | Degenerate dimension (Adzuna ID) |
| `salary_min` | DECIMAL(12,2) | | Minimum annual salary (USD) |
| `salary_max` | DECIMAL(12,2) | | Maximum annual salary (USD) |
| `salary_mid` | DECIMAL(12,2) | | Computed: (min + max) / 2 |
| `is_remote` | BIT | | Remote work indicator |
| `source_posting_id` | INT | | Natural key from PostgreSQL |
| `etl_load_date` | DATETIME2 | | Row insert timestamp |

### `etl_control`
| Column | Type | Description |
|--------|------|-------------|
| `pipeline_name` | NVARCHAR(128) (PK) | ADF pipeline identifier |
| `last_run_date` | DATETIME2 | Last successful pipeline execution |
| `last_watermark` | NVARCHAR(200) | High-water mark value |
| `rows_loaded` | BIGINT | Cumulative rows loaded |
| `status` | NVARCHAR(20) | PENDING, RUNNING, SUCCESS, FAILED |
| `updated_at` | DATETIME2 | Last status change |

---

## Source-to-Target Field Mapping

| Source (PostgreSQL) | Target (Synapse) | Transformation |
|---|---|---|
| `companies.company_id` | `dim_company.source_company_id` | Direct map (natural key) |
| `companies.company_name` | `dim_company.company_name` | Direct map |
| `companies.size_category` | `dim_company.size_category` | Direct map |
| `industries.industry_name` | `dim_company.industry_name` | Denormalized via JOIN |
| `locations.location_id` | `dim_location.source_location_id` | Direct map (natural key) |
| `locations.*` | `dim_location.*` | Direct field mapping |
| `skills.skill_id` | `dim_skill.source_skill_id` | Direct map (natural key) |
| `skills.skill_name` | `dim_skill.skill_name` | Direct map |
| `skill_categories.category_name` | `dim_skill.skill_category` | Denormalized via JOIN |
| `job_postings.posted_date` | `fact.date_key` | `FORMAT(posted_date, 'yyyyMMdd')` |
| `job_postings.company_id` | `fact.company_key` | Surrogate lookup via `dim_company` |
| `job_postings.location_id` | `fact.location_key` | Surrogate lookup via `dim_location` |
| `posting_skills.skill_id` | `fact.skill_key` | Surrogate lookup via `dim_skill` |
| `job_postings.seniority_id` | `fact.seniority_key` | Surrogate lookup via `dim_seniority` |
| `job_postings.salary_min` | `fact.salary_min` | Direct map |
| `job_postings.salary_max` | `fact.salary_max` | Direct map |
| *(computed)* | `fact.salary_mid` | `(salary_min + salary_max) / 2` |
