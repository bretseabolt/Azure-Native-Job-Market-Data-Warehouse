# Azure-Native Job Market Data Warehouse

**An enterprise-grade ETL pipeline and dimensional data warehouse** built on the Microsoft Azure ecosystem, demonstrating end-to-end competency in SQL Server, Azure Synapse Analytics, Azure Data Factory, PowerShell automation, and data modeling.

---

## Architecture

```mermaid
flowchart LR
    subgraph Source ["Source Systems"]
        API["Adzuna REST API"]
        PG["PostgreSQL<br/>(OLTP Database)"]
    end

    subgraph Automation ["PowerShell"]
        PS1["Import-JobData.ps1"]
        PS2["Invoke-SQLBackup.ps1"]
        PS3["Start-ADFPipeline.ps1"]
    end

    subgraph Azure ["Azure Cloud"]
        ADF["Azure Data Factory<br/>PL_IngestJobData"]
        KV["Azure Key Vault"]
        STG["Synapse<br/>Staging Tables"]
        DW["Synapse Dedicated Pool<br/>Star Schema"]
    end

    API -->|JSON| PS1
    PS1 -->|Bulk Insert| PG
    PG -->|Copy Activities| ADF
    KV -.->|Secrets| ADF
    ADF -->|Truncate & Load| STG
    STG -->|Stored Procedures<br/>MERGE/Upsert| DW
    PS3 -->|Trigger| ADF
    PS2 -->|Backup| PG
```

## Tech Stack

| Layer | Technology |
|-------|-----------|
| Source Database | **PostgreSQL 15+** (normalized OLTP) |
| Target Data Warehouse | **Azure Synapse Analytics** Dedicated SQL Pool |
| ETL Orchestration | **Azure Data Factory** (ARM-template defined) |
| Automation | **PowerShell 7+** (API ingestion, backup, pipeline trigger) |
| Infrastructure | **Azure Bicep** (IaC deployment) |
| Secrets | **Azure Key Vault** |

## Job Requirement Coverage

| Requirement | Where It's Demonstrated |
|---|---|
| SQL Server + additional DBMS | PostgreSQL source (`src/postgres/`) + Synapse target (`src/synapse/`) |
| Azure Cloud / Synapse Dedicated Pools | Star schema + CCI on Synapse (`src/synapse/01-star-schema.sql`) |
| Azure Data Factory | Complete pipeline ARM template (`src/adf/arm-template.json`) |
| Write, understand, optimize SQL | 6 complex analytical queries (`src/synapse/05-analytical-queries.sql`) |
| SQL backup and recovery | Backup strategy + 5-scenario restore runbook (`src/backup/`) |
| Columnstore indexes | Before/after CCI performance analysis (`src/synapse/04-columnstore-indexes.sql`) |
| Dimensional modeling / warehousing | Kimball star schema with 5 dimensions + fact table |
| Documentation | Data dictionary, transformation flows, architecture docs (`docs/`) |
| PowerShell automation | 3 production-grade scripts (`src/powershell/`) |

## Project Structure

```
data-engineer/
├── README.md                             
├── docs/
│   ├── architecture.md                   # System design + data flow
│   ├── data-dictionary.md                # Every table/column documented
│   └── transformation-flows.md           # ETL logic documentation
├── src/
│   ├── postgres/                         # Source OLTP database
│   │   ├── 01-create-schema.sql          # Normalized schema (5 tables)
│   │   └── 02-seed-data.py              # Adzuna API → seed data
│   ├── synapse/                          # Target data warehouse
│   │   ├── 01-star-schema.sql            # Fact + 5 dimension tables
│   │   ├── 02-staging-tables.sql         # ADF landing zone
│   │   ├── 03-stored-procedures.sql      # SCD Type 1 merge procs
│   │   ├── 04-columnstore-indexes.sql    # CCI optimization analysis
│   │   └── 05-analytical-queries.sql     # Complex SQL showcase
│   ├── adf/
│   │   └── arm-template.json             # Complete ADF pipeline
│   ├── powershell/
│   │   ├── Import-JobData.ps1            # API → PostgreSQL ingestion
│   │   ├── Invoke-SQLBackup.ps1          # Automated backup + Azure upload
│   │   └── Start-ADFPipeline.ps1         # Pipeline trigger + monitoring
│   └── backup/
│       ├── backup-strategy.sql           # Full/Diff/Log backup plan
│       └── restore-runbook.sql           # 5 recovery scenarios
└── infrastructure/
    └── deploy.bicep                      # Azure resource deployment
```

## Quick Start

### Prerequisites
- Python 3.10+ (for seed data generation)
- PowerShell 7+ with `SqlServer` and `Az.*` modules
- Adzuna API credentials (`ADZUNA_APP_ID`, `ADZUNA_API_KEY`)

### 1. Generate Seed Data
```bash
cd src/postgres
pip install requests faker
python 02-seed-data.py --dry-run --output-dir ../../data/seed
```

### 2. Deploy Infrastructure (optional)
```bash
az deployment group create \
  --resource-group rg-jobmarket-dev \
  --template-file infrastructure/deploy.bicep \
  --parameters environment=dev sqlAdminPassword=<your-password>
```

### 3. Create Source Schema
```sql
-- Run against PostgreSQL
\i src/postgres/01-create-schema.sql
-- Then load seed data
\i data/seed/sql/seed_industries.sql
\i data/seed/sql/seed_companies.sql
-- ... etc.
```

### 4. Create Warehouse Schema
```sql
-- Run against Synapse Dedicated Pool (in order)
-- 01-star-schema.sql  →  02-staging-tables.sql  →  03-stored-procedures.sql
```

### 5. Deploy ADF Pipeline
```bash
az deployment group create \
  --resource-group rg-jobmarket-dev \
  --template-file src/adf/arm-template.json \
  --parameters factoryName=adf-jobmarket-dev ...
```

## Dimensional Model

```mermaid
erDiagram
    fact_job_postings ||--o{ dim_date : date_key
    fact_job_postings ||--o{ dim_company : company_key
    fact_job_postings ||--o{ dim_location : location_key
    fact_job_postings ||--o{ dim_skill : skill_key
    fact_job_postings ||--o{ dim_seniority : seniority_key

    fact_job_postings {
        bigint posting_fact_id PK
        int date_key FK
        int company_key FK
        int location_key FK
        int skill_key FK
        int seniority_key FK
        decimal salary_min
        decimal salary_max
        decimal salary_mid
        bit is_remote
    }

    dim_date {
        int date_key PK
        date full_date
        int year_number
        varchar month_name
        int fiscal_quarter
    }

    dim_company {
        int company_key PK
        varchar company_name
        varchar size_category
        varchar industry_name
    }

    dim_location {
        int location_key PK
        varchar city
        varchar state_province
        varchar region
    }

    dim_skill {
        int skill_key PK
        varchar skill_name
        varchar skill_category
    }

    dim_seniority {
        int seniority_key PK
        varchar level_name
        int level_rank
    }
```

## Author

**Bret Seabolt** — [GitHub](https://github.com/bretseabolt) | [LinkedIn](https://linkedin.com/in/bretseabolt)
