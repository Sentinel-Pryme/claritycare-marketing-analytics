# Automated verification tests for volumes & all 5 planted signals in ClarityCare raw data

suppressWarnings(suppressPackageStartupMessages({
  library(testthat)
  library(DBI)
  library(duckdb)
  library(data.table)
}))

find_project_root <- function() {
  candidates <- c(
    ".",
    "..",
    "../.."
  )
  for (cand in candidates) {
    if (file.exists(file.path(cand, "data", "claritycare.duckdb"))) {
      return(normalizePath(cand))
    }
  }
  stop("Could not locate project root containing data/claritycare.duckdb")
}

PROJECT_ROOT <- find_project_root()
DB_PATH <- file.path(PROJECT_ROOT, "data", "claritycare.duckdb")
RAW_DIR <- file.path(PROJECT_ROOT, "data", "raw")

connect_ro <- function() {
  expect_true(file.exists(DB_PATH), info = paste("Missing DuckDB database at", DB_PATH))
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = DB_PATH, read_only = TRUE)
  DBI::dbExecute(con, "SET TimeZone = 'UTC'")
  con
}

test_that("raw tables, parquet files, and volumes match expected bounds", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  expected_tables <- c(
    "raw_ad_platform_daily_spend",
    "raw_web_events",
    "raw_patients_crm",
    "raw_experiment_assignments",
    "raw_touchpoints_log"
  )
  existing <- DBI::dbListTables(con)
  for (tbl in expected_tables) {
    expect_true(tbl %in% existing, info = paste("Missing table:", tbl))
    expect_true(file.exists(file.path(RAW_DIR, paste0(tbl, ".parquet"))), info = paste("Missing parquet:", tbl))
  }
  
  n_events <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS n FROM raw_web_events")$n
  n_sessions <- DBI::dbGetQuery(con, "SELECT COUNT(DISTINCT session_id) AS n FROM raw_web_events")$n
  n_crm <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS n FROM raw_patients_crm")$n
  n_exp <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS n FROM raw_experiment_assignments")$n
  total_spend <- DBI::dbGetQuery(con, "SELECT SUM(spend_usd) AS sp FROM raw_ad_platform_daily_spend")$sp
  
  expect_gte(n_events, 850000)
  expect_lte(n_events, 960000)
  expect_gte(n_sessions, 350000)
  expect_lte(n_sessions, 420000)
  expect_gte(n_crm, 12500)
  expect_lte(n_crm, 15500)
  expect_equal(n_exp, 45000)
  expect_lt(abs(total_spend - 1680000.0), 0.01)
})

test_that("Trap 1: HIPAA Safari pixel loss, platform over-reporting, and Q3 vs Q1 True Paid CAC inflation hold", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  ios_safari <- DBI::dbGetQuery(con, "
    WITH ios_safari_sessions AS (
      SELECT DISTINCT user_pseudo_id
      FROM raw_web_events
      WHERE device_type = 'mobile_ios' AND browser = 'Safari'
    ),
    crm_ios AS (
      SELECT c.user_pseudo_id
      FROM raw_patients_crm c
      JOIN ios_safari_sessions s ON c.user_pseudo_id = s.user_pseudo_id
    ),
    web_booked AS (
      SELECT DISTINCT user_pseudo_id
      FROM raw_web_events
      WHERE event_name = 'booking_confirmed'
    )
    SELECT
      COUNT(*) AS crm_total,
      SUM(CASE WHEN w.user_pseudo_id IS NULL THEN 1 ELSE 0 END) AS missing_pixel
    FROM crm_ios c
    LEFT JOIN web_booked w ON c.user_pseudo_id = w.user_pseudo_id
  ")
  loss_rate <- ios_safari$missing_pixel / ios_safari$crm_total
  expect_gte(loss_rate, 0.15)
  expect_lte(loss_rate, 0.21)
  
  plat_vs_crm <- as.data.table(DBI::dbGetQuery(con, "
    WITH user_ch AS (
      SELECT DISTINCT
        user_pseudo_id,
        CASE
          WHEN LOWER(utm_source) = 'meta' AND (landing_page LIKE '%retargeting%' OR landing_page LIKE '%resume%') THEN 'meta_retargeting'
          WHEN LOWER(utm_source) = 'meta' OR landing_page LIKE '/lp/meta-%' THEN 'meta_prospecting'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' AND landing_page IN ('/', '/lp/brand-psychiatry') THEN 'google_search_brand'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' THEN 'google_search_nonbrand'
          WHEN LOWER(utm_source) = 'tiktok' THEN 'tiktok_broad'
          WHEN LOWER(utm_source) = 'bing' THEN 'bing_search'
          ELSE 'other'
        END AS ch
      FROM raw_web_events
    ),
    crm_by_ch AS (
      SELECT u.ch, COUNT(*) AS crm_bk, SUM(CASE WHEN c.first_visit_status = 'completed' THEN 1 ELSE 0 END) AS crm_comp
      FROM raw_patients_crm c
      JOIN user_ch u ON c.user_pseudo_id = u.user_pseudo_id
      WHERE u.ch IN ('meta_prospecting', 'meta_retargeting', 'tiktok_broad', 'google_search_brand', 'google_search_nonbrand', 'bing_search')
      GROUP BY 1
    ),
    plat_by_ch AS (
      SELECT channel AS ch, SUM(spend_usd) AS spend, SUM(platform_reported_conversions) AS plat_conv
      FROM raw_ad_platform_daily_spend
      GROUP BY 1
    )
    SELECT p.ch, p.spend, p.plat_conv, c.crm_bk, c.crm_comp
    FROM plat_by_ch p
    JOIN crm_by_ch c ON p.ch = c.ch
  "))
  
  mt <- plat_vs_crm[ch %chin% c("meta_prospecting", "meta_retargeting", "tiktok_broad")]
  mt_infl <- sum(mt$plat_conv) / sum(mt$crm_bk) - 1.0
  expect_gte(mt_infl, 0.19)
  expect_lte(mt_infl, 0.25)
  
  gg <- plat_vs_crm[ch %chin% c("google_search_brand", "google_search_nonbrand")]
  g_infl <- sum(gg$plat_conv) / sum(gg$crm_bk) - 1.0
  expect_gte(g_infl, 0.05)
  expect_lte(g_infl, 0.11)
  
  overall_plat_cpa <- sum(plat_vs_crm$spend) / sum(plat_vs_crm$plat_conv)
  expect_gte(overall_plat_cpa, 142.0)
  expect_lte(overall_plat_cpa, 165.0)
  
  q_cac <- as.data.table(DBI::dbGetQuery(con, "
    WITH user_ch AS (
      SELECT DISTINCT
        user_pseudo_id,
        CASE
          WHEN LOWER(utm_source) = 'meta' AND (landing_page LIKE '%retargeting%' OR landing_page LIKE '%resume%') THEN 'meta_retargeting'
          WHEN LOWER(utm_source) = 'meta' OR landing_page LIKE '/lp/meta-%' THEN 'meta_prospecting'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' AND landing_page IN ('/', '/lp/brand-psychiatry') THEN 'google_search_brand'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' THEN 'google_search_nonbrand'
          WHEN LOWER(utm_source) = 'tiktok' THEN 'tiktok_broad'
          WHEN LOWER(utm_source) = 'bing' THEN 'bing_search'
          ELSE 'other'
        END AS ch
      FROM raw_web_events
    ),
    q_spend AS (
      SELECT EXTRACT(QUARTER FROM date) AS q, SUM(spend_usd) AS spend
      FROM raw_ad_platform_daily_spend
      GROUP BY 1
    ),
    q_comp AS (
      SELECT EXTRACT(QUARTER FROM CAST(c.created_at AS TIMESTAMP)) AS q, COUNT(*) AS completed_paid
      FROM raw_patients_crm c
      JOIN user_ch u ON c.user_pseudo_id = u.user_pseudo_id
      WHERE c.first_visit_status = 'completed'
        AND u.ch IN ('meta_prospecting', 'meta_retargeting', 'tiktok_broad', 'google_search_brand', 'google_search_nonbrand', 'bing_search')
      GROUP BY 1
    )
    SELECT s.q, s.spend / c.completed_paid AS paid_cac
    FROM q_spend s
    JOIN q_comp c ON s.q = c.q
    ORDER BY s.q
  "))
  cac_lift <- q_cac[q == 3, paid_cac] / q_cac[q == 1, paid_cac] - 1.0
  expect_gte(cac_lift, 0.22)
  expect_lte(cac_lift, 0.26)
})

test_that("Trap 2: Broken UTM casing, May+ Meta mobile UTM leak, and Safari duplicate reloads hold", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  g_stats <- DBI::dbGetQuery(con, "
    SELECT
      COUNT(*) AS total_g,
      SUM(CASE WHEN utm_source IN ('Google', 'GOOGLE') AND utm_medium = 'CPC' THEN 1 ELSE 0 END) AS mixed_g
    FROM raw_web_events
    WHERE LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc'
  ")
  g_mixed_rate <- g_stats$mixed_g / g_stats$total_g
  expect_gte(g_mixed_rate, 0.065)
  expect_lte(g_mixed_rate, 0.095)
  
  meta_leak <- as.data.table(DBI::dbGetQuery(con, "
    SELECT
      CASE WHEN CAST(event_timestamp AS TIMESTAMP) >= TIMESTAMP '2026-05-01 00:00:00' THEN 'post' ELSE 'pre' END AS period,
      COUNT(*) AS total_ev,
      SUM(CASE WHEN utm_source IS NULL AND utm_campaign IS NULL THEN 1 ELSE 0 END) AS null_ev
    FROM raw_web_events
    WHERE landing_page IN ('/lp/meta-anxiety-quiz', '/lp/meta-adhd-care')
      AND device_type IN ('mobile_ios', 'mobile_android')
    GROUP BY 1
  "))
  pre_rate <- meta_leak[period == "pre", null_ev / total_ev]
  post_rate <- meta_leak[period == "post", null_ev / total_ev]
  expect_equal(pre_rate, 0.0)
  expect_gte(post_rate, 0.11)
  expect_lte(post_rate, 0.17)
  
  dup_stats <- DBI::dbGetQuery(con, "
    WITH ordered_bk AS (
      SELECT
        user_pseudo_id,
        CAST(event_timestamp AS TIMESTAMP) AS event_ts,
        LAG(CAST(event_timestamp AS TIMESTAMP)) OVER (PARTITION BY user_pseudo_id ORDER BY event_timestamp) AS prev_ts
      FROM raw_web_events
      WHERE event_name = 'booking_confirmed'
        AND device_type = 'mobile_ios'
        AND browser = 'Safari'
    )
    SELECT
      COUNT(DISTINCT user_pseudo_id) AS unique_bk,
      SUM(CASE WHEN prev_ts IS NOT NULL AND EPOCH(event_ts) - EPOCH(prev_ts) <= 30 THEN 1 ELSE 0 END) AS dup_events
    FROM ordered_bk
  ")
  dup_rate <- dup_stats$dup_events / dup_stats$unique_bk
  expect_gte(dup_rate, 0.045)
  expect_lte(dup_rate, 0.085)
})

test_that("Trap 3: Hill saturation curves show Meta Prospecting saturation vs Search/Retargeting headroom", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  weekly <- as.data.table(DBI::dbGetQuery(con, "
    WITH user_ch AS (
      SELECT DISTINCT
        user_pseudo_id,
        CASE
          WHEN LOWER(utm_source) = 'meta' AND (landing_page LIKE '%retargeting%' OR landing_page LIKE '%resume%') THEN 'meta_retargeting'
          WHEN LOWER(utm_source) = 'meta' OR landing_page LIKE '/lp/meta-%' THEN 'meta_prospecting'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' AND landing_page IN ('/', '/lp/brand-psychiatry') THEN 'google_search_brand'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' THEN 'google_search_nonbrand'
          WHEN LOWER(utm_source) = 'tiktok' THEN 'tiktok_broad'
          WHEN LOWER(utm_source) = 'bing' THEN 'bing_search'
          ELSE 'other'
        END AS ch
      FROM raw_web_events
    ),
    wk_spend AS (
      SELECT
        DATE_TRUNC('week', date) AS wk,
        channel AS ch,
        SUM(spend_usd) AS spend
      FROM raw_ad_platform_daily_spend
      GROUP BY 1, 2
      HAVING COUNT(DISTINCT date) = 7
    ),
    wk_bk AS (
      SELECT
        DATE_TRUNC('week', CAST(c.created_at AS TIMESTAMP)) AS wk,
        u.ch,
        COUNT(*) AS bookings
      FROM raw_patients_crm c
      JOIN user_ch u ON c.user_pseudo_id = u.user_pseudo_id
      WHERE u.ch IN ('meta_prospecting', 'google_search_nonbrand', 'meta_retargeting')
      GROUP BY 1, 2
    )
    SELECT s.wk, s.ch, s.spend, COALESCE(b.bookings, 0) AS bookings
    FROM wk_spend s
    LEFT JOIN wk_bk b ON s.wk = b.wk AND s.ch = b.ch
    WHERE s.ch IN ('meta_prospecting', 'google_search_nonbrand', 'meta_retargeting')
    ORDER BY s.ch, s.wk
  "))
  
  hill <- function(s, vmax, k, alpha) vmax * (s^alpha) / (k^alpha + s^alpha)
  marginal_cpa <- function(s, vmax, k, alpha) {
    num <- (k^alpha + s^alpha)^2
    den <- vmax * alpha * (k^alpha) * (s^(alpha - 1.0))
    num / den
  }
  
  for (target_ch in c("meta_prospecting", "google_search_nonbrand", "meta_retargeting")) {
    sub <- weekly[ch == target_ch]
    s_arr <- sub$spend
    y_arr <- sub$bookings
    fit <- optim(
      par = c(max(y_arr) * 1.8, median(s_arr), 1.15),
      fn = function(p) sum((y_arr - hill(s_arr, p[1], p[2], p[3]))^2),
      method = "L-BFGS-B",
      lower = c(10.0, 500.0, 0.5),
      upper = c(2000.0, 200000.0, 3.0),
      control = list(parscale = c(100, 10000, 1), maxit = 2000)
    )
    p <- fit$par
    q3_s <- median(tail(s_arr, 13))
    q3_avg_cpa <- q3_s / hill(q3_s, p[1], p[2], p[3])
    q3_mcpa <- marginal_cpa(q3_s, p[1], p[2], p[3])
    
    if (target_ch == "meta_prospecting") {
      expect_gte(q3_avg_cpa, 170.0)
      expect_lte(q3_avg_cpa, 205.0)
      expect_gt(q3_mcpa, 330.0)
    } else {
      expect_lt(q3_mcpa, 180.0)
    }
  }
})

test_that("Trap 4: Mobile paid-social pricing drop-off far exceeds desktop Google Search", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  funnel <- as.data.table(DBI::dbGetQuery(con, "
    WITH sess_flags AS (
      SELECT
        session_id,
        device_type,
        CASE
          WHEN LOWER(utm_source) = 'meta' AND (landing_page LIKE '%retargeting%' OR landing_page LIKE '%resume%') THEN 'meta_retargeting'
          WHEN LOWER(utm_source) = 'meta' OR landing_page LIKE '/lp/meta-%' THEN 'meta_prospecting'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' AND landing_page IN ('/', '/lp/brand-psychiatry') THEN 'google_search_brand'
          WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' THEN 'google_search_nonbrand'
          WHEN LOWER(utm_source) = 'tiktok' THEN 'tiktok_broad'
          ELSE 'other'
        END AS ch,
        MAX(CASE WHEN event_name = 'pricing_view' THEN 1 ELSE 0 END) AS has_pricing,
        MAX(CASE WHEN event_name = 'slot_selected' THEN 1 ELSE 0 END) AS has_slot
      FROM raw_web_events
      GROUP BY 1, 2, 3
    )
    SELECT
      CASE
        WHEN device_type IN ('mobile_ios', 'mobile_android') AND ch IN ('meta_prospecting', 'tiktok_broad') THEN 'mobile_paid_social'
        WHEN device_type = 'desktop' AND ch IN ('google_search_brand', 'google_search_nonbrand') THEN 'desktop_google_search'
        ELSE 'other'
      END AS seg,
      SUM(has_pricing) AS n_pricing,
      SUM(has_slot) AS n_slot
    FROM sess_flags
    GROUP BY 1
  "))
  
  mp_drop <- 1.0 - funnel[seg == "mobile_paid_social", n_slot / n_pricing]
  dg_drop <- 1.0 - funnel[seg == "desktop_google_search", n_slot / n_pricing]
  expect_gte(mp_drop, 0.38)
  expect_lte(mp_drop, 0.44)
  expect_gte(dg_drop, 0.16)
  expect_lte(dg_drop, 0.22)
})

test_that("Trap 5: A/B/n experiment passes SRM & Holm-Bonferroni while exposing Variant B guardrail reversal", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  ab <- as.data.table(DBI::dbGetQuery(con, "
    SELECT
      e.variant,
      COUNT(*) AS exposed_users,
      SUM(CASE WHEN c.patient_id IS NOT NULL THEN 1 ELSE 0 END) AS bookings,
      SUM(CASE WHEN c.first_visit_status = 'completed' THEN 1 ELSE 0 END) AS completed_visits,
      SUM(COALESCE(c.retained_60d_flag, 0)) AS retained_60d,
      SUM(COALESCE(c.revenue_90d_usd, 0.0)) AS total_rev_90d
    FROM raw_experiment_assignments e
    LEFT JOIN raw_patients_crm c ON e.user_pseudo_id = c.user_pseudo_id
    GROUP BY 1
    ORDER BY 1
  "))
  setkey(ab, variant)
  
  srm_p <- chisq.test(ab$exposed_users, p = rep(1 / 3, 3))$p.value
  expect_gt(srm_p, 0.10)
  
  p_vals <- vapply(c("variant_a_upfront_pricing", "variant_b_short_quiz"), function(v) {
    prop.test(
      x = c(ab[v, bookings], ab["control", bookings]),
      n = c(ab[v, exposed_users], ab["control", exposed_users]),
      correct = FALSE
    )$p.value
  }, numeric(1))
  p_adj <- p.adjust(p_vals, method = "holm")
  expect_true(all(p_adj < 0.05))
  
  ab[, `:=`(
    booking_cvr = bookings / exposed_users,
    completion_rate = completed_visits / bookings,
    retention_60d_rate = retained_60d / completed_visits,
    net_completed_per_user = completed_visits / exposed_users,
    rev_90d_per_user = total_rev_90d / exposed_users
  )]
  
  expect_gte(ab["control", booking_cvr], 0.102)
  expect_lte(ab["control", booking_cvr], 0.118)
  expect_gte(ab["variant_a_upfront_pricing", booking_cvr], 0.113)
  expect_lte(ab["variant_a_upfront_pricing", booking_cvr], 0.129)
  expect_gte(ab["variant_b_short_quiz", booking_cvr], 0.118)
  expect_lte(ab["variant_b_short_quiz", booking_cvr], 0.134)
  
  expect_gte(ab["control", completion_rate], 0.79)
  expect_lte(ab["control", completion_rate], 0.85)
  expect_gte(ab["variant_a_upfront_pricing", completion_rate], 0.82)
  expect_lte(ab["variant_a_upfront_pricing", completion_rate], 0.88)
  expect_gte(ab["variant_b_short_quiz", completion_rate], 0.67)
  expect_lte(ab["variant_b_short_quiz", completion_rate], 0.74)
  
  expect_gte(ab["control", retention_60d_rate], 0.60)
  expect_lte(ab["control", retention_60d_rate], 0.68)
  expect_gte(ab["variant_a_upfront_pricing", retention_60d_rate], 0.64)
  expect_lte(ab["variant_a_upfront_pricing", retention_60d_rate], 0.72)
  expect_gte(ab["variant_b_short_quiz", retention_60d_rate], 0.47)
  expect_lte(ab["variant_b_short_quiz", retention_60d_rate], 0.55)
  
  expect_gt(ab["variant_a_upfront_pricing", net_completed_per_user], ab["control", net_completed_per_user])
  expect_gt(ab["control", net_completed_per_user], ab["variant_b_short_quiz", net_completed_per_user])
  
  expect_gt(ab["variant_a_upfront_pricing", rev_90d_per_user], ab["control", rev_90d_per_user])
  expect_gt(ab["control", rev_90d_per_user], ab["variant_b_short_quiz", rev_90d_per_user])
})

test_that("Realism and structural invariants hold across raw tables", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  cols <- DBI::dbGetQuery(con, "DESCRIBE raw_web_events")$column_name
  expect_equal(cols, c(
    "event_id", "user_pseudo_id", "session_id", "event_timestamp", "event_name",
    "device_type", "browser", "us_state", "utm_source", "utm_medium", "utm_campaign", "landing_page"
  ))
  
  n_overnight <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM raw_web_events
    WHERE EXTRACT(HOUR FROM CAST(event_timestamp AS TIMESTAMP)) BETWEEN 0 AND 6
  ")$n
  expect_gt(n_overnight, 5000)
  
  brand_vs_nb <- DBI::dbGetQuery(con, "
    WITH ch_s AS (
      SELECT channel, SUM(spend_usd) AS sp
      FROM raw_ad_platform_daily_spend
      WHERE channel IN ('google_search_brand', 'google_search_nonbrand')
      GROUP BY 1
    ),
    u_ch AS (
      SELECT user_pseudo_id,
        ARG_MIN(
          CASE
            WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' AND landing_page IN ('/', '/lp/brand-psychiatry') THEN 'google_search_brand'
            WHEN LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc' THEN 'google_search_nonbrand'
          END,
          event_timestamp
        ) AS ch
      FROM raw_web_events
      WHERE LOWER(utm_source) = 'google' AND LOWER(utm_medium) = 'cpc'
      GROUP BY 1
    ),
    ch_b AS (
      SELECT u.ch, COUNT(*) AS bk
      FROM raw_patients_crm c
      JOIN u_ch u ON c.user_pseudo_id = u.user_pseudo_id
      GROUP BY 1
    )
    SELECT
      MAX(CASE WHEN s.channel = 'google_search_brand' THEN s.sp / b.bk END) AS brand_cpa,
      MAX(CASE WHEN s.channel = 'google_search_nonbrand' THEN s.sp / b.bk END) AS nb_cpa
    FROM ch_s s JOIN ch_b b ON s.channel = b.ch
  ")
  expect_lt(brand_vs_nb$brand_cpa, brand_vs_nb$nb_cpa)
  
  paradox_rows <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM raw_patients_crm
    WHERE plan_type = 'initial_eval_only' AND retained_60d_flag = 1
  ")$n
  expect_equal(paradox_rows, 0)
  
  bcac <- DBI::dbGetQuery(con, "
    WITH qs AS (
      SELECT EXTRACT(QUARTER FROM date) AS q, SUM(spend_usd) AS sp
      FROM raw_ad_platform_daily_spend GROUP BY 1
    ),
    qc AS (
      SELECT EXTRACT(QUARTER FROM CAST(created_at AS TIMESTAMP)) AS q,
             SUM(CASE WHEN first_visit_status = 'completed' THEN 1 ELSE 0 END) AS comp
      FROM raw_patients_crm GROUP BY 1
    )
    SELECT
      MAX(CASE WHEN qs.q = 1 THEN qs.sp / qc.comp END) AS q1_bcac,
      MAX(CASE WHEN qs.q = 3 THEN qs.sp / qc.comp END) AS q3_bcac
    FROM qs JOIN qc ON qs.q = qc.q
  ")
  expect_gt(bcac$q3_bcac, bcac$q1_bcac)
})

