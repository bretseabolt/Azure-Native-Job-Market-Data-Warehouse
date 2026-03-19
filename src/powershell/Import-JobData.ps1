<#
.SYNOPSIS
    Imports job posting data from the Adzuna REST API into the PostgreSQL source database.

.DESCRIPTION
    This script demonstrates PowerShell proficiency for data engineering tasks:
    - REST API consumption using Invoke-RestMethod
    - JSON transformation to tabular format
    - Bulk insertion into PostgreSQL via Npgsql .NET provider
    - Structured error handling, retry logic, and logging

.PARAMETER AppId
    Adzuna application ID (or set ADZUNA_APP_ID environment variable).

.PARAMETER ApiKey
    Adzuna API key (or set ADZUNA_API_KEY environment variable).

.PARAMETER PgConnectionString
    PostgreSQL connection string. Default: localhost/jobmarket.

.PARAMETER MaxPages
    Maximum API pages to fetch (50 results per page). Default: 5.

.PARAMETER Query
    Job search query string. Default: "data engineer".

.PARAMETER LogPath
    Path for the log file. Default: ../../logs/import.log.

.EXAMPLE
    .\Import-JobData.ps1 -AppId "abc123" -ApiKey "xyz789" -MaxPages 3

.NOTES
    Author:  Bret Seabolt
    Created: 2026-03-18
    Requires: PowerShell 7+
#>

[CmdletBinding()]
param(
    [string]$AppId = $env:ADZUNA_APP_ID,
    [string]$ApiKey = $env:ADZUNA_API_KEY,
    [string]$PgConnectionString = "Host=localhost;Port=5432;Database=jobmarket;Username=etl;Password=etlpassword",
    [int]$MaxPages = 5,
    [string]$Query = "data engineer",
    [string]$LogPath = (Join-Path $PSScriptRoot "..\..\logs\import.log")
)

# ──────────────────────────────────────────────
#  Logging
# ──────────────────────────────────────────────

$LogDir = Split-Path $LogPath -Parent
if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "[$timestamp] [$Level] $Message"
    Write-Host $entry
    Add-Content -Path $LogPath -Value $entry
}

# ──────────────────────────────────────────────
#  Validation
# ──────────────────────────────────────────────

if (-not $AppId -or -not $ApiKey) {
    Write-Log "ADZUNA_APP_ID and ADZUNA_API_KEY must be set (param or env var)." -Level "ERROR"
    exit 1
}

Write-Log "=== Job Data Import Started ==="
Write-Log "Query: '$Query', MaxPages: $MaxPages"

# ──────────────────────────────────────────────
#  API Fetch with Retry Logic
# ──────────────────────────────────────────────

function Invoke-AdzunaAPI {
    param([int]$Page)

    $baseUrl = "https://api.adzuna.com/v1/api/jobs/us/search/$Page"
    $params = @{
        app_id           = $AppId
        app_key          = $ApiKey
        results_per_page = 50
        what             = $Query
        where            = "United States"
        sort_by          = "date"
    }

    $maxRetries = 3
    $retryDelay = 2

    for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
        try {
            $response = Invoke-RestMethod -Uri $baseUrl -Method Get -Body $params -TimeoutSec 30
            return $response.results
        }
        catch {
            Write-Log "API attempt $attempt/$maxRetries failed: $($_.Exception.Message)" -Level "WARN"
            if ($attempt -lt $maxRetries) {
                Start-Sleep -Seconds ($retryDelay * $attempt)
            }
            else {
                Write-Log "All retries exhausted for page $Page." -Level "ERROR"
                return @()
            }
        }
    }
}

# ──────────────────────────────────────────────
#  Fetch All Pages
# ──────────────────────────────────────────────

$allPostings = @()

for ($page = 1; $page -le $MaxPages; $page++) {
    Write-Log "Fetching page $page of $MaxPages..."
    $results = Invoke-AdzunaAPI -Page $page

    if ($results.Count -eq 0) {
        Write-Log "No more results at page $page. Stopping."
        break
    }

    $allPostings += $results
    Start-Sleep -Milliseconds 500  # Rate limit courtesy
}

Write-Log "Total postings fetched: $($allPostings.Count)"

if ($allPostings.Count -eq 0) {
    Write-Log "No data to import. Exiting." -Level "WARN"
    exit 0
}

# ──────────────────────────────────────────────
#  Transform & Insert into PostgreSQL
# ──────────────────────────────────────────────

try {
    # Load Npgsql .NET provider (install via: Install-Module -Name Npgsql)
    Add-Type -Path (Join-Path $PSScriptRoot "..\..\lib\Npgsql.dll") -ErrorAction SilentlyContinue

    $conn = New-Object Npgsql.NpgsqlConnection($PgConnectionString)
    $conn.Open()
    Write-Log "Connected to PostgreSQL."

    $insertedCount = 0
    $skippedCount = 0

    foreach ($posting in $allPostings) {
        try {
            $externalId = $posting.id
            $title = ($posting.title -replace "'", "''").Substring(0, [Math]::Min($posting.title.Length, 300))
            $companyName = ($posting.company.display_name -replace "'", "''")
            $locationDisplay = ($posting.location.display_name -replace "'", "''")
            $salaryMin = if ($posting.salary_min) { $posting.salary_min } else { "NULL" }
            $salaryMax = if ($posting.salary_max) { $posting.salary_max } else { "NULL" }
            $postedDate = ($posting.created).Substring(0, 10)
            $description = if ($posting.description) {
                ($posting.description -replace "'", "''").Substring(0, [Math]::Min($posting.description.Length, 2000))
            } else { "" }

            # Upsert into companies (simplified — full normalization in seed script)
            $sql = @"
INSERT INTO job_market.companies (company_name, size_category)
VALUES ('$companyName', 'Unknown')
ON CONFLICT DO NOTHING;
"@
            $cmd = $conn.CreateCommand()
            $cmd.CommandText = $sql
            $cmd.ExecuteNonQuery() | Out-Null

            # Insert job posting
            $sql = @"
INSERT INTO job_market.job_postings (external_id, title, description, company_id, location_id, salary_min, salary_max, posted_date)
SELECT
    '$externalId',
    '$title',
    '$description',
    COALESCE((SELECT company_id FROM job_market.companies WHERE company_name = '$companyName' LIMIT 1), 1),
    COALESCE((SELECT location_id FROM job_market.locations WHERE city = '$locationDisplay' LIMIT 1), 1),
    $salaryMin,
    $salaryMax,
    '$postedDate'
WHERE NOT EXISTS (
    SELECT 1 FROM job_market.job_postings WHERE external_id = '$externalId'
);
"@
            $cmd = $conn.CreateCommand()
            $cmd.CommandText = $sql
            $rows = $cmd.ExecuteNonQuery()

            if ($rows -gt 0) { $insertedCount++ } else { $skippedCount++ }
        }
        catch {
            Write-Log "Error inserting posting $($posting.id): $($_.Exception.Message)" -Level "WARN"
            $skippedCount++
        }
    }

    Write-Log "Import complete — Inserted: $insertedCount, Skipped: $skippedCount"
}
catch {
    Write-Log "Database connection error: $($_.Exception.Message)" -Level "ERROR"
    exit 1
}
finally {
    if ($conn -and $conn.State -eq 'Open') {
        $conn.Close()
        Write-Log "PostgreSQL connection closed."
    }
}

Write-Log "=== Job Data Import Finished ==="
