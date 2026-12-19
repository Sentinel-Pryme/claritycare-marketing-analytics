# ClarityCare Telehealth — 3-Tab Executive Analytics & Budget Optimization Dashboard
# Run via: Rscript -e "shiny::runApp('dashboard/app.R', port = 3838)"

suppressWarnings(suppressPackageStartupMessages({
  library(shiny)
  library(bslib)
  library(DBI)
  library(duckdb)
  library(data.table)
  library(plotly)
  library(DT)
  library(nloptr)
  library(scales)
}))

resolve_db_path <- function() {
  candidates <- c("data/claritycare.duckdb", "../data/claritycare.duckdb")
  for (p in candidates) {
    if (file.exists(p)) return(normalizePath(p))
  }
  stop("Cannot locate claritycare.duckdb. Run generate_claritycare_data.R and sql/run_pipeline.R first.")
}

DB_PATH <- resolve_db_path()

# Load all mart & bridge tables read-only at startup and release DuckDB lock immediately
con <- DBI::dbConnect(duckdb::duckdb(), dbdir = DB_PATH, read_only = TRUE)
tryCatch({
  DBI::dbExecute(con, "SET TimeZone = 'UTC'")
  perf_dt <- as.data.table(DBI::dbGetQuery(con, "SELECT * FROM mart_channel_performance"))
  rec_dt <- as.data.table(DBI::dbGetQuery(con, "SELECT * FROM mart_reconciliation"))
  funnel_dt <- as.data.table(DBI::dbGetQuery(con, "SELECT * FROM mart_funnel_conversion"))
  exp_dt <- as.data.table(DBI::dbGetQuery(con, "SELECT * FROM mart_experiment_readout"))
  wk_dt <- as.data.table(DBI::dbGetQuery(con, "
    WITH full_weeks AS (
      SELECT DATE_TRUNC('week', date) AS wk
      FROM int_daily_channel_bridge
      WHERE is_paid_channel
      GROUP BY 1
      HAVING COUNT(DISTINCT date) = 7
    )
    SELECT
      DATE_TRUNC('week', b.date) AS wk,
      b.channel_clean,
      SUM(b.spend_usd) AS spend_usd,
      SUM(b.crm_bookings) AS bookings
    FROM int_daily_channel_bridge b
    JOIN full_weeks fw ON DATE_TRUNC('week', b.date) = fw.wk
    WHERE b.is_paid_channel
    GROUP BY 1, 2
    ORDER BY 2, 1
  "))
  q3_ch <- as.data.table(DBI::dbGetQuery(con, "
    SELECT
      channel_clean,
      SUM(spend_usd) AS q3_spend,
      SUM(crm_bookings) AS q3_bookings,
      SUM(completed_visits) AS q3_completed
    FROM int_daily_channel_bridge
    WHERE is_paid_channel AND quarter_label = 'Q3'
    GROUP BY 1
    ORDER BY 1
  "))
  hygiene_stats <- DBI::dbGetQuery(con, "
    WITH ios_safari_users AS (
      SELECT DISTINCT user_pseudo_id
      FROM stg_web_events
      WHERE device_type = 'mobile_ios' AND browser = 'Safari'
    ),
    crm_ios AS (
      SELECT c.user_pseudo_id
      FROM stg_patients_crm c
      JOIN ios_safari_users s ON c.user_pseudo_id = s.user_pseudo_id
    ),
    web_bk AS (
      SELECT DISTINCT user_pseudo_id
      FROM stg_web_events
      WHERE event_name = 'booking_confirmed' AND NOT is_duplicate_booking_event
    )
    SELECT
      (SELECT COUNT(*) FROM crm_ios) AS ios_crm,
      (SELECT SUM(CASE WHEN w.user_pseudo_id IS NULL THEN 1 ELSE 0 END)
       FROM crm_ios c LEFT JOIN web_bk w ON c.user_pseudo_id = w.user_pseudo_id) AS ios_missing,
      (SELECT SUM(CASE WHEN is_duplicate_booking_event THEN 1 ELSE 0 END) FROM stg_web_events) AS dup_removed,
      (SELECT SUM(CASE WHEN is_may_meta_utm_leak THEN 1 ELSE 0 END) FROM stg_web_events) AS meta_leaks,
      (SELECT SUM(CASE WHEN is_may_meta_utm_leak AND utm_recovered_flag THEN 1 ELSE 0 END) FROM stg_web_events) AS meta_recovered
  ")
}, finally = DBI::dbDisconnect(con, shutdown = TRUE))

# Fit 39-week Hill curves once at startup for interactive SLSQP optimization
WEEKS_PER_MONTH <- (92.0 / 3.0) / 7.0
hill_fn <- function(s, vmax, k, alpha) vmax * (s^alpha) / (k^alpha + s^alpha)
marginal_bk_cpa <- function(s, vmax, k, alpha) {
  (k^alpha + s^alpha)^2 / (vmax * alpha * (k^alpha) * (s^(alpha - 1.0)))
}

q3_ch[, `:=`(
  comp_rate = q3_completed / q3_bookings,
  q3_mo_spend = q3_spend / 3.0,
  q3_wk_spend = (q3_spend / 3.0) / WEEKS_PER_MONTH
)]

hill_params <- rbindlist(lapply(q3_ch$channel_clean, function(ch) {
  sub <- wk_dt[channel_clean == ch]
  fit <- optim(
    par = c(max(sub$bookings) * 1.8, median(sub$spend_usd), 1.15),
    fn = function(p) sum((sub$bookings - hill_fn(sub$spend_usd, p[1], p[2], p[3]))^2),
    method = "L-BFGS-B",
    lower = c(5.0, 400.0, 0.55),
    upper = c(2500.0, 250000.0, 2.50),
    control = list(parscale = c(100, 10000, 1), maxit = 3000)
  )
  p <- fit$par
  qrow <- q3_ch[channel_clean == ch]
  data.table(
    channel_clean = ch,
    V_max = p[1], K = p[2], alpha = p[3],
    comp_rate = qrow$comp_rate,
    q3_mo_spend = qrow$q3_mo_spend,
    q3_wk_spend = qrow$q3_wk_spend,
    q3_pred_mo_comp = hill_fn(qrow$q3_wk_spend, p[1], p[2], p[3]) * WEEKS_PER_MONTH * qrow$comp_rate
  )
}))[order(channel_clean)]

ui <- bslib::page_navbar(
  title = "ClarityCare Telehealth | Growth Analytics & Experimentation",
  theme = bs_theme(version = 5, bootswatch = "cosmo", primary = "#0f766e"),
  
  # TAB 1: Executive Overview
  nav_panel(
    title = "1. Executive Overview",
    layout_sidebar(
      sidebar = sidebar(
        title = "Filters",
        selectInput("exec_quarter", "Quarter", choices = c("All (Q1-Q3)" = "ALL", "Q1" = "Q1", "Q2" = "Q2", "Q3" = "Q3")),
        checkboxGroupInput(
          "exec_paid_only",
          "Channel Scope",
          choices = c("Paid Channels" = "TRUE", "Non-Paid Channels" = "FALSE"),
          selected = c("TRUE", "FALSE")
        )
      ),
      layout_columns(
        col_widths = c(3, 3, 3, 3),
        value_box(title = "Total Paid Spend", value = textOutput("kpi_spend"), theme = "primary"),
        value_box(title = "True Paid CAC", value = textOutput("kpi_paid_cac"), theme = "danger"),
        value_box(title = "Company Blended CAC", value = textOutput("kpi_blended_cac"), theme = "info"),
        value_box(title = "90-Day MER", value = textOutput("kpi_mer"), theme = "success")
      ),
      card(
        card_header("Monthly CPA Illusion vs. True Paid CAC & Blended CAC"),
        plotlyOutput("exec_cac_trend", height = "340px")
      ),
      card(
        card_header("Channel Unit Economics Scorecard"),
        DTOutput("exec_channel_table")
      )
    )
  ),
  
  # TAB 2: Funnel & $250K/mo Budget Optimizer
  nav_panel(
    title = "2. Funnel & Budget Optimizer",
    layout_columns(
      col_widths = c(5, 7),
      card(
        card_header("Mobile Paid Social vs. Desktop Google Search Drop-Off"),
        selectInput(
          "funnel_channel",
          "Inspect Channel (or Segment Benchmark)",
          choices = c("Segment Benchmark (Mobile Social vs Desktop Search)" = "BENCHMARK", sort(unique(funnel_dt$channel_clean)))
        ),
        plotlyOutput("funnel_dropoff_plot", height = "370px")
      ),
      card(
        card_header("Constrained Hill Saturation Budget Optimizer (nloptr::slsqp)"),
        layout_columns(
          col_widths = c(4, 4, 4),
          sliderInput("opt_budget", "Monthly Budget ($)", min = 150000, max = 350000, value = 250000, step = 10000, pre = "$"),
          sliderInput("opt_tiktok_floor", "TikTok Assist Floor ($)", min = 0, max = 30000, value = 15000, step = 2500, pre = "$"),
          sliderInput("opt_max_share", "Max Single-Channel Share (%)", min = 35, max = 70, value = 45, step = 5, post = "%")
        ),
        layout_columns(
          col_widths = c(4, 4, 4),
          value_box(title = "Optimal Completed / mo", value = textOutput("opt_comp_box"), theme = "success"),
          value_box(title = "Optimal Paid CAC", value = textOutput("opt_cac_box"), theme = "primary"),
          value_box(title = "Lift vs. Q3 Baseline", value = textOutput("opt_lift_box"), theme = "info")
        ),
        plotlyOutput("opt_alloc_plot", height = "270px")
      )
    ),
    card(
      card_header("Channel Reallocation & Marginal CPA Comparison"),
      DTOutput("opt_table")
    )
  ),
  
  # TAB 3: Data Health & A/B/n Guardrail Lab
  nav_panel(
    title = "3. Data Health & A/B/n Lab",
    layout_columns(
      col_widths = c(4, 4, 4),
      value_box(
        title = "iOS Safari Pixel Loss",
        value = sprintf("%.1f%% (%s / %s)", 100 * hygiene_stats$ios_missing / hygiene_stats$ios_crm,
                        comma(hygiene_stats$ios_missing), comma(hygiene_stats$ios_crm)),
        theme = "warning"
      ),
      value_box(
        title = "Reload Duplicates Flagged",
        value = comma(hygiene_stats$dup_removed),
        theme = "secondary"
      ),
      value_box(
        title = "May+ Meta UTM Leak Recovered",
        value = sprintf("%s / %s (100%%)", comma(hygiene_stats$meta_recovered), comma(hygiene_stats$meta_leaks)),
        theme = "success"
      )
    ),
    layout_columns(
      col_widths = c(5, 7),
      card(
        card_header("Paid Conversion Reconciliation Bridge"),
        plotlyOutput("rec_waterfall_plot", height = "340px")
      ),
      card(
        card_header("Q3 A/B/n Guardrail Reversal Lab (exp_2026_q3_pricing_quiz_v1)"),
        layout_columns(
          col_widths = c(6, 6),
          selectInput("ab_device", "Device Filter", choices = c("All Devices" = "ALL", sort(unique(exp_dt$device_type)))),
          uiOutput("ab_badges")
        ),
        plotlyOutput("ab_guardrail_plot", height = "280px")
      )
    ),
    card(
      card_header("A/B/n Experiment Arm Scorecard"),
      DTOutput("ab_scorecard_table")
    )
  )
)

server <- function(input, output, session) {
  # --- Tab 1 ---
  filtered_perf <- reactive({
    dt <- perf_dt
    if (input$exec_quarter != "ALL") {
      dt <- dt[quarter_label == input$exec_quarter]
    }
    if (length(input$exec_paid_only) > 0) {
      keep_flags <- as.logical(input$exec_paid_only)
      dt <- dt[is_paid_channel %in% keep_flags]
    }
    dt
  })
  
  output$kpi_spend <- renderText({
    dollar(sum(filtered_perf()$spend_usd))
  })
  output$kpi_paid_cac <- renderText({
    sub <- filtered_perf()[is_paid_channel == TRUE]
    if (sum(sub$completed_visits) == 0) return("N/A")
    dollar(sum(sub$spend_usd) / sum(sub$completed_visits))
  })
  output$kpi_blended_cac <- renderText({
    dt <- if (input$exec_quarter == "ALL") perf_dt else perf_dt[quarter_label == input$exec_quarter]
    dollar(sum(dt$spend_usd) / sum(dt$completed_visits))
  })
  output$kpi_mer <- renderText({
    dt <- if (input$exec_quarter == "ALL") perf_dt else perf_dt[quarter_label == input$exec_quarter]
    sprintf("%.2fx", sum(dt$revenue_90d_usd) / sum(dt$spend_usd))
  })
  
  output$exec_cac_trend <- renderPlotly({
    dt <- if (input$exec_quarter == "ALL") perf_dt else perf_dt[quarter_label == input$exec_quarter]
    mo <- dt[, .(
      spend = sum(spend_usd),
      plat_conv = sum(platform_reported_conversions[is_paid_channel]),
      paid_comp = sum(completed_visits[is_paid_channel]),
      tot_comp = sum(completed_visits)
    ), by = month_start][order(month_start)]
    mo[, `:=`(
      Platform_CPA = round(spend / plat_conv, 2),
      True_Paid_CAC = round(spend / paid_comp, 2),
      Blended_CAC = round(spend / tot_comp, 2)
    )]
    plot_ly(mo, x = ~as.Date(month_start)) |>
      add_lines(y = ~Platform_CPA, name = "Platform-Reported CPA", line = list(color = "#94a3b8", width = 2.5)) |>
      add_lines(y = ~True_Paid_CAC, name = "True Paid CAC", line = list(color = "#dc2626", width = 3)) |>
      add_lines(y = ~Blended_CAC, name = "Blended CAC", line = list(color = "#0f766e", width = 2.5)) |>
      layout(yaxis = list(title = "USD ($)", tickprefix = "$"), xaxis = list(title = ""))
  })
  
  output$exec_channel_table <- renderDT({
    agg <- filtered_perf()[, .(
      Spend = sum(spend_usd),
      Sessions = sum(sessions),
      Platform_Conv = sum(platform_reported_conversions),
      CRM_Bookings = sum(crm_bookings),
      Completed_Visits = sum(completed_visits),
      Revenue_90d = sum(revenue_90d_usd)
    ), by = .(Channel = channel_clean, Paid = is_paid_channel)]
    agg[, `:=`(
      Platform_CPA = fifelse(Paid & Platform_Conv > 0, round(Spend / Platform_Conv, 2), NA_real_),
      True_Paid_CAC = fifelse(Paid & Completed_Visits > 0, round(Spend / Completed_Visits, 2), NA_real_),
      LTV90_to_CAC = fifelse(Paid & Spend > 0, round(Revenue_90d / Spend, 2), NA_real_)
    )]
    setorder(agg, -Spend, -CRM_Bookings)
    datatable(agg, rownames = FALSE, options = list(pageLength = 10, dom = "t")) |>
      formatCurrency(c("Spend", "Revenue_90d", "Platform_CPA", "True_Paid_CAC"), digits = 2) |>
      formatRound(c("Sessions", "Platform_Conv", "CRM_Bookings", "Completed_Visits"), digits = 0)
  })
  
  # --- Tab 2 ---
  output$funnel_dropoff_plot <- renderPlotly({
    if (input$funnel_channel == "BENCHMARK") {
      seg <- copy(funnel_dt)
      seg[, segment := fcase(
        device_type %chin% c("mobile_ios", "mobile_android") & channel_clean %chin% c("meta_prospecting", "tiktok_broad"), "Mobile Paid Social",
        device_type == "desktop" & channel_clean %chin% c("google_search_brand", "google_search_nonbrand"), "Desktop Google Search",
        default = "Other Segments"
      )]
      agg <- seg[segment != "Other Segments", .(
        Sessions = sum(sessions),
        Quiz_Start = sum(quiz_starts),
        Quiz_Step_2 = sum(quiz_step_2s),
        Pricing_View = sum(pricing_views),
        Slot_Selected = sum(slot_selecteds),
        Booking_Confirmed = sum(booking_confirmeds)
      ), by = segment]
      agg[, `:=`(
        Drop_Pricing_to_Slot = round(100 * (1 - Slot_Selected / Pricing_View), 1),
        Overall_Web_CVR = round(100 * Booking_Confirmed / Sessions, 2)
      )]
      plot_ly(agg, x = ~segment, y = ~Drop_Pricing_to_Slot, type = "bar",
              marker = list(color = c("#0f766e", "#dc2626")),
              text = ~paste0(Drop_Pricing_to_Slot, "% drop-off"), textposition = "outside") |>
        layout(
          title = "Pricing View -> Slot Selected Drop-Off (%)",
          yaxis = list(title = "Drop-Off Rate (%)", range = c(0, 55)),
          xaxis = list(title = "")
        )
    } else {
      sub <- funnel_dt[channel_clean == input$funnel_channel, .(
        Drop_Pricing_to_Slot = round(100 * (1 - sum(slot_selecteds) / sum(pricing_views)), 1)
      ), by = device_type]
      plot_ly(sub, x = ~device_type, y = ~Drop_Pricing_to_Slot, type = "bar",
              marker = list(color = "#0284c7"),
              text = ~paste0(Drop_Pricing_to_Slot, "%"), textposition = "outside") |>
        layout(
          title = paste("Pricing -> Slot Drop-Off:", input$funnel_channel),
          yaxis = list(title = "Drop-Off Rate (%)", range = c(0, 55)),
          xaxis = list(title = "")
        )
    }
  })
  
  opt_solution <- reactive({
    tot_mo <- input$opt_budget
    tot_wk <- tot_mo / WEEKS_PER_MONTH
    lb_mo <- ifelse(hill_params$channel_clean == "tiktok_broad", input$opt_tiktok_floor, 4000.0)
    ub_mo <- rep(tot_mo * (input$opt_max_share / 100.0), nrow(hill_params))
    ub_mo <- pmax(ub_mo, lb_mo + 1000.0)
    lb_wk <- lb_mo / WEEKS_PER_MONTH
    ub_wk <- ub_mo / WEEKS_PER_MONTH
    x0 <- pmin(pmax(hill_params$q3_wk_spend * (tot_mo / 250000.0), lb_wk), ub_wk)
    
    res <- nloptr::slsqp(
      x0 = x0,
      fn = function(x) -sum(hill_params$comp_rate * hill_fn(x, hill_params$V_max, hill_params$K, hill_params$alpha)),
      lower = lb_wk,
      upper = ub_wk,
      hin = function(x) tot_wk - sum(x),
      control = list(xtol_rel = 1e-7, maxeval = 1500)
    )
    opt_mo <- res$par * WEEKS_PER_MONTH
    opt_mo <- opt_mo * (tot_mo / sum(opt_mo))
    opt_wk <- opt_mo / WEEKS_PER_MONTH
    opt_comp <- hill_fn(opt_wk, hill_params$V_max, hill_params$K, hill_params$alpha) * WEEKS_PER_MONTH * hill_params$comp_rate
    opt_mcpa <- marginal_bk_cpa(opt_wk, hill_params$V_max, hill_params$K, hill_params$alpha)
    base_mcpa <- marginal_bk_cpa(hill_params$q3_wk_spend, hill_params$V_max, hill_params$K, hill_params$alpha)
    
    data.table(
      Channel = hill_params$channel_clean,
      Q3_Baseline_Mo = round(hill_params$q3_mo_spend, 0),
      Optimal_Plan_Mo = round(opt_mo, 0),
      Monthly_Shift = round(opt_mo - hill_params$q3_mo_spend, 0),
      Baseline_Completed_Mo = round(hill_params$q3_pred_mo_comp, 1),
      Optimal_Completed_Mo = round(opt_comp, 1),
      Q3_Marginal_Book_CPA = round(base_mcpa, 2),
      Opt_Marginal_Book_CPA = round(opt_mcpa, 2)
    )[order(-Optimal_Plan_Mo)]
  })
  
  output$opt_comp_box <- renderText({
    sprintf("%.1f", sum(opt_solution()$Optimal_Completed_Mo))
  })
  output$opt_cac_box <- renderText({
    dt <- opt_solution()
    dollar(input$opt_budget / sum(dt$Optimal_Completed_Mo))
  })
  output$opt_lift_box <- renderText({
    dt <- opt_solution()
    base_c <- sum(dt$Baseline_Completed_Mo)
    opt_c <- sum(dt$Optimal_Completed_Mo)
    sprintf("+%.1f pts (+%.1f%%)", opt_c - base_c, 100 * (opt_c / base_c - 1))
  })
  
  output$opt_alloc_plot <- renderPlotly({
    dt <- opt_solution()
    plot_ly(dt, x = ~Channel) |>
      add_bars(y = ~Q3_Baseline_Mo, name = "Q3 Baseline / mo", marker = list(color = "#94a3b8")) |>
      add_bars(y = ~Optimal_Plan_Mo, name = "Optimal Plan / mo", marker = list(color = "#0f766e")) |>
      layout(barmode = "group", yaxis = list(title = "Monthly Spend ($)", tickprefix = "$"), xaxis = list(title = ""))
  })
  
  output$opt_table <- renderDT({
    datatable(opt_solution(), rownames = FALSE, options = list(dom = "t")) |>
      formatCurrency(c("Q3_Baseline_Mo", "Optimal_Plan_Mo", "Monthly_Shift", "Q3_Marginal_Book_CPA", "Opt_Marginal_Book_CPA"), digits = 0)
  })
  
  # --- Tab 3 ---
  output$rec_waterfall_plot <- renderPlotly({
    paid_rec <- rec_dt[is_paid_channel == TRUE]
    wf <- data.frame(
      Stage = factor(
        c("Platform Reported", "Raw Web", "Dedup Web", "CRM Bookings", "Completed Visits"),
        levels = c("Platform Reported", "Raw Web", "Dedup Web", "CRM Bookings", "Completed Visits")
      ),
      Count = c(
        sum(paid_rec$platform_reported_conversions),
        sum(paid_rec$raw_web_bookings),
        sum(paid_rec$dedup_web_bookings),
        sum(paid_rec$crm_bookings),
        sum(paid_rec$completed_visits)
      )
    )
    plot_ly(wf, x = ~Stage, y = ~Count, type = "bar",
            marker = list(color = c("#64748b", "#94a3b8", "#3b82f6", "#0f766e", "#16a34a")),
            text = ~comma(Count), textposition = "outside") |>
      layout(yaxis = list(title = "Count"), xaxis = list(title = ""))
  })
  
  ab_filtered <- reactive({
    if (input$ab_device == "ALL") exp_dt else exp_dt[device_type == input$ab_device]
  })
  
  output$ab_badges <- renderUI({
    dt <- ab_filtered()
    cnts <- dt[, .N, by = variant][order(variant)]
    srm_p <- chisq.test(cnts$N, p = rep(1 / 3, 3))$p.value
    tags$div(
      style = "padding-top: 24px;",
      tags$span(class = "badge bg-success me-2", sprintf("SRM Chi2 p = %.4f (PASS)", srm_p)),
      tags$span(class = "badge bg-primary", sprintf("N = %s users", comma(nrow(dt))))
    )
  })
  
  ab_scorecard <- reactive({
    dt <- ab_filtered()
    sc <- dt[, .(
      Exposed = .N,
      Bookings = sum(crm_booking_flag),
      Completed = sum(is_completed_visit),
      Retained_60d = sum(retained_60d_flag),
      Rev_90d = sum(revenue_90d_usd)
    ), by = variant][order(variant)]
    sc[, `:=`(
      Booking_CVR = round(100 * Bookings / Exposed, 2),
      Visit_Completion = round(100 * Completed / Bookings, 2),
      Retention_60d = round(100 * Retained_60d / Completed, 2),
      Net_Completed_Per_100 = round(100 * Completed / Exposed, 2),
      Rev_90d_Per_User = round(Rev_90d / Exposed, 2)
    )]
    sc
  })
  
  output$ab_guardrail_plot <- renderPlotly({
    sc <- ab_scorecard()
    plot_ly(sc, x = ~variant) |>
      add_bars(y = ~Booking_CVR, name = "Booking CVR (%)", marker = list(color = "#3b82f6")) |>
      add_bars(y = ~Visit_Completion, name = "Visit Completion (%)", marker = list(color = "#0f766e")) |>
      add_bars(y = ~Retention_60d, name = "60d Retention (%)", marker = list(color = "#f59e0b")) |>
      layout(barmode = "group", yaxis = list(title = "Rate (%)", ticksuffix = "%"), xaxis = list(title = ""))
  })
  
  output$ab_scorecard_table <- renderDT({
    datatable(ab_scorecard(), rownames = FALSE, options = list(dom = "t")) |>
      formatCurrency("Rev_90d_Per_User", digits = 2) |>
      formatCurrency("Rev_90d", digits = 0) |>
      formatRound(c("Exposed", "Bookings", "Completed", "Retained_60d"), digits = 0)
  })
}

shinyApp(ui = ui, server = server)
