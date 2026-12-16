# ClarityCare Telehealth — Marketing Analytics & Experimentation Portfolio

End-to-end marketing data engineering, multi-touch attribution, saturation budget optimization, and A/B/n clinical guardrail analysis for **ClarityCare Telehealth** (US B2C online psychiatry across 15 states; \$195 initial evaluation + \$129/mo subscription).

---

## Business Problem & Quantified Impact

From `2026-01-01` to `2026-09-30` (**\$1,680,000.00** paid spend, **210,000** web sessions, **14,100** CRM bookings, **11,534** completed first visits), ClarityCare doubled monthly ad spend from **\$125K/mo (Q1)** to **\$250K/mo (Q3)**. Ad platforms continued reporting **\$133–\$160 CPA**, while True Paid CAC jumped **+24.5%** (**\$186.10 → \$231.70**).

| Workstream | Key Finding | Quantified Business Impact |
| :--- | :--- | :--- |
| **Measurement & SQL Reconciliation** | 18.0% iOS Safari pixel loss (`881/4,895`), 261 duplicate booking reloads, +22% Meta/TikTok platform inflation, 14.0% May+ Meta mobile UTM leak (`7,005` sessions recovered in SQL) | **\$0.00** spend drift across all marts; server-side CAPI/PostHog + BAA hashing roadmap |
| **Attribution & Budget Optimization** | `tiktok_broad` gets **+216.1%** lift under 1st-Order Markov Chain vs. Last-Touch; `meta_prospecting` is saturated (**\$388.68** Marginal Booking CPA) while Search Non-Brand (**\$175.86**) & Meta Retargeting (**\$134.91**) scale | **+145.2 completed patients/mo (+13.3%)** and **-11.7% Paid CAC** (\$228.39 → \$201.65) at fixed **\$250K/mo** |
| **Q3 A/B/n Pricing & Quiz Lab (`N=45,000`)** | SRM $p = 0.4128$. Variant B (Short Quiz) wins raw booking CVR (12.42%) but collapses on completion (71.63%) & 60d retention (50.90%). Variant A (Upfront Pricing) wins on clinical quality & LTV | **Ship Variant A:** **+1,897 completed visits/yr** & **+\$1,116,108/yr** 90-day revenue (**Reject Variant B:** -\$878,536/yr) |

---

## Data Architecture & SQL DAG

```mermaid
flowchart LR
    subgraph Raw ["Raw Layer (Parquet + DuckDB)"]
        R1["raw_ad_platform_daily_spend (13,104)"]
        R2["raw_web_events (552,748)"]
        R3["raw_patients_crm (14,100)"]
        R4["raw_experiment_assignments (45,000)"]
        R5["raw_touchpoints_log (82,108)"]
    end

    subgraph Staging ["01_staging (Normalized & Deduped)"]
        S1["stg_ad_spend"]
        S2["stg_web_events (UTM Recovery + 60s Dedup)"]
        S3["stg_patients_crm"]
        S4["stg_experiment_assignments"]
        S5["stg_touchpoints"]
    end

    subgraph Inter ["02_intermediate (Window & Pre-Agg Spine)"]
        I1["int_web_funnel_sessions"]
        I2["int_user_attribution"]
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

## Interactive Streamlit Dashboard

### 1. Executive Overview
![Executive Overview](dashboard/screenshots/01_executive_overview.png)

### 2. Funnel & Budget Optimizer (`$250K/mo` SLSQP Simulator)
![Funnel & Budget Optimizer](dashboard/screenshots/02_funnel_budget_optimizer.png)

### 3. Data Health & A/B/n Guardrail Lab
![Data Health & A/B/n Lab](dashboard/screenshots/03_data_health_abn_lab.png)
![A/B/n Guardrail Scorecard](dashboard/screenshots/04_abn_guardrail_scorecard.png)

---

## Repository Structure

```text
claritycare-marketing-analytics/
├── .agent/skills/portfolio-data-qa/SKILL.md   # Reusable data QA & reconciliation skill
├── data_generation/generate_claritycare_data.py
├── sql/
│   ├── 01_staging/                            # UTM normalization, recovery, 60s reload dedup
│   ├── 02_intermediate/                       # Sequential window funnel, attribution, spine
│   ├── 03_marts/                              # Reconciliation, channel KPIs, funnel, A/B/n
│   └── run_pipeline.py
├── tests/
│   ├── test_planted_signals.py                # Verifies all 5 planted business & tracking traps
│   └── test_sql_reconciliation.py             # Cent-level spend, uniqueness, monotonicity checks
├── notebooks/
│   ├── 01_reconciliation_audit.ipynb
│   ├── 02_attribution_and_budget_allocation.ipynb
│   └── 03_abn_experiment_analysis.ipynb
├── dashboard/
│   ├── app.py                                 # 3-tab Streamlit dashboard
│   └── screenshots/                           # Browser-verified dashboard captures
└── docs/executive_memo.md                     # 1-page Head of Growth decision memo
```

---

## Reproducing Locally

```powershell
# 1. Create Python 3.12 environment and install dependencies
uv venv --python 3.12 .venv
uv pip install --python .venv\Scripts\python.exe -r requirements.txt

# 2. Generate seeded raw Parquet + DuckDB tables (seed=42)
.venv\Scripts\python.exe data_generation\generate_claritycare_data.py

# 3. Run modular DuckDB SQL pipeline
.venv\Scripts\python.exe sql\run_pipeline.py

# 4. Run full automated verification suite (12/12 tests)
.venv\Scripts\pytest.exe -v

# 5. Launch interactive Streamlit dashboard
.venv\Scripts\streamlit.exe run dashboard\app.py
```
