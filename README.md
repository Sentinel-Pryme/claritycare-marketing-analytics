# ClarityCare Telehealth: Marketing Analytics & Experimentation Portfolio (Via R Studio)

End-to-end marketing data engineering, multi-touch Markov & heuristic attribution, Hill saturation budget optimization, and A/B/n clinical guardrail analysis for **ClarityCare Telehealth** (US B2C online psychiatry across 15 states; \$195 initial evaluation + \$129/mo subscription), built with **R 4.6.1**, **`data.table`**, **DuckDB SQL**, **`testthat`**, **Quarto**, and **`bslib` Shiny**.

---

## Business Problem & Quantified Impact

From `2026-01-01` to `2026-09-30` (**\$1,680,000.00** paid spend, **895,435** web events across **390,000** sessions, **15,015** CRM bookings, **12,317** completed first visits, **\$5,511,489** 90-day revenue), ClarityCare doubled monthly ad spend from **\$125K/mo (Q1)** to **\$250K/mo (Q3)**. Ad platforms continued reporting **\$133–\$159 CPA**, while True Paid CAC jumped **+22.8%** (**\$184.82 → \$226.93**).

| Workstream | Key Finding | Quantified Business Impact |
| :--- | :--- | :--- |
| **Measurement & SQL Reconciliation** | 18.0% iOS Safari pixel loss (`909/5,049`), 269 duplicate booking reloads, +22% Meta/TikTok platform inflation, 27,676 May+ Meta mobile UTM leaks & 14,070 mixed-case Google events recovered in SQL | **\$0.00** spend drift across all marts; server-side CAPI/PostHog + HIPAA-safe hashing roadmap |
| **Attribution & Budget Optimization** | `tiktok_broad` earns **+275.1%** lift under 1st-Order Markov Chain vs. Last-Touch; `meta_prospecting` is saturated (**\$426.52** Marginal Booking CPA) while `meta_retargeting` (**\$151.70**) & `google_search_nonbrand` (**\$180.45**) scale | **+132.2 completed patients/mo (+12.1%)** and **-10.8% Paid CAC** (\$228.19 → \$203.62) at fixed **\$250K/mo** |
| **Q3 A/B/n Pricing & Quiz Lab (`N=45,000`)** | SRM $p = 0.8159$. Variant B (Short Quiz) wins raw booking CVR (12.41%) but collapses on completion (70.52%) & 60d retention (50.57%). Variant A (Upfront Pricing) wins on clinical quality & 90d LTV | **Ship Variant A:** **+2,113 completed visits/yr** & **+\$1,423,225/yr** 90-day revenue (**Reject Variant B:** -\$1,822,395/yr) |

---

## Data Architecture & SQL DAG

```mermaid
flowchart LR
    subgraph Raw ["Raw Layer (Parquet + DuckDB)"]
        R1["raw_ad_platform_daily_spend (13,104)"]
        R2["raw_web_events (895,435)"]
        R3["raw_patients_crm (15,015)"]
        R4["raw_experiment_assignments (45,000)"]
        R5["raw_touchpoints_log (83,727)"]
    end

    subgraph Staging ["01_staging (Normalized & Deduped)"]
        S1["stg_ad_spend"]
        S2["stg_web_events (UTM Recovery + 60s LAG Dedup)"]
        S3["stg_patients_crm"]
        S4["stg_experiment_assignments"]
        S5["stg_touchpoints"]
    end

    subgraph Inter ["02_intermediate (Window & Pre-Agg Spine)"]
        I1["int_funnel_sessions"]
        I2["int_attribution_paths"]
        I3["int_daily_channel_bridge"]
    end

    subgraph Marts ["03_marts (BI & Experiment Ready)"]
        M1["mart_reconciliation"]
        M2["mart_channel_performance"]
        M3["mart_funnel_conversion"]
        M4["mart_experiment_readout"]
    end

    R1 --> S1 --> I3
    R2 --> S2 --> I1 --> I3
    S2 --> S3
    R3 --> S3 --> I3
    R4 --> S4 --> M4
    S2 --> M4
    S3 --> M4
    R5 --> S5 --> I2
    I3 --> M1
    I3 --> M2
    I1 --> M3
```

---

## Repository Structure

```text
claritycare-marketing-analytics-r/
├── .agent/skills/portfolio-data-qa-r/SKILL.md  # Reusable R + data.table + DuckDB QA skill
├── install_packages.R                          # Idempotent CRAN win.binary installer + renv lock
├── data_generation/
│   └── generate_claritycare_data.R             # Seeded (set.seed(42)), vectorized data.table generator (~900K events)
├── sql/
│   ├── 01_staging/                             # UTM normalization, recovery, 60s LAG reload dedup
│   ├── 02_intermediate/                        # Sequential window funnel, attribution, pre-agg spine
│   ├── 03_marts/                               # Reconciliation, channel KPIs, funnel, A/B/n readout
│   └── run_pipeline.R                          # Executes SQL DAG in DuckDB via DBI/duckdb
├── tests/
│   ├── testthat.R                              # Master testthat runner
│   └── testthat/
│       ├── test-planted-signals.R              # Verifies volumes & all 5 planted traps (80 assertions)
│       └── test-sql-reconciliation.R           # Verifies cent-level spend, keys & monotonicity (27 assertions)
├── reports/
│   ├── 01_reconciliation_audit.qmd             # Measurement & pixel/UTM reconciliation audit
│   ├── 02_attribution_and_budget_allocation.qmd # Markov Chain, Hill saturation & $250K/mo SLSQP
│   └── 03_abn_experiment_analysis.qmd          # SRM, Holm-Bonferroni & clinical guardrail reversal
├── dashboard/
│   └── app.R                                   # 3-tab bslib Shiny dashboard & live SLSQP simulator
└── docs/
    └── executive_memo.md                       # 1-page Head of Growth & VP of Finance memo
```

---

## Reproducing Locally (Windows PowerShell)

```powershell
# Ensure R and Quarto are on PATH for the session
$env:PATH = "C:\Program Files\R\R-4.6.1\bin\x64;C:\Program Files\RStudio\resources\app\bin\quarto\bin;" + $env:PATH

# 1. Install CRAN binary packages cleanly
Rscript.exe install_packages.R

# 2. Generate seeded Parquet + DuckDB raw tables (~900K events in ~11s)
Rscript.exe data_generation/generate_claritycare_data.R

# 3. Execute modular zero-fan-out DuckDB SQL DAG
Rscript.exe sql/run_pipeline.R

# 4. Run full automated testthat suite (107/107 assertions)
Rscript.exe tests/testthat.R

# 5. Render Quarto HTML reports
quarto.exe render reports/01_reconciliation_audit.qmd
quarto.exe render reports/02_attribution_and_budget_allocation.qmd
quarto.exe render reports/03_abn_experiment_analysis.qmd

# 6. Launch interactive 3-tab bslib Shiny dashboard
Rscript.exe -e "shiny::runApp('dashboard/app.R', port = 3838)"
```
