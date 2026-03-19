"""
Seed Data Generator — Job Market Data Warehouse
=================================================
Pulls real job postings from the Adzuna REST API and generates INSERT
statements (+ CSV files) for the PostgreSQL source schema.

Usage
-----
    # Dry-run: generate files only, no DB connection needed
    python 02-seed-data.py --dry-run --output-dir ../../data/seed

    # Live: insert directly into a running PostgreSQL instance
    python 02-seed-data.py --pg-conn "host=localhost dbname=jobmarket user=etl"

Environment
-----------
    Create a .env file in the project root (copy from .env.example):
        ADZUNA_APP_ID=your_app_id
        ADZUNA_API_KEY=your_api_key

    The script auto-loads this via python-dotenv.

Author:  Bret Seabolt
Created: 2026-03-18
"""

import argparse
import csv
import hashlib
import json
import os
import re
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

import requests
from dotenv import load_dotenv

# Load .env from the project root (two levels up from src/postgres/)
_project_root = Path(__file__).resolve().parent.parent.parent
load_dotenv(_project_root / ".env")

# ──────────────────────────────────────────────
# Constants
# ──────────────────────────────────────────────

ADZUNA_BASE_URL = "https://api.adzuna.com/v1/api/jobs/us/search"
RESULTS_PER_PAGE = 50
MAX_PAGES = 10  # up to 500 postings

SKILL_KEYWORDS: dict[str, str] = {
    # Language
    "python": "Language", "java": "Language", "c#": "Language",
    "javascript": "Language", "typescript": "Language", "sql": "Language",
    "r": "Language", "scala": "Language", "go": "Language", "rust": "Language",
    # Framework
    "django": "Framework", "flask": "Framework", "spring": "Framework",
    "react": "Framework", "angular": "Framework", "next.js": "Framework",
    ".net": "Framework", "fastapi": "Framework", "spark": "Framework",
    # Cloud Platform
    "aws": "Cloud Platform", "azure": "Cloud Platform", "gcp": "Cloud Platform",
    "google cloud": "Cloud Platform",
    # Database
    "postgresql": "Database", "mysql": "Database", "sql server": "Database",
    "mongodb": "Database", "redis": "Database", "snowflake": "Database",
    "bigquery": "Database", "dynamodb": "Database", "cosmos db": "Database",
    # DevOps / CI-CD
    "docker": "DevOps / CI-CD", "kubernetes": "DevOps / CI-CD",
    "terraform": "DevOps / CI-CD", "jenkins": "DevOps / CI-CD",
    "github actions": "DevOps / CI-CD", "ci/cd": "DevOps / CI-CD",
    # Data Engineering
    "airflow": "Data Engineering", "kafka": "Data Engineering",
    "dbt": "Data Engineering", "data factory": "Data Engineering",
    "synapse": "Data Engineering", "etl": "Data Engineering",
    "data warehouse": "Data Engineering", "ssis": "Data Engineering",
    "databricks": "Data Engineering", "fivetran": "Data Engineering",
}

SENIORITY_MAP: dict[str, int] = {
    "junior": 1, "entry": 1, "associate": 1, "jr": 1,
    "mid": 2, "intermediate": 2,
    "senior": 3, "sr": 3,
    "lead": 4, "staff": 4, "principal": 5, "architect": 5,
}

SIZE_CATEGORIES = ["Startup", "SMB", "Enterprise"]

REGIONS = {
    "AL": "Southeast", "AK": "West", "AZ": "West", "AR": "Southeast",
    "CA": "West", "CO": "West", "CT": "Northeast", "DE": "Northeast",
    "FL": "Southeast", "GA": "Southeast", "HI": "West", "ID": "West",
    "IL": "Midwest", "IN": "Midwest", "IA": "Midwest", "KS": "Midwest",
    "KY": "Southeast", "LA": "Southeast", "ME": "Northeast", "MD": "Northeast",
    "MA": "Northeast", "MI": "Midwest", "MN": "Midwest", "MS": "Southeast",
    "MO": "Midwest", "MT": "West", "NE": "Midwest", "NV": "West",
    "NH": "Northeast", "NJ": "Northeast", "NM": "West", "NY": "Northeast",
    "NC": "Southeast", "ND": "Midwest", "OH": "Midwest", "OK": "Southeast",
    "OR": "West", "PA": "Northeast", "RI": "Northeast", "SC": "Southeast",
    "SD": "Midwest", "TN": "Southeast", "TX": "Southeast", "UT": "West",
    "VT": "Northeast", "VA": "Southeast", "WA": "West", "WV": "Southeast",
    "WI": "Midwest", "WY": "West", "DC": "Northeast",
}


# ──────────────────────────────────────────────
# Adzuna API Fetcher
# ──────────────────────────────────────────────

def fetch_adzuna_jobs(app_id: str, api_key: str, query: str = "data engineer",
                      max_pages: int = MAX_PAGES) -> list[dict]:
    """Fetch job postings from the Adzuna API with pagination."""
    all_results: list[dict] = []

    for page in range(1, max_pages + 1):
        params = {
            "app_id": app_id,
            "app_key": api_key,
            "results_per_page": RESULTS_PER_PAGE,
            "what": query,
            "where": "United States",
            "sort_by": "date",
            "content-type": "application/json",
        }
        print(f"  Fetching page {page}/{max_pages}...")
        try:
            resp = requests.get(f"{ADZUNA_BASE_URL}/{page}", params=params, timeout=30)
            resp.raise_for_status()
            data = resp.json()
            results = data.get("results", [])
            if not results:
                print(f"  No more results at page {page}. Stopping.")
                break
            all_results.extend(results)
            time.sleep(0.5)  # rate-limit courtesy
        except requests.RequestException as exc:
            print(f"  WARNING: API error on page {page}: {exc}")
            break

    print(f"  Fetched {len(all_results)} total postings from Adzuna.")
    return all_results


# ──────────────────────────────────────────────
# Parsing Helpers
# ──────────────────────────────────────────────

def parse_location(raw: dict) -> dict:
    """Extract city, state, metro from Adzuna location blob."""
    display = raw.get("location", {}).get("display_name", "")
    parts = [p.strip() for p in display.split(",")]
    city = parts[0] if parts else "Unknown"
    state = parts[-1].strip() if len(parts) >= 2 else ""
    # Try to extract state abbreviation
    state_abbr = state.upper().strip()
    region = REGIONS.get(state_abbr, "")
    return {
        "city": city,
        "state_province": state,
        "country": "United States",
        "metro_area": city,  # simplified
        "region": region,
    }


def detect_seniority(title: str, description: str) -> int | None:
    """Infer seniority level from title/description text."""
    combined = (title + " " + (description or "")).lower()
    for keyword, rank in SENIORITY_MAP.items():
        if re.search(rf"\b{re.escape(keyword)}\b", combined):
            return rank
    return 2  # default to Mid if unclear


def extract_skills(description: str) -> list[tuple[str, str]]:
    """Return list of (skill_name, category) found in description."""
    if not description:
        return []
    desc_lower = description.lower()
    found = []
    for keyword, category in SKILL_KEYWORDS.items():
        if keyword in desc_lower:
            found.append((keyword.title() if len(keyword) > 3 else keyword.upper(),
                          category))
    return found


def stable_hash_id(text: str) -> str:
    """Deterministic short hash for deduplication."""
    return hashlib.md5(text.encode()).hexdigest()[:12]


# ──────────────────────────────────────────────
# SQL & CSV Writers
# ──────────────────────────────────────────────

def escape_sql(val: Any) -> str:
    """Escape a value for SQL insertion."""
    if val is None:
        return "NULL"
    if isinstance(val, bool):
        return "TRUE" if val else "FALSE"
    if isinstance(val, (int, float)):
        return str(val)
    s = str(val).replace("'", "''")
    return f"'{s}'"


class SQLWriter:
    """Accumulates INSERT statements and writes them to .sql files."""

    def __init__(self, output_dir: Path):
        self.output_dir = output_dir
        self.output_dir.mkdir(parents=True, exist_ok=True)
        self._files: dict[str, list[str]] = {}

    def add(self, table: str, columns: list[str], values: list[Any]):
        cols = ", ".join(columns)
        vals = ", ".join(escape_sql(v) for v in values)
        stmt = f"INSERT INTO job_market.{table} ({cols}) VALUES ({vals}) ON CONFLICT DO NOTHING;"
        self._files.setdefault(table, []).append(stmt)

    def flush(self):
        for table, stmts in self._files.items():
            path = self.output_dir / f"seed_{table}.sql"
            with open(path, "w", encoding="utf-8") as f:
                f.write(f"-- Seed data for job_market.{table}\n")
                f.write(f"-- Generated: {datetime.now().isoformat()}\n")
                f.write(f"-- Rows: {len(stmts)}\n\n")
                f.write("BEGIN;\n\n")
                for s in stmts:
                    f.write(s + "\n")
                f.write("\nCOMMIT;\n")
            print(f"  Wrote {len(stmts)} rows -> {path}")


class CSVWriter:
    """Writes data to CSV files for ADF bulk ingestion."""

    def __init__(self, output_dir: Path):
        self.output_dir = output_dir
        self.output_dir.mkdir(parents=True, exist_ok=True)
        self._writers: dict[str, tuple] = {}

    def add(self, table: str, columns: list[str], values: list[Any]):
        if table not in self._writers:
            path = self.output_dir / f"{table}.csv"
            fh = open(path, "w", newline="", encoding="utf-8")
            writer = csv.writer(fh)
            writer.writerow(columns)
            self._writers[table] = (fh, writer)
        _, writer = self._writers[table]
        writer.writerow(values)

    def flush(self):
        for table, (fh, _) in self._writers.items():
            fh.close()
            print(f"  Wrote CSV -> {self.output_dir / f'{table}.csv'}")


# ──────────────────────────────────────────────
# Main Pipeline
# ──────────────────────────────────────────────

def process_postings(raw_postings: list[dict], sql_writer: SQLWriter,
                     csv_writer: CSVWriter):
    """Transform raw Adzuna JSON into normalized tables."""

    # Track unique entities to avoid duplicates
    industries: dict[str, int] = {}
    companies: dict[str, int] = {}
    locations: dict[str, int] = {}
    skills: dict[str, int] = {}
    skill_cats: dict[str, int] = {
        "Language": 1, "Framework": 2, "Cloud Platform": 3,
        "Database": 4, "DevOps / CI-CD": 5, "Data Engineering": 6, "Soft Skill": 7,
    }

    industry_counter = 1
    company_counter = 1
    location_counter = 1
    skill_counter = 1

    for i, raw in enumerate(raw_postings, 1):
        # --- Industry ---
        industry_name = raw.get("category", {}).get("label", "Technology")
        if industry_name not in industries:
            industries[industry_name] = industry_counter
            sql_writer.add("industries",
                           ["industry_id", "industry_name"],
                           [industry_counter, industry_name])
            csv_writer.add("industries",
                           ["industry_id", "industry_name"],
                           [industry_counter, industry_name])
            industry_counter += 1

        # --- Company ---
        company_name = raw.get("company", {}).get("display_name", "Unknown")
        if company_name not in companies:
            size = SIZE_CATEGORIES[hash(company_name) % len(SIZE_CATEGORIES)]
            companies[company_name] = company_counter
            sql_writer.add("companies",
                           ["company_id", "company_name", "size_category", "industry_id"],
                           [company_counter, company_name, size, industries[industry_name]])
            csv_writer.add("companies",
                           ["company_id", "company_name", "size_category", "industry_id"],
                           [company_counter, company_name, size, industries[industry_name]])
            company_counter += 1

        # --- Location ---
        loc_data = parse_location(raw)
        loc_key = f"{loc_data['city']}|{loc_data['state_province']}"
        if loc_key not in locations:
            locations[loc_key] = location_counter
            sql_writer.add("locations",
                           ["location_id", "city", "state_province", "country",
                            "metro_area", "region"],
                           [location_counter, loc_data["city"], loc_data["state_province"],
                            loc_data["country"], loc_data["metro_area"], loc_data["region"]])
            csv_writer.add("locations",
                           ["location_id", "city", "state_province", "country",
                            "metro_area", "region"],
                           [location_counter, loc_data["city"], loc_data["state_province"],
                            loc_data["country"], loc_data["metro_area"], loc_data["region"]])
            location_counter += 1

        # --- Skills ---
        description = raw.get("description", "")
        detected = extract_skills(description)
        skill_ids_for_posting = []
        for skill_name, category in detected:
            if skill_name not in skills:
                cat_id = skill_cats.get(category, 7)
                skills[skill_name] = skill_counter
                sql_writer.add("skills",
                               ["skill_id", "skill_name", "category_id"],
                               [skill_counter, skill_name, cat_id])
                csv_writer.add("skills",
                               ["skill_id", "skill_name", "category_id"],
                               [skill_counter, skill_name, cat_id])
                skill_counter += 1
            skill_ids_for_posting.append(skills[skill_name])

        # --- Job Posting ---
        title = raw.get("title", "Data Engineer")
        salary_min = raw.get("salary_min")
        salary_max = raw.get("salary_max")
        seniority_rank = detect_seniority(title, description)
        posted_str = raw.get("created", "")[:10] or "2026-01-01"
        is_remote = "remote" in (title + " " + description).lower()
        external_id = raw.get("id", stable_hash_id(title + company_name + posted_str))

        sql_writer.add("job_postings",
                       ["posting_id", "external_id", "title", "description",
                        "company_id", "location_id", "seniority_id",
                        "salary_min", "salary_max", "is_remote", "posted_date",
                        "raw_json"],
                       [i, str(external_id), title, description[:2000] if description else None,
                        companies[company_name], locations[loc_key], seniority_rank,
                        salary_min, salary_max, is_remote, posted_str,
                        json.dumps(raw)[:4000]])
        csv_writer.add("job_postings",
                       ["posting_id", "external_id", "title",
                        "company_id", "location_id", "seniority_id",
                        "salary_min", "salary_max", "is_remote", "posted_date"],
                       [i, str(external_id), title,
                        companies[company_name], locations[loc_key], seniority_rank,
                        salary_min, salary_max, is_remote, posted_str])

        # --- Posting ↔ Skills junction ---
        for sid in skill_ids_for_posting:
            sql_writer.add("posting_skills",
                           ["posting_id", "skill_id", "is_required"],
                           [i, sid, True])
            csv_writer.add("posting_skills",
                           ["posting_id", "skill_id", "is_required"],
                           [i, sid, True])

    print(f"\n  Processed {len(raw_postings)} postings")
    print(f"    Industries:  {len(industries)}")
    print(f"    Companies:   {len(companies)}")
    print(f"    Locations:   {len(locations)}")
    print(f"    Skills:      {len(skills)}")


def main():
    parser = argparse.ArgumentParser(description="Seed the Job Market source database")
    parser.add_argument("--output-dir", default="../../data/seed",
                        help="Directory for SQL/CSV output files")
    parser.add_argument("--dry-run", action="store_true",
                        help="Generate files only; do not connect to PostgreSQL")
    parser.add_argument("--query", default="data engineer",
                        help="Job search query for Adzuna API")
    parser.add_argument("--max-pages", type=int, default=MAX_PAGES,
                        help="Max API pages to fetch (50 results each)")
    args = parser.parse_args()

    app_id = os.environ.get("ADZUNA_APP_ID")
    api_key = os.environ.get("ADZUNA_API_KEY")
    if not app_id or not api_key:
        print("ERROR: Set ADZUNA_APP_ID and ADZUNA_API_KEY environment variables.")
        sys.exit(1)

    output_path = Path(args.output_dir)
    sql_writer = SQLWriter(output_path / "sql")
    csv_writer = CSVWriter(output_path / "csv")

    print("=== Adzuna Job Market Seed Generator ===\n")
    print(f"  Query:      {args.query}")
    print(f"  Max pages:  {args.max_pages}")
    print(f"  Output:     {output_path.resolve()}\n")

    raw_postings = fetch_adzuna_jobs(app_id, api_key, args.query, args.max_pages)

    if not raw_postings:
        print("No postings retrieved. Exiting.")
        sys.exit(1)

    process_postings(raw_postings, sql_writer, csv_writer)

    sql_writer.flush()
    csv_writer.flush()

    print("\nDone! Seed files written.")
    if args.dry_run:
        print("(Dry-run mode — no database writes.)")


if __name__ == "__main__":
    main()
