# Transformation Flows

Detailed documentation of every data transformation that occurs as data moves from PostgreSQL through staging into the Synapse star schema.

---

## Pipeline Overview

```mermaid
flowchart LR
    PG["PostgreSQL<br/>OLTP"] -->|ADF Copy| STG["Synapse<br/>Staging"]
    STG -->|usp_Load_Dim*| DIM["Dimension<br/>Tables"]
    STG -->|usp_Load_Fact| FACT["Fact<br/>Table"]
    DIM -.->|Surrogate Keys| FACT
```

**Execution Order:**
1. `usp_TruncateStaging` — Clear staging tables
2. ADF Copy Activities (5 parallel) — PostgreSQL → Staging
3. `usp_Load_DimDate` — Populate date dimension
4. `usp_Load_DimCompany` — Merge companies
5. `usp_Load_DimLocation` — Merge locations
6. `usp_Load_DimSkill` — Merge skills
7. `usp_Load_FactJobPostings` — Load fact with key lookups

---

## Transformation 1: Companies → dim_company

**Procedure:** `usp_Load_DimCompany`  
**SCD Type:** Type 1 (overwrite with latest)

| Step | Description |
|------|-------------|
| 1 | **Denormalize:** ADF Copy query joins `companies` with `industries` to flatten `industry_name` into the staging row |
| 2 | **Update existing:** Match on `source_company_id`, overwrite `company_name`, `size_category`, `industry_name` if any differ |
| 3 | **Insert new:** Rows in staging with no matching `source_company_id` in the dimension get new surrogate keys via `MAX(key) + ROW_NUMBER()` |

**Data Quality Rules:**
- `company_name` must not be NULL (enforced at source)
- `size_category` defaults to NULL if unknown

---

## Transformation 2: Locations → dim_location

**Procedure:** `usp_Load_DimLocation`  
**SCD Type:** Type 1 (overwrite)

| Step | Description |
|------|-------------|
| 1 | **Direct map:** All fields map 1:1 from staging |
| 2 | **Update existing:** Match on `source_location_id`, overwrite if `city`, `state_province`, or `region` changed |
| 3 | **Insert new:** Generate surrogate keys for new locations |

**Data Quality Rules:**
- `city` cannot be NULL
- `region` is derived from state abbreviation via a lookup map (see seed script `REGIONS` dict)

---

## Transformation 3: Skills → dim_skill

**Procedure:** `usp_Load_DimSkill`  
**SCD Type:** Type 1 (overwrite)

| Step | Description |
|------|-------------|
| 1 | **Denormalize:** ADF joins `skills` with `skill_categories` to flatten `category_name` |
| 2 | **Update/Insert:** Standard SCD Type 1 merge on `source_skill_id` |

---

## Transformation 4: Date Dimension

**Procedure:** `usp_Load_DimDate`  
**Pattern:** Generated (not loaded from source)

The date dimension is pre-populated for years 2020–2030 using a loop. Key transformations:

| Field | Logic |
|-------|-------|
| `date_key` | `FORMAT(date, 'yyyyMMdd')` as integer |
| `day_of_week` | `DATEPART(WEEKDAY, date)` |
| `fiscal_quarter` | July=Q1: `CASE WHEN month >= 7 THEN (month-7)/3 + 1 ELSE (month+5)/3 + 1` |
| `fiscal_year` | `CASE WHEN month >= 7 THEN year + 1 ELSE year` |
| `is_weekend` | Saturday (7) or Sunday (1) |

---

## Transformation 5: Job Postings → fact_job_postings

**Procedure:** `usp_Load_FactJobPostings`  
**Pattern:** Insert-only (immutable fact grain)

This is the most complex transformation as it must resolve all dimension surrogate keys.

| Step | Description |
|------|-------------|
| 1 | **Date key lookup:** `CAST(FORMAT(posted_date, 'yyyyMMdd') AS INT)` |
| 2 | **Company key lookup:** JOIN `dim_company` on `source_company_id`, fallback to `-1` (unknown member) |
| 3 | **Location key lookup:** JOIN `dim_location` on `source_location_id`, fallback to `-1` |
| 4 | **Skill key lookup:** JOIN `dim_skill` via `stg_posting_skills` junction, fallback to `-1` |
| 5 | **Seniority key lookup:** JOIN `dim_seniority` on `source_seniority_id`, fallback to `-1` |
| 6 | **Computed measure:** `salary_mid = (salary_min + salary_max) / 2` (persisted computed column) |
| 7 | **Dedup guard:** `WHERE NOT EXISTS` prevents reloading the same posting+skill combination |
| 8 | **ETL control update:** Increment `rows_loaded` and set status to `SUCCESS` |

**Grain:** One row per job posting **per skill**. A posting requiring 5 skills produces 5 fact rows, each linked to a different `skill_key`. This "bridge" pattern enables skill-level analysis without a separate bridge table.

**Unknown Member Handling:** When a dimension lookup fails (e.g., new company added mid-pipeline), the fact row receives key `-1` rather than being rejected. This prevents data loss; the `-1` rows are re-resolved on the next run after dimensions catch up.

---

## Quality Checks

These checks run as part of post-load validation:

| Check | Query |
|-------|-------|
| Orphaned fact rows (company) | `SELECT COUNT(*) FROM fact WHERE company_key NOT IN (SELECT key FROM dim) AND key <> -1` |
| Orphaned fact rows (location) | Same pattern for `location_key` |
| Orphaned fact rows (skill) | Same pattern for `skill_key` |
| Orphaned fact rows (date) | Same pattern for `date_key` |
| Duplicate postings | `SELECT source_posting_id, skill_key, COUNT(*) HAVING COUNT(*) > 1` |
| Salary sanity | `SELECT * WHERE salary_min > salary_max` |
| NULL salary coverage | `SELECT COUNT(*) WHERE salary_min IS NULL / total count` |
