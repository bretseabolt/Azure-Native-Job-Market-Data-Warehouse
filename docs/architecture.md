# System Architecture

## Overview

The Job Market Data Warehouse follows a classic **Extract-Load-Transform (ELT)** pattern, moving data from a normalized PostgreSQL source through Azure Data Factory into an Azure Synapse Analytics star schema.

## Data Flow

```mermaid
flowchart TB
    subgraph Extract ["1. EXTRACT"]
        A1["Adzuna REST API"] -->|JSON| A2["Import-JobData.ps1<br/>(PowerShell)"]
        A2 -->|Bulk Insert| A3["PostgreSQL<br/>OLTP Source"]
    end

    subgraph Load ["2. LOAD (Azure Data Factory)"]
        B1["PL_IngestJobData Pipeline"] -->|"Step 1"| B2["Truncate Staging Tables"]
        B2 -->|"Step 2"| B3["Copy Activities (×5)<br/>PostgreSQL → Synapse Staging"]
        B3 -->|"Step 3"| B4["Stored Procedure Activities<br/>Merge into Star Schema"]
    end

    subgraph Transform ["3. TRANSFORM (Synapse)"]
        C1["Staging Tables<br/>(HEAP, ROUND_ROBIN)"]
        C2["Dimension Loads<br/>SCD Type 1 Upsert"]
        C3["Fact Load<br/>Surrogate Key Lookups"]
        C4["Star Schema<br/>Columnstore Indexed"]
    end

    A3 --> B1
    B3 --> C1
    C1 --> C2
    C2 --> C3
    C3 --> C4

    subgraph Operations ["4. OPERATIONS"]
        D1["Invoke-SQLBackup.ps1<br/>Full/Diff/Log Backups"]
        D2["Azure Blob Storage<br/>Offsite Backup"]
        D3["Start-ADFPipeline.ps1<br/>Trigger & Monitor"]
    end

    C4 -.-> D1
    D1 --> D2
    D3 -->|Trigger| B1
```

## Design Decisions

### Why ELT, not ETL?

| Consideration | ETL | ELT (Chosen) |
|---|---|---|
| Transformation engine | External (SSIS, Spark) | Target database (Synapse) |
| Data movement | Transform before load | Load raw, transform in-place |
| Scalability | Limited by ETL server | Leverages Synapse MPP engine |
| Complexity | Additional infrastructure | Simpler — SQL-based transforms |

Synapse's Massively Parallel Processing (MPP) engine is purpose-built for transformations at scale, making ELT the natural choice.

### Why Star Schema?

- **Kimball methodology** is the industry standard for dimensional modeling
- Star schemas optimize for **read-heavy analytical workloads** (vs. normalized schemas for OLTP)
- Synapse's distribution strategies (`REPLICATE` for dims, `HASH` for facts) align perfectly with star schema access patterns
- Columnstore indexes on fact tables provide 5-10x compression and batch-mode execution

### Why PostgreSQL as Source?

- Demonstrates proficiency with a **second DBMS** beyond SQL Server
- Realistic OLTP workload: normalized schema, row-level indexes, ACID transactions
- Native Azure integration via Azure Database for PostgreSQL (Flexible Server)

### Incremental Load Strategy

The pipeline uses a **watermark-based incremental pattern**:
1. Store `last_loaded_at` timestamp per source table in `etl_watermarks`
2. ADF `Lookup` activity reads the watermark
3. Copy activities filter: `WHERE updated_at > @{watermark}`
4. After successful merge, update the watermark

This avoids full-table scans on subsequent runs.

## Security Architecture

```mermaid
flowchart LR
    KV["Azure Key Vault"] -->|"Connection Strings"| ADF["Data Factory"]
    KV -->|"SQL Password"| SYN["Synapse"]
    KV -->|"API Keys"| PS["PowerShell Scripts"]
    ADF -->|"Managed Identity"| KV
    SYN -->|"Managed Identity"| KV
```

- All secrets stored in **Azure Key Vault** (never hardcoded)
- ADF and Synapse authenticate to Key Vault via **Managed Identity** (no password management)
- SQL connections use Key Vault-referenced connection strings
