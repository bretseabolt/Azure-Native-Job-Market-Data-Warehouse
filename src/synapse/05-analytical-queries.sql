/*
 ============================================================================
  Analytical Queries — Job Market Data Warehouse
  
  Purpose:  Complex SQL queries demonstrating proficiency in:
            - Window functions (RANK, DENSE_RANK, ROW_NUMBER, LAG, LEAD)
            - ROLLUP / GROUPING SETS for hierarchical aggregation
            - Self-joins for co-occurrence analysis
            - CTEs and subqueries
            - Performance-optimized patterns for columnstore
            
  Each query includes inline documentation explaining the business
  question, SQL technique, and optimization considerations.
  
  DBMS:     Azure Synapse Analytics (Dedicated SQL Pool)
  Author:   Bret Seabolt
  Created:  2026-03-18
 ============================================================================
*/

-- ═══════════════════════════════════════════════
--  1.  SALARY ANALYSIS BY SKILL — Window Functions
-- ═══════════════════════════════════════════════

/*
    Business Question:
    "Which skills command the highest average salaries, and how does
     each skill rank within its category?"
    
    SQL Techniques:  RANK(), DENSE_RANK(), AVG with GROUP BY
*/

WITH skill_salaries AS (
    SELECT
        ds.skill_category,
        ds.skill_name,
        COUNT(*)                                            AS posting_count,
        AVG(f.salary_mid)                                   AS avg_salary,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY f.salary_mid)
            OVER (PARTITION BY ds.skill_name)               AS median_salary,
        MIN(f.salary_min)                                   AS floor_salary,
        MAX(f.salary_max)                                   AS ceiling_salary
    FROM dbo.fact_job_postings f
    INNER JOIN dbo.dim_skill ds ON f.skill_key = ds.skill_key
    WHERE f.salary_min IS NOT NULL
      AND f.salary_max IS NOT NULL
    GROUP BY ds.skill_category, ds.skill_name
    HAVING COUNT(*) >= 3  -- minimum sample size
)

SELECT
    skill_category,
    skill_name,
    posting_count,
    FORMAT(avg_salary, 'C0')                                AS avg_salary,
    FORMAT(median_salary, 'C0')                             AS median_salary,
    FORMAT(ceiling_salary - floor_salary, 'C0')             AS salary_range,
    RANK()       OVER (ORDER BY avg_salary DESC)            AS overall_rank,
    DENSE_RANK() OVER (
        PARTITION BY skill_category
        ORDER BY avg_salary DESC
    )                                                       AS category_rank
FROM skill_salaries
ORDER BY overall_rank;

/*
    Optimization Notes:
    - CCI enables batch-mode aggregation on salary columns
    - PARTITION BY on category allows parallel segment processing
    - HAVING COUNT >= 3 reduces noise from rare skills
*/


-- ═══════════════════════════════════════════════
--  2.  GEOGRAPHIC SALARY HEAT MAP — ROLLUP
-- ═══════════════════════════════════════════════

/*
    Business Question:
    "What is the average salary at each geographic level — 
     city, state, region, and overall?"
    
    SQL Techniques:  ROLLUP (hierarchical aggregation), GROUPING()
*/

SELECT
    CASE GROUPING(dl.region)         WHEN 1 THEN '=== ALL REGIONS ===' ELSE dl.region         END AS region,
    CASE GROUPING(dl.state_province) WHEN 1 THEN '--- All States ---' ELSE dl.state_province END AS state,
    CASE GROUPING(dl.city)           WHEN 1 THEN '... All Cities ...' ELSE dl.city           END AS city,
    COUNT(DISTINCT f.source_posting_id)         AS unique_postings,
    COUNT(*)                                    AS fact_rows,
    AVG(f.salary_mid)                           AS avg_salary,
    STDEV(f.salary_mid)                         AS salary_stddev,
    -- Grouping level indicator for application-layer pivoting
    GROUPING(dl.region) + GROUPING(dl.state_province) + GROUPING(dl.city) AS grouping_level
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_location dl ON f.location_key = dl.location_key
WHERE f.salary_min IS NOT NULL
GROUP BY ROLLUP (dl.region, dl.state_province, dl.city)
ORDER BY
    GROUPING(dl.region) DESC,
    dl.region,
    GROUPING(dl.state_province) DESC,
    dl.state_province,
    GROUPING(dl.city) DESC,
    avg_salary DESC;

/*
    Optimization Notes:
    - ROLLUP generates sub-totals at region, state, and grand-total levels
    - Single pass over the CCI segments (vs. 4 separate GROUP BY queries)
    - GROUPING() function identifies which level each row represents
*/


-- ═══════════════════════════════════════════════
--  3.  SKILL CO-OCCURRENCE — Self Join
-- ═══════════════════════════════════════════════

/*
    Business Question:
    "Which skills are most frequently requested TOGETHER in the
     same job posting?"
    
    SQL Techniques:  Self-join, triangle join pattern (A < B to avoid
                     duplicates), COUNT with HAVING
*/

SELECT TOP 20
    ds1.skill_name                              AS skill_a,
    ds2.skill_name                              AS skill_b,
    COUNT(*)                                    AS co_occurrence_count,
    -- What % of Skill A's postings also require Skill B?
    CAST(COUNT(*) * 100.0 / 
         SUM(COUNT(*)) OVER (PARTITION BY ds1.skill_name) 
         AS DECIMAL(5,1))                       AS pct_of_skill_a
FROM dbo.fact_job_postings f1
INNER JOIN dbo.fact_job_postings f2
    ON f1.source_posting_id = f2.source_posting_id  -- Same posting
    AND f1.skill_key < f2.skill_key                  -- Triangle: avoid duplicates
INNER JOIN dbo.dim_skill ds1 ON f1.skill_key = ds1.skill_key
INNER JOIN dbo.dim_skill ds2 ON f2.skill_key = ds2.skill_key
GROUP BY ds1.skill_name, ds2.skill_name
HAVING COUNT(*) >= 5
ORDER BY co_occurrence_count DESC;

/*
    Optimization Notes:
    - Triangle join (A < B) halves the comparison space
    - Batch-mode hash join on CCI is efficient for this pattern
    - HAVING >= 5 prevents noise from rare pairings
*/


-- ═══════════════════════════════════════════════
--  4.  POSTING VOLUME TREND — LAG / LEAD
-- ═══════════════════════════════════════════════

/*
    Business Question:
    "How is job posting volume trending month-over-month?
     Which months show the biggest swings?"
    
    SQL Techniques:  LAG(), LEAD(), computed MoM change
*/

WITH monthly_volume AS (
    SELECT
        dd.year_number,
        dd.month_number,
        dd.month_name,
        COUNT(DISTINCT f.source_posting_id)     AS posting_count,
        AVG(f.salary_mid)                       AS avg_salary,
        COUNT(DISTINCT f.company_key)           AS unique_employers
    FROM dbo.fact_job_postings f
    INNER JOIN dbo.dim_date dd ON f.date_key = dd.date_key
    GROUP BY dd.year_number, dd.month_number, dd.month_name
)

SELECT
    year_number,
    month_name,
    posting_count,
    unique_employers,
    FORMAT(avg_salary, 'C0')                    AS avg_salary,
    
    -- Previous month comparison
    LAG(posting_count, 1)  OVER (ORDER BY year_number, month_number)
                                                AS prev_month_count,
    
    -- Month-over-month change
    posting_count - LAG(posting_count, 1) OVER (ORDER BY year_number, month_number)
                                                AS mom_change,
    
    -- MoM % change
    CASE
        WHEN LAG(posting_count, 1) OVER (ORDER BY year_number, month_number) > 0
        THEN CAST(
            (posting_count - LAG(posting_count, 1) OVER (ORDER BY year_number, month_number))
            * 100.0 / LAG(posting_count, 1) OVER (ORDER BY year_number, month_number)
            AS DECIMAL(6,1))
        ELSE NULL
    END                                         AS mom_pct_change,

    -- Next month preview
    LEAD(posting_count, 1) OVER (ORDER BY year_number, month_number)
                                                AS next_month_count
FROM monthly_volume
ORDER BY year_number, month_number;


-- ═══════════════════════════════════════════════
--  5.  SENIORITY SALARY DISTRIBUTION — NTILE
-- ═══════════════════════════════════════════════

/*
    Business Question:
    "For each seniority level, what are the 25th, 50th, and 75th
     percentile salary points?"
    
    SQL Techniques:  NTILE, conditional aggregation, quartile analysis
*/

WITH salary_quartiles AS (
    SELECT
        dn.level_name,
        dn.level_rank,
        f.salary_mid,
        NTILE(4) OVER (
            PARTITION BY dn.seniority_key
            ORDER BY f.salary_mid
        )                                       AS quartile
    FROM dbo.fact_job_postings f
    INNER JOIN dbo.dim_seniority dn ON f.seniority_key = dn.seniority_key
    WHERE f.salary_min IS NOT NULL
)

SELECT
    level_name,
    level_rank,
    COUNT(*)                                    AS sample_size,
    FORMAT(MIN(salary_mid), 'C0')               AS min_salary,
    FORMAT(MAX(CASE WHEN quartile = 1 THEN salary_mid END), 'C0')  AS p25,
    FORMAT(MAX(CASE WHEN quartile = 2 THEN salary_mid END), 'C0')  AS p50_median,
    FORMAT(MAX(CASE WHEN quartile = 3 THEN salary_mid END), 'C0')  AS p75,
    FORMAT(MAX(salary_mid), 'C0')               AS max_salary,
    FORMAT(MAX(CASE WHEN quartile = 3 THEN salary_mid END)
         - MAX(CASE WHEN quartile = 1 THEN salary_mid END), 'C0')  AS iqr
FROM salary_quartiles
GROUP BY level_name, level_rank
ORDER BY level_rank;


-- ═══════════════════════════════════════════════
--  6.  REMOTE vs ON-SITE GAP ANALYSIS
-- ═══════════════════════════════════════════════

/*
    Business Question:
    "Is there a salary premium for remote positions vs. on-site,
     and does it vary by seniority level?"
    
    SQL Techniques:  PIVOT-style conditional aggregation, CASE expressions
*/

SELECT
    dn.level_name                               AS seniority,
    -- Remote stats
    COUNT(CASE WHEN f.is_remote = 1 THEN 1 END) AS remote_count,
    AVG(CASE WHEN f.is_remote = 1 THEN f.salary_mid END) AS remote_avg_salary,
    -- On-site stats
    COUNT(CASE WHEN f.is_remote = 0 THEN 1 END) AS onsite_count,
    AVG(CASE WHEN f.is_remote = 0 THEN f.salary_mid END) AS onsite_avg_salary,
    -- Premium calculation
    AVG(CASE WHEN f.is_remote = 1 THEN f.salary_mid END)
    - AVG(CASE WHEN f.is_remote = 0 THEN f.salary_mid END) AS remote_premium,
    -- Premium as percentage
    CASE
        WHEN AVG(CASE WHEN f.is_remote = 0 THEN f.salary_mid END) > 0
        THEN CAST(
            (AVG(CASE WHEN f.is_remote = 1 THEN f.salary_mid END)
           - AVG(CASE WHEN f.is_remote = 0 THEN f.salary_mid END))
            * 100.0 / AVG(CASE WHEN f.is_remote = 0 THEN f.salary_mid END)
        AS DECIMAL(5,1))
        ELSE NULL
    END                                         AS remote_premium_pct
FROM dbo.fact_job_postings f
INNER JOIN dbo.dim_seniority dn ON f.seniority_key = dn.seniority_key
WHERE f.salary_min IS NOT NULL
GROUP BY dn.level_name, dn.level_rank
ORDER BY dn.level_rank;
