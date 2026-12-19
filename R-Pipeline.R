# ClarityCare Telehealth (R Edition) — DuckDB SQL Pipeline Runner
# Executes 01_staging -> 02_intermediate -> 03_marts in topological order.

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
})

PIPELINE_MODELS <- list(
  list(name = "stg_ad_spend",               path = "sql/01_staging/stg_ad_spend.sql"),
  list(name = "stg_web_events",             path = "sql/01_staging/stg_web_events.sql"),
  list(name = "stg_patients_crm",           path = "sql/01_staging/stg_patients_crm.sql"),
  list(name = "stg_experiment_assignments", path = "sql/01_staging/stg_experiment_assignments.sql"),
  list(name = "stg_touchpoints",            path = "sql/01_staging/stg_touchpoints.sql"),
  list(name = "int_funnel_sessions",        path = "sql/02_intermediate/int_funnel_sessions.sql"),
  list(name = "int_attribution_paths",      path = "sql/02_intermediate/int_attribution_paths.sql"),
  list(name = "int_daily_channel_bridge",   path = "sql/02_intermediate/int_daily_channel_bridge.sql"),
  list(name = "mart_reconciliation",        path = "sql/03_marts/mart_reconciliation.sql"),
  list(name = "mart_channel_performance",   path = "sql/03_marts/mart_channel_performance.sql"),
  list(name = "mart_funnel_conversion",     path = "sql/03_marts/mart_funnel_conversion.sql"),
  list(name = "mart_experiment_readout",    path = "sql/03_marts/mart_experiment_readout.sql")
)

run_pipeline <- function(db_path = NULL) {
  script_dir <- tryCatch(dirname(normalizePath(sys.frame(1)$ofile)), error = function(e) "sql")
  project_root <- normalizePath(file.path(script_dir, ".."), mustWork = FALSE)
  if (!dir.exists(file.path(project_root, "sql"))) {
    project_root <- getwd()
  }
  if (is.null(db_path)) {
    db_path <- file.path(project_root, "data", "claritycare.duckdb")
  }
  if (!file.exists(db_path)) {
    stop("DuckDB database not found at ", db_path, ". Run generate_claritycare_data.R first.")
  }
  
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = db_path)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbExecute(con, "SET TimeZone = 'UTC'")
  
  message("Running ClarityCare DuckDB SQL pipeline on ", db_path, " ...")
  for (m in PIPELINE_MODELS) {
    sql_path <- file.path(project_root, m$path)
    raw_sql <- paste(readLines(sql_path, warn = FALSE), collapse = "\n")
    clean_sql <- sub(";\\s*$", "", trimws(raw_sql))
    DBI::dbExecute(con, sprintf("CREATE OR REPLACE TABLE %s AS (\n%s\n)", m$name, clean_sql))
    n_rows <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS n FROM %s", m$name))$n
    message(sprintf("  %-28s -> %10s rows", m$name, format(n_rows, big.mark = ",")))
  }
  
  spend_check <- DBI::dbGetQuery(con, "
    SELECT
      (SELECT SUM(spend_usd) FROM raw_ad_platform_daily_spend) AS raw_sp,
      (SELECT SUM(spend_usd) FROM mart_channel_performance) AS mart_sp,
      (SELECT SUM(spend_usd) FROM mart_reconciliation) AS rec_sp
  ")
  message(sprintf(
    "Spend parity check -> raw: $%.2f | mart_channel_performance: $%.2f | mart_reconciliation: $%.2f",
    spend_check$raw_sp, spend_check$mart_sp, spend_check$rec_sp
  ))
}

if (sys.nframe() == 0L) {
  run_pipeline()
}
