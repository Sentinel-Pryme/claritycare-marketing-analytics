# Executive Decision Memo: Reversing ClarityCare's Paid CAC Inflation

**To:** Head of Growth & VP of Finance  
**From:** Senior Analytics Engineering & Marketing Data Science  
**Date:** October 2026 (Covering Jan 1 – Sep 30, 2026)  
**Subject:** Root Causes of +22.8% Paid CAC Increase, \$250K/mo Reallocation Plan (+132.2 Patients/mo), and Q3 A/B/n Ship Decision (+\$1.42M/yr)

---

## 1. Executive Summary
Between Q1 and Q3 2026, ClarityCare doubled monthly paid ad spend from **\$125K/mo (\$375K Q1)** to **\$250K/mo (\$750K Q3)** across 15 US states (**\$1,680,000.00** total 9-month spend; **390,000** web sessions; **895,435** web events; **15,015** CRM bookings; **12,317** completed first visits). While ad platforms continued reporting healthy CPAs (**\$133.36 Q1 → \$158.93 Q3**), **True Paid CAC rose +22.8%** (**\$184.82 Q1 → \$226.93 Q3**) due to two compounding issues:

1. **Diminishing Returns in Paid Social:** `meta_prospecting` (**\$124,216/mo** in Q3) has reached steep saturation (Q3 Average Booking CPA **\$199.56**, Marginal Booking CPA **\$426.52**), whereas `meta_retargeting` (Marginal CPA **\$151.70**) and `google_search_nonbrand` (Marginal CPA **\$180.45**) retain scalable headroom.
2. **Broken Client-Side Attribution & HIPAA Pixel Blindness:** Meta/TikTok ad managers over-report bookings by **+22%** and Google by **+8%**, while **18.0%** of `mobile_ios` Safari CRM bookings (`909 / 5,049`) drop their client-side `booking_confirmed` pixel and **269** reload duplicates fire within 60 seconds. Additionally, **27,676** post-May 1 `meta_prospecting` mobile events lost `utm_source`/`utm_campaign` (100.0% recovered in DuckDB SQL via `/lp/meta-*` landing pages), and **14,070** Google CPC events arrived with mixed-case UTMs.

---

## 2. Recommended Actions & Quantified Impact

### A. Reallocate \$250,000/mo Budget via Hill Saturation Optimization (**+132.2 Completed Patients/mo**, **-10.8% Paid CAC**)
Using 39-week Hill saturation fits ($R^2 \ge 0.90$ on core scalable channels) and constrained `nloptr::slsqp()` optimization at fixed **\$250,000/mo**, shift budget out of saturated prospecting/broad social into retargeting and non-brand search (maintaining a **\$15,000/mo** TikTok floor given its **+275.1%** 1st-Order Markov Chain assist lift):

| Paid Channel | Q3 Baseline / mo | Optimal Plan / mo | Monthly Shift | Completed Patients/mo |
| :--- | ---: | ---: | ---: | ---: |
| `meta_prospecting` | \$124,216 | \$90,095 | **-\$34,121** | 507.0 → 424.6 |
| `google_search_nonbrand` | \$49,545 | \$69,200 | **+\$19,655** | 293.9 → **367.1** |
| `meta_retargeting` | \$21,176 | \$55,059 | **+\$33,882** | 127.4 → **294.2** |
| `google_search_brand` | \$16,558 | \$15,646 | **-\$912** | 104.2 → 101.6 |
| `tiktok_broad` | \$29,744 | \$15,000 | **-\$14,744** | 43.5 → 27.3 |
| `bing_search` | \$8,761 | \$5,000 | **-\$3,761** | 19.6 → 13.0 |
| **Total (\$250K/mo Fixed)** | **\$250,000** | **\$250,000** | **\$0** | **1,095.6 → 1,227.8 (+12.1%)** |

- **Result:** Paid CAC drops from **\$228.19 → \$203.62 (-10.8%)** at the exact same \$250K/mo spend, adding **~1,586 completed patients/year**.

### B. Ship Variant A (Upfront Pricing) & Reject Variant B (Short Quiz) (**+\$1.42M/yr 90-Day Revenue**)
In `exp_2026_q3_pricing_quiz_v1` (`N = 45,000`, SRM Chi-Square $p = 0.8159$, balanced across device and channel), both treatments beat Control on raw booking conversion, **but Variant B fails clinical guardrails**:

| Variant (`N`) | Booking CVR | Visit Completion | 60d Retention | Net Completed / 100 | 90d Rev / User | Holm $p$ (90d Rev) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Control** (15,052) | 11.36% | 84.44% | 62.88% | 9.59 | \$42.75 | — |
| **Variant A: Upfront Pricing** (14,942) | **12.17%** | **85.64%** | **67.76%** | **10.42** (+0.83) | **\$48.32** (+\$5.57) | **0.00082** |
| **Variant B: Short Quiz** (15,006) | 12.41% | 70.52% | 50.57% | 8.75 (-0.84) | \$35.61 (-\$7.14) | 0.00001 |

- **Decision:** **Ship Variant A immediately** (annualized across 255,479 quiz starters/yr: **+2,113 completed visits/yr** and **+\$1,423,225/yr** incremental 90-day revenue). **Reject Variant B**, which would destroy **-\$1,822,395/yr** despite higher top-of-funnel bookings.

### C. Engineering & Tracking Remediation (Next 30 Days)
1. **Server-Side CAPI & PostHog:** Fire `booking_confirmed` and `first_visit_completed` from the CRM backend with deterministic `event_id = sha256(patient_id + event_name)` to eliminate the 18.0% Safari pixel loss and reload duplicates.
2. **HIPAA-Safe Event Hygiene:** Transmit only BAA-covered SHA-256 email/phone hashes; replace condition-revealing URLs (`/lp/meta-anxiety-quiz`) with opaque `lp_id` campaign tokens.
3. **Mobile Pricing UX Redesign:** Mobile paid-social drops **41.09%** at `pricing_view → slot_selected` vs. **19.02%** on Desktop Google Search; pair Variant A's upfront pricing with HSA/insurance eligibility clarity on mobile.
