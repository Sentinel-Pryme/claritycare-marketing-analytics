# Automated SQL pipeline reconciliation & data-quality tests

suppressWarnings(suppressPackageStartupMessages({
  library(testthat)
  library(DBI)
  library(duckdb)
}))

find_project_root <- function() {
  candidates <- c(".", "..", "../..")
  for (cand in candidates) {
    if (file.exists(file.path(cand, "data", "claritycare.duckdb"))) {
      return(normalizePath(cand))
    }
  }
  stop("Could not locate project root containing data/claritycare.duckdb")
}

PROJECT_ROOT <- find_project_root()
DB_PATH <- file.path(PROJECT_ROOT, "data", "claritycare.duckdb")

connect_ro <- function() {
  expect_true(file.exists(DB_PATH), info = paste("Missing DuckDB database at", DB_PATH))
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = DB_PATH, read_only = TRUE)
  DBI::dbExecute(con, "SET TimeZone = 'UTC'")
  con
}

test_that("all 12 staging, intermediate, and mart models exist", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  expected <- c(
    "stg_ad_spend",
    "stg_web_events",
    "stg_patients_crm",
    "stg_experiment_assignments",
    "stg_touchpoints",
    "int_funnel_sessions",
    "int_attribution_paths",
    "int_daily_channel_bridge",
    "mart_reconciliation",
    "mart_channel_performance",
    "mart_funnel_conversion",
    "mart_experiment_readout"
  )
  existing <- DBI::dbListTables(con)
  missing <- setdiff(expected, existing)
  expect_equal(length(missing), 0L, info = paste("Missing models:", paste(missing, collapse = ", ")))
})

test_that("spend reconciles to the exact cent across all layers", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  raw_spend <- DBI::dbGetQuery(con, "SELECT SUM(spend_usd) AS s FROM raw_ad_platform_daily_spend")$s
  stg_spend <- DBI::dbGetQuery(con, "SELECT SUM(spend_usd) AS s FROM stg_ad_spend")$s
  bridge_spend <- DBI::dbGetQuery(con, "SELECT SUM(spend_usd) AS s FROM int_daily_channel_bridge")$s
  rec_spend <- DBI::dbGetQuery(con, "SELECT SUM(spend_usd) AS s FROM mart_reconciliation")$s
  mart_spend <- DBI::dbGetQuery(con, "SELECT SUM(spend_usd) AS s FROM mart_channel_performance")$s
  
  expect_lte(abs(stg_spend - raw_spend), 0.01)
  expect_lte(abs(bridge_spend - raw_spend), 0.01)
  expect_lte(abs(rec_spend - raw_spend), 0.01)
  expect_lte(abs(mart_spend - raw_spend), 0.01)
})

test_that("CRM bookings and 90-day revenue reconcile exactly", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  raw_crm <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS cnt, SUM(revenue_90d_usd) AS rev FROM raw_patients_crm")
  stg_crm <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS cnt, SUM(revenue_90d_usd) AS rev FROM stg_patients_crm")
  mart_perf <- DBI::dbGetQuery(con, "SELECT SUM(crm_bookings) AS cnt, SUM(revenue_90d_usd) AS rev FROM mart_channel_performance")
  mart_rec <- DBI::dbGetQuery(con, "SELECT SUM(crm_bookings) AS cnt FROM mart_reconciliation")
  
  expect_equal(stg_crm$cnt, raw_crm$cnt)
  expect_equal(mart_perf$cnt, raw_crm$cnt)
  expect_equal(mart_rec$cnt, raw_crm$cnt)
  expect_lte(abs(as.numeric(stg_crm$rev) - as.numeric(raw_crm$rev)), 0.01)
  expect_lte(abs(as.numeric(mart_perf$rev) - as.numeric(raw_crm$rev)), 0.01)
})

test_that("zero duplicate entity keys and attribution weights sum to 1.0", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  checks <- list(
    c("stg_patients_crm", "patient_id"),
    c("stg_patients_crm", "user_pseudo_id"),
    c("stg_experiment_assignments", "user_pseudo_id"),
    c("mart_experiment_readout", "user_pseudo_id"),
    c("int_funnel_sessions", "session_id")
  )
  for (chk in checks) {
    res <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS tot, COUNT(DISTINCT %s) AS dst FROM %s", chk[2], chk[1]))
    expect_equal(res$tot, res$dst, info = paste("Duplicate", chk[2], "in", chk[1]))
  }
  
  exp_rows <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS n FROM mart_experiment_readout")$n
  expect_equal(exp_rows, 45000)
  
  bad_weights <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM (
      SELECT
        user_pseudo_id,
        SUM(w_last_touch) AS s_last,
        SUM(w_first_touch) AS s_first,
        SUM(w_linear) AS s_lin,
        SUM(w_time_decay) AS s_td
      FROM int_attribution_paths
      GROUP BY 1
      HAVING ABS(s_last - 1.0) > 1e-6
          OR ABS(s_first - 1.0) > 1e-6
          OR ABS(s_lin - 1.0) > 1e-6
          OR ABS(s_td - 1.0) > 1e-6
    )
  ")$n
  expect_equal(bad_weights, 0)
})

test_that("funnel steps are strictly monotonically non-increasing", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  violations <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM mart_funnel_conversion
    WHERE NOT (
      sessions >= quiz_starts
      AND quiz_starts >= quiz_step_2s
      AND quiz_step_2s >= pricing_views
      AND pricing_views >= slot_selecteds
      AND slot_selecteds >= booking_confirmeds
    )
  ")$n
  expect_equal(violations, 0)
})

test_that("staging normalizes UTM casing and recovers 100% of May+ Meta mobile UTM leaks", {
  con <- connect_ro()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  uppercase_utms <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM stg_web_events
    WHERE (utm_source_norm IS NOT NULL AND utm_source_norm != LOWER(utm_source_norm))
       OR (utm_medium_norm IS NOT NULL AND utm_medium_norm != LOWER(utm_medium_norm))
  ")$n
  expect_equal(uppercase_utms, 0)
  
  recovered_meta <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM stg_web_events
    WHERE is_may_meta_utm_leak AND utm_recovered_flag AND channel_clean = 'meta_prospecting'
  ")$n
  total_leaked <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n
    FROM stg_web_events
    WHERE is_may_meta_utm_leak
  ")$n
  
  expect_gt(total_leaked, 0)
  expect_equal(recovered_meta, total_leaked)
})

