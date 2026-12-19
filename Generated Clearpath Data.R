# Seeded, vectorized data.table generator for ClarityCare Telehealth (seed = 42)
#
# Generates 5 raw tables covering 2026-01-01 through 2026-09-30 (273 days / 39 ISO weeks)
# across 15 US states, exports to data/raw/*.parquet, and loads into data/claritycare.duckdb.
#
# Planted signals:
# 1. HIPAA / Safari ITP Pixel Loss (18% mobile_ios Safari CRM bookings lack booking_confirmed)
#    + Platform conversion over-reporting (Meta/TikTok +22%, Google +8%, Bing +6%)
#    + Q3 True Paid CAC +22% to +26% vs Q1 while platform CPA stays ~$142-$165.
# 2. Broken UTMs & Duplicate Events: 8% Google mixed-case UTMs, 14% post-2026-05-01
#    meta_prospecting mobile NULL utm_source/utm_campaign (with /lp/meta-* preserved),
#    6.5% mobile_ios Safari booking_confirmed duplicates within 30 seconds.
# 3. Hill Saturation Curves: meta_prospecting deep in diminishing returns
#    (Q3 Avg CPA ~$170-$205, Marginal CPA > $330), while google_search_nonbrand and
#    meta_retargeting remain scalable (Marginal CPA < $180).
# 4. Mobile Pricing Drop-off: ~41% pricing_view -> slot_selected drop-off on mobile
#    paid-social (meta_prospecting, tiktok_broad) vs ~19% on desktop Google Search.
# 5. A/B/n Guardrail Twist: 45,000 users (~15,000/arm, 2026-07-15..2026-09-15),
#    Chi-Square SRM p > 0.10, Variant A & B beat Control on booking CVR (~12.1%, ~12.5%
#    vs ~11.0%), but Variant B fails clinical completion (~70%) & 60d retention (~51%)
#    while Variant A wins on Net Completed Visits and 90-Day Revenue per Exposed User.

suppressPackageStartupMessages({
  library(data.table)
  library(arrow)
  library(DBI)
  library(duckdb)
})

t_start <- proc.time()
set.seed(42)
Sys.setenv(TZ = "UTC")

SEED <- 42L
START_DATE <- as.Date("2026-01-01")
END_DATE <- as.Date("2026-09-30")
EXP_START <- as.Date("2026-07-15")
EXP_END <- as.Date("2026-09-15")
EXP_ID <- "exp_2026_q3_pricing_quiz_v1"

# Safe vectorized sampler that never triggers base::sample(scalar) quirk
v_sample <- function(x, size, replace = TRUE, prob = NULL) {
  if (size == 0L) return(x[0])
  x[sample.int(length(x), size = size, replace = replace, prob = prob)]
}

US_STATES_BY_REGION <- list(
  Northeast = c("NY", "NJ", "PA", "MA"),
  South     = c("TX", "FL", "GA", "NC", "VA"),
  Midwest   = c("IL", "OH", "MI"),
  West      = c("CA", "WA", "CO")
)
ALL_STATES <- unlist(US_STATES_BY_REGION, use.names = FALSE)
STATE_WEIGHTS <- c(
  0.11, 0.05, 0.06, 0.05,
  0.11, 0.09, 0.05, 0.05, 0.04,
  0.06, 0.05, 0.04,
  0.14, 0.05, 0.05
)
STATE_WEIGHTS <- STATE_WEIGHTS / sum(STATE_WEIGHTS)

PAID_CHANNELS <- c(
  "meta_prospecting",
  "google_search_nonbrand",
  "meta_retargeting",
  "google_search_brand",
  "tiktok_broad",
  "bing_search"
)
NON_PAID_CHANNELS <- c("organic_seo", "direct", "referral")
ALL_CHANNELS <- c(PAID_CHANNELS, NON_PAID_CHANNELS)

QUARTER_TOTAL_SPEND <- c("1" = 375000.0, "2" = 555000.0, "3" = 750000.0)

BASE_WEEKLY_SPEND <- list(
  meta_prospecting       = c("1" = 12800.0, "2" = 20500.0, "3" = 28800.0),
  google_search_nonbrand = c("1" =  6300.0, "2" =  8900.0, "3" = 11400.0),
  meta_retargeting       = c("1" =  2450.0, "2" =  3700.0, "3" =  4800.0),
  google_search_brand    = c("1" =  2800.0, "2" =  3300.0, "3" =  3800.0),
  tiktok_broad           = c("1" =  2900.0, "2" =  4500.0, "3" =  6900.0),
  bing_search            = c("1" =  1600.0, "2" =  1800.0, "3" =  2000.0)
)

HILL_PARAMS <- list(
  meta_prospecting       = list(V_max = 250.0, K = 22500.0, alpha = 1.30),
  google_search_nonbrand = list(V_max = 550.0, K = 65000.0, alpha = 1.00),
  meta_retargeting       = list(V_max = 212.0, K = 24000.0, alpha = 1.00),
  google_search_brand    = list(V_max =  51.0, K =  3000.0, alpha = 1.25),
  tiktok_broad           = list(V_max =  20.0, K =  5200.0, alpha = 1.25),
  bing_search            = list(V_max =  18.5, K =  4800.0, alpha = 1.05)
)

PLATFORM_INFLATION <- c(
  meta_prospecting       = 1.22,
  meta_retargeting       = 1.22,
  tiktok_broad           = 1.22,
  google_search_nonbrand = 1.08,
  google_search_brand    = 1.08,
  bing_search            = 1.06
)

CHANNEL_CAMPAIGNS <- list(
  meta_prospecting       = c("camp_meta_prosp_anxiety", "camp_meta_prosp_adhd"),
  meta_retargeting       = c("camp_meta_retarg_quiz_abandon", "camp_meta_retarg_pricing"),
  google_search_nonbrand = c("camp_gads_nb_psychiatrist", "camp_gads_nb_adhd_eval"),
  google_search_brand    = c("camp_gads_brand_core", "camp_gads_brand_exact"),
  tiktok_broad           = c("camp_tiktok_mentalhealth_ugc", "camp_tiktok_adhd_story"),
  bing_search            = c("camp_bing_search_psych", "camp_bing_search_telehealth"),
  organic_seo            = c("organic_seo"),
  direct                 = c("direct"),
  referral               = c("referral_partner")
)

CHANNEL_AD_GROUPS <- list(
  meta_prospecting       = c("ag_broad_25_44", "ag_lal_patients_1pct"),
  meta_retargeting       = c("ag_7d_visitors", "ag_30d_quiz_starters"),
  google_search_nonbrand = c("ag_online_psychiatrist", "ag_adhd_medication"),
  google_search_brand    = c("ag_claritycare_exact", "ag_claritycare_phrase"),
  tiktok_broad           = c("ag_spark_creator_v1", "ag_broad_wellness"),
  bing_search            = c("ag_desktop_telepsych", "ag_bing_exact")
)

CHANNEL_UTM_MAP <- list(
  meta_prospecting       = list(src = "meta",     med = "paid_social", lps = c("/lp/meta-anxiety-quiz", "/lp/meta-adhd-care")),
  meta_retargeting       = list(src = "meta",     med = "paid_social", lps = c("/lp/meta-retargeting-offer", "/lp/meta-resume-care")),
  google_search_nonbrand = list(src = "google",   med = "cpc",         lps = c("/lp/online-psychiatrist", "/lp/adhd-evaluation")),
  google_search_brand    = list(src = "google",   med = "cpc",         lps = c("/", "/lp/brand-psychiatry")),
  tiktok_broad           = list(src = "tiktok",   med = "paid_social", lps = c("/lp/tiktok-mental-health", "/lp/tiktok-quiz")),
  bing_search            = list(src = "bing",     med = "cpc",         lps = c("/lp/online-psychiatrist", "/lp/bing-care")),
  organic_seo            = list(src = "google",   med = "organic",     lps = c("/blog/anxiety-treatment", "/blog/adhd-diagnosis-online", "/")),
  direct                 = list(src = "(direct)", med = "(none)",      lps = c("/", "/pricing")),
  referral               = list(src = "referral", med = "partner",     lps = c("/partners/primary-care", "/lp/refer-a-friend"))
)

hill_fn <- function(s, v_max, k, alpha) {
  v_max * (s^alpha) / (k^alpha + s^alpha)
}

date_to_quarter <- function(dt) {
  (as.integer(format(dt, "%m")) - 1L) %/% 3L + 1L
}

monday_iso_week <- function(dt) {
  # ISO weekday: Monday = 1 .. Sunday = 7
  wday_iso <- as.integer(format(dt, "%u"))
  dt - (wday_iso - 1L)
}

generate_spend_and_targets <- function() {
  dates <- seq.Date(START_DATE, END_DATE, by = "day")
  iso_weeks <- monday_iso_week(dates)
  unique_weeks <- sort(unique(iso_weeks))
  
  date_meta <- data.table(
    date = dates,
    week_start = iso_weeks,
    week_idx = match(iso_weeks, unique_weeks),
    dow = as.integer(format(dates, "%u")),
    quarter = date_to_quarter(dates)
  )
  
  # Weekly spend jitter per (week_idx, channel)
  wk_grid <- CJ(week_idx = seq_along(unique_weeks), channel = PAID_CHANNELS)
  wk_grid[, week_start := unique_weeks[week_idx]]
  wk_grid[, mid_day := pmin(pmax(week_start + 3L, START_DATE), END_DATE)]
  wk_grid[, q_mid := as.character(date_to_quarter(mid_day))]
  wk_grid[, base_spend := mapply(function(ch, q) BASE_WEEKLY_SPEND[[ch]][[q]], channel, q_mid)]
  wk_grid[, weekly_target := base_spend * runif(.N, 0.84, 1.16)]
  
  # Daily channel grid (273 * 6 = 1,638 rows)
  dow_weights <- c(1.06, 1.10, 1.08, 1.05, 0.98, 0.86, 0.87)
  dow_norm <- dow_weights / mean(dow_weights)
  
  daily_dt <- CJ(date = dates, channel = PAID_CHANNELS)
  daily_dt <- merge(daily_dt, date_meta, by = "date", sort = FALSE)
  daily_dt <- merge(
    daily_dt,
    wk_grid[, .(week_idx, channel, weekly_target)],
    by = c("week_idx", "channel"),
    sort = FALSE
  )
  setorder(daily_dt, date, channel)
  
  daily_dt[, day_w := dow_norm[dow]]
  daily_dt[, spend_raw := (weekly_target / 7.0) * day_w * runif(.N, 0.95, 1.05)]
  
  # Normalize quarterly spend to exact cents
  for (q_str in names(QUARTER_TOTAL_SPEND)) {
    q_int <- as.integer(q_str)
    target <- QUARTER_TOTAL_SPEND[[q_str]]
    idx <- which(daily_dt$quarter == q_int)
    daily_dt[idx, spend_raw := spend_raw * (target / sum(spend_raw))]
  }
  daily_dt[, spend_usd_ch := round(spend_raw, 2)]
  for (q_str in names(QUARTER_TOTAL_SPEND)) {
    q_int <- as.integer(q_str)
    target <- QUARTER_TOTAL_SPEND[[q_str]]
    idx <- which(daily_dt$quarter == q_int)
    diff_cents <- round(target - sum(daily_dt$spend_usd_ch[idx]), 2)
    last_i <- tail(idx, 1L)
    daily_dt[last_i, spend_usd_ch := round(spend_usd_ch + diff_cents, 2)]
  }
  
  # Weekly realized spend -> Hill-derived integer weekly bookings
  wk_agg <- daily_dt[, .(weekly_spend = sum(spend_usd_ch), n_days = .N), by = .(week_idx, channel)]
  wk_agg[, expected_bk := mapply(function(ch, sp, nd) {
    hp <- HILL_PARAMS[[ch]]
    eq_sp <- sp * (7.0 / nd)
    hill_fn(eq_sp, hp$V_max, hp$K, hp$alpha) * (nd / 7.0)
  }, channel, weekly_spend, n_days)]
  wk_agg[, wk_bookings := pmax(1L, as.integer(round(expected_bk * rnorm(.N, 1.0, 0.065))))]
  
  # Allocate weekly integer bookings down to daily channel rows proportionally to daily spend
  daily_dt[, crm_bookings := 0L]
  daily_dt[, row_id := .I]
  wk_map <- wk_agg[, .(week_idx, channel, wk_bookings)]
  daily_dt <- merge(daily_dt, wk_map, by = c("week_idx", "channel"), sort = FALSE)
  setorder(daily_dt, date, channel)
  daily_dt[, crm_bookings := as.integer(rmultinom(1L, size = wk_bookings[1L], prob = spend_usd_ch / sum(spend_usd_ch))),
           by = .(week_idx, channel)]
  
  # Cumulative error diffusion for channel-level platform reported conversions
  setorder(daily_dt, channel, date)
  daily_dt[, plat_conv_ch := {
    infl <- PLATFORM_INFLATION[[channel[1L]]]
    n <- .N
    out <- integer(n)
    err <- 0.0
    for (i in seq_len(n)) {
      exact_v <- crm_bookings[i] * infl + err
      val <- max(0L, as.integer(round(exact_v)))
      err <- exact_v - val
      out[i] <- val
    }
    out
  }, by = channel]
  
  setorder(daily_dt, date, channel)
  
  # Vectorized expansion into 8 sub-rows per (date, channel): 2 campaigns x 4 regions -> 13,104 rows
  regions <- names(US_STATES_BY_REGION)
  region_probs <- c(0.27, 0.34, 0.15, 0.24)
  camp_probs <- c(0.55, 0.45)
  base_w8 <- as.vector(outer(region_probs, camp_probs)) # camp1 x 4 reg, then camp2 x 4 reg
  
  cpc_base <- c(
    meta_prospecting = 2.15,
    meta_retargeting = 1.85,
    google_search_nonbrand = 5.40,
    google_search_brand = 1.65,
    tiktok_broad = 1.35,
    bing_search = 3.80
  )
  ctr_base <- c(
    meta_prospecting = 0.0115,
    meta_retargeting = 0.0195,
    google_search_nonbrand = 0.048,
    google_search_brand = 0.145,
    tiktok_broad = 0.0095,
    bing_search = 0.042
  )
  
  n_daily <- nrow(daily_dt)
  exp_idx <- rep(seq_len(n_daily), each = 8L)
  sub_idx <- rep(1:8, times = n_daily)
  camp_idx <- ((sub_idx - 1L) %/% 4L) + 1L
  reg_idx <- ((sub_idx - 1L) %% 4L) + 1L
  
  raw_spend_dt <- data.table(
    grp_id = exp_idx,
    date = daily_dt$date[exp_idx],
    channel = daily_dt$channel[exp_idx],
    ch_spend = daily_dt$spend_usd_ch[exp_idx],
    ch_plat = daily_dt$plat_conv_ch[exp_idx],
    camp_idx = camp_idx,
    us_region = regions[reg_idx],
    sub_pos = sub_idx,
    w_raw = base_w8[sub_idx] * runif(n_daily * 8L, 0.90, 1.10)
  )
  
  # Map campaign_id & ad_group vectorized
  camp_mat <- do.call(rbind, CHANNEL_CAMPAIGNS[PAID_CHANNELS])
  ag_mat <- do.call(rbind, CHANNEL_AD_GROUPS[PAID_CHANNELS])
  ch_match <- match(raw_spend_dt$channel, PAID_CHANNELS)
  raw_spend_dt[, campaign_id := camp_mat[cbind(ch_match, camp_idx)]]
  raw_spend_dt[, ad_group := ag_mat[cbind(ch_match, camp_idx)]]
  
  # Normalize weights per (date, channel) group and reconcile spend to exact cents
  raw_spend_dt[, w := w_raw / sum(w_raw), by = grp_id]
  raw_spend_dt[, spend_usd := round(ch_spend * w, 2)]
  raw_spend_dt[, spend_usd := {
    sp <- spend_usd
    sp[8L] <- round(ch_spend[1L] - sum(sp[1:7]), 2)
    sp
  }, by = grp_id]
  
  # Allocate integer platform conversions across the 8 sub-rows
  raw_spend_dt[, platform_reported_conversions := {
    tot <- ch_plat[1L]
    if (tot <= 0L) integer(8L) else as.integer(rmultinom(1L, size = tot, prob = w))
  }, by = grp_id]
  
  # Impressions & clicks vectorized
  cpc_vec <- cpc_base[raw_spend_dt$channel] * runif(nrow(raw_spend_dt), 0.88, 1.12)
  ctr_vec <- ctr_base[raw_spend_dt$channel] * runif(nrow(raw_spend_dt), 0.90, 1.10)
  raw_spend_dt[, clicks := fifelse(spend_usd > 0, pmax(1L, as.integer(round(spend_usd / cpc_vec))), 0L)]
  raw_spend_dt[, impressions := fifelse(clicks > 0L, pmax(clicks, as.integer(round(clicks / ctr_vec))), 0L)]
  
  raw_spend_dt <- raw_spend_dt[, .(
    date, channel, campaign_id, ad_group, us_region,
    impressions, clicks, spend_usd, platform_reported_conversions
  )]
  
  list(raw_spend_dt = raw_spend_dt, daily_paid_dt = daily_dt)
}

build_sessions_crm_experiment_touchpoints <- function(daily_paid_dt) {
  dates <- seq.Date(START_DATE, END_DATE, by = "day")
  
  # 1. Non-paid daily bookings
  np_dt <- CJ(date = dates, channel = NON_PAID_CHANNELS)
  np_dt[, q := date_to_quarter(date)]
  np_dt[, in_exp := (date >= EXP_START & date <= EXP_END)]
  np_dt[, scale := fcase(
    q == 1L, 1.15,
    q == 2L, 1.25,
    in_exp,  1.75,
    default = 1.20
  )]
  base_rates <- c(organic_seo = 5.8, direct = 3.3, referral = 1.5)
  np_dt[, crm_bookings := rpois(.N, lambda = base_rates[channel] * scale)]
  
  all_daily_bk <- rbindlist(list(
    daily_paid_dt[, .(date, channel, crm_bookings)],
    np_dt[, .(date, channel, crm_bookings)]
  ))
  all_daily_bk[, in_exp_window := (date >= EXP_START & date <= EXP_END)]
  
  # Ensure >= 5,340 bookings inside EXP_START..EXP_END
  base_exp_bk <- all_daily_bk[in_exp_window == TRUE, sum(crm_bookings)]
  extra_needed <- max(0L, 5340L - base_exp_bk)
  if (extra_needed > 0L) {
    exp_np_idx <- which(all_daily_bk$in_exp_window & all_daily_bk$channel %in% NON_PAID_CHANNELS)
    w_np <- all_daily_bk$crm_bookings[exp_np_idx] + 1.0
    add_cnt <- as.integer(rmultinom(1L, size = extra_needed, prob = w_np / sum(w_np)))
    all_daily_bk[exp_np_idx, crm_bookings := crm_bookings + add_cnt]
  }
  
  # Draw 45,000 experiment users uniformly and their conversion flags
  n_exp_users <- 45000L
  exp_variants <- v_sample(
    c("control", "variant_a_upfront_pricing", "variant_b_short_quiz"),
    size = n_exp_users,
    replace = TRUE
  )
  arm_conv_probs <- c(
    control = 0.109,
    variant_a_upfront_pricing = 0.121,
    variant_b_short_quiz = 0.126
  )
  exp_converted <- runif(n_exp_users) < arm_conv_probs[exp_variants]
  n_exp_conv <- sum(exp_converted)
  
  current_exp_total <- all_daily_bk[in_exp_window == TRUE, sum(crm_bookings)]
  if (current_exp_total < n_exp_conv) {
    diff_bk <- n_exp_conv - current_exp_total
    exp_np_idx <- which(all_daily_bk$in_exp_window & all_daily_bk$channel %in% NON_PAID_CHANNELS)
    w_np <- all_daily_bk$crm_bookings[exp_np_idx] + 1.0
    add_cnt <- as.integer(rmultinom(1L, size = diff_bk, prob = w_np / sum(w_np)))
    all_daily_bk[exp_np_idx, crm_bookings := crm_bookings + add_cnt]
  }
  
  # Calibrate channel session CVRs so primary sessions land ~340,000 (+ ~50,000 returning = ~390,000 sessions -> ~900,000 web events)
  ch_session_cvr <- c(
    meta_prospecting = 0.0305,
    meta_retargeting = 0.0575,
    google_search_nonbrand = 0.0445,
    google_search_brand = 0.0790,
    tiktok_broad = 0.0230,
    bing_search = 0.0395,
    organic_seo = 0.0460,
    direct = 0.0575,
    referral = 0.0535
  )
  all_daily_bk[, total_sess := pmax(crm_bookings, as.integer(round(crm_bookings / ch_session_cvr[channel] * runif(.N, 0.95, 1.05))))]
  all_daily_bk[, n_non_conv := total_sess - crm_bookings]
  
  # Vectorized expansion into conv_dt and non_conv_dt (NO row-by-row loops)
  conv_rep_idx <- rep(seq_len(nrow(all_daily_bk)), times = all_daily_bk$crm_bookings)
  conv_dt <- all_daily_bk[conv_rep_idx, .(date, channel, in_exp_window)]
  
  non_rep_idx <- rep(seq_len(nrow(all_daily_bk)), times = all_daily_bk$n_non_conv)
  non_conv_dt <- all_daily_bk[non_rep_idx, .(date, channel, in_exp_window)]
  
  # Trim or pad non_conv_dt so primary sessions = 340,000
  target_primary_sessions <- 340000L
  keep_non <- target_primary_sessions - nrow(conv_dt)
  if (nrow(non_conv_dt) > keep_non) {
    keep_idx <- sort(sample.int(nrow(non_conv_dt), size = keep_non, replace = FALSE))
    non_conv_dt <- non_conv_dt[keep_idx]
  } else if (nrow(non_conv_dt) < keep_non) {
    extra_idx <- sample.int(nrow(non_conv_dt), size = keep_non - nrow(non_conv_dt), replace = TRUE)
    non_conv_dt <- rbindlist(list(non_conv_dt, non_conv_dt[extra_idx]))
  }
  
  # Pair experiment users 1:1 with converting and non-converting sessions in EXP_START..EXP_END
  conv_dt[, exp_variant := NA_character_]
  exp_conv_slots <- which(conv_dt$in_exp_window)
  chosen_conv_slots <- sample(exp_conv_slots, size = n_exp_conv, replace = FALSE)
  conv_dt[chosen_conv_slots, exp_variant := exp_variants[exp_converted]]
  
  non_conv_dt[, exp_variant := NA_character_]
  n_exp_nonconv <- n_exp_users - n_exp_conv
  exp_nonconv_slots <- which(non_conv_dt$in_exp_window)
  if (length(exp_nonconv_slots) < n_exp_nonconv) {
    deficit <- n_exp_nonconv - length(exp_nonconv_slots)
    exp_dates <- seq.Date(EXP_START, EXP_END, by = "day")
    extra_nc <- data.table(
      date = v_sample(exp_dates, deficit, replace = TRUE),
      channel = v_sample(ALL_CHANNELS, deficit, replace = TRUE),
      in_exp_window = TRUE,
      exp_variant = NA_character_
    )
    non_conv_dt <- rbindlist(list(non_conv_dt, extra_nc))
    exp_nonconv_slots <- which(non_conv_dt$in_exp_window)
  }
  chosen_nonconv_slots <- sample(exp_nonconv_slots, size = n_exp_nonconv, replace = FALSE)
  non_conv_dt[chosen_nonconv_slots, exp_variant := exp_variants[!exp_converted]]
  
  conv_dt[, converted := TRUE]
  non_conv_dt[, converted := FALSE]
  sessions_dt <- rbindlist(list(conv_dt, non_conv_dt))
  n_sess <- nrow(sessions_dt)
  
  sessions_dt[, session_num := seq_len(n_sess)]
  sessions_dt[, user_pseudo_id := sprintf("usr_%07d", session_num)]
  sessions_dt[, session_id := sprintf("ses_%07d", session_num)]
  sessions_dt[, us_state := v_sample(ALL_STATES, n_sess, replace = TRUE, prob = STATE_WEIGHTS)]
  
  # Vectorized device_type & browser by channel group
  ch_grp <- fcase(
    sessions_dt$channel %chin% c("meta_prospecting", "meta_retargeting", "tiktok_broad"), "social",
    sessions_dt$channel %chin% c("google_search_nonbrand", "google_search_brand", "bing_search"), "search",
    default = "other"
  )
  u_dev <- runif(n_sess)
  dev_vec <- character(n_sess)
  m_soc <- ch_grp == "social"
  m_src <- ch_grp == "search"
  m_oth <- ch_grp == "other"
  dev_vec[m_soc] <- fifelse(u_dev[m_soc] < 0.54, "mobile_ios", fifelse(u_dev[m_soc] < 0.85, "mobile_android", "desktop"))
  dev_vec[m_src] <- fifelse(u_dev[m_src] < 0.32, "mobile_ios", fifelse(u_dev[m_src] < 0.54, "mobile_android", "desktop"))
  dev_vec[m_oth] <- fifelse(u_dev[m_oth] < 0.38, "mobile_ios", fifelse(u_dev[m_oth] < 0.62, "mobile_android", "desktop"))
  sessions_dt[, device_type := dev_vec]
  
  u_br <- runif(n_sess)
  br_vec <- character(n_sess)
  m_ios <- dev_vec == "mobile_ios"
  m_and <- dev_vec == "mobile_android"
  m_dsk <- dev_vec == "desktop"
  br_vec[m_ios] <- fifelse(u_br[m_ios] < 0.78, "Safari", "Chrome")
  br_vec[m_and] <- fifelse(u_br[m_and] < 0.88, "Chrome", "Firefox")
  br_vec[m_dsk] <- v_sample(c("Chrome", "Safari", "Edge", "Firefox"), sum(m_dsk), replace = TRUE, prob = c(0.62, 0.16, 0.14, 0.08))
  sessions_dt[, browser := br_vec]
  
  # 24-hour telehealth circadian traffic timestamps (UTC POSIXct)
  hourly_weights <- c(
    0.028, 0.018, 0.012, 0.008, 0.007, 0.010,
    0.020, 0.036, 0.052, 0.062, 0.066, 0.065,
    0.064, 0.062, 0.060, 0.058, 0.056, 0.054,
    0.055, 0.058, 0.062, 0.058, 0.048, 0.041
  )
  hourly_weights <- hourly_weights / sum(hourly_weights)
  chosen_hours <- sample.int(24L, size = n_sess, replace = TRUE, prob = hourly_weights) - 1L
  sec_offsets <- chosen_hours * 3600L + sample.int(3600L, size = n_sess, replace = TRUE) - 1L
  end_mask <- sessions_dt$date == END_DATE
  sec_offsets[end_mask] <- pmin(sec_offsets[end_mask], 23L * 3600L + 45L * 60L)
  sessions_dt[, start_ts := as.POSIXct(date, tz = "UTC") + sec_offsets]
  
  # Vectorized UTMs & landing pages
  src_lookup <- vapply(ALL_CHANNELS, function(ch) CHANNEL_UTM_MAP[[ch]]$src, character(1))
  med_lookup <- vapply(ALL_CHANNELS, function(ch) CHANNEL_UTM_MAP[[ch]]$med, character(1))
  sessions_dt[, utm_source := unname(src_lookup[channel])]
  sessions_dt[, utm_medium := unname(med_lookup[channel])]
  
  utm_camp_vec <- character(n_sess)
  lp_vec <- character(n_sess)
  for (ch in ALL_CHANNELS) {
    idx <- which(sessions_dt$channel == ch)
    if (length(idx) > 0L) {
      utm_camp_vec[idx] <- v_sample(CHANNEL_CAMPAIGNS[[ch]], length(idx), replace = TRUE)
      lp_vec[idx] <- v_sample(CHANNEL_UTM_MAP[[ch]]$lps, length(idx), replace = TRUE)
    }
  }
  sessions_dt[, utm_campaign := utm_camp_vec]
  sessions_dt[, landing_page := lp_vec]
  
  # Trap 2a: 8% of Google CPC sessions have mixed-case UTMs
  google_idx <- which(sessions_dt$channel %chin% c("google_search_brand", "google_search_nonbrand"))
  n_g_broken <- as.integer(round(0.08 * length(google_idx)))
  broken_g_idx <- sample(google_idx, size = n_g_broken, replace = FALSE)
  sessions_dt[broken_g_idx, utm_source := v_sample(c("Google", "GOOGLE"), n_g_broken, replace = TRUE)]
  sessions_dt[broken_g_idx, utm_medium := "CPC"]
  
  # Trap 2b: Post-2026-05-01, 14% of meta_prospecting mobile sessions lose utm_source & utm_campaign
  mm_idx <- which(
    sessions_dt$channel == "meta_prospecting" &
      sessions_dt$date >= as.Date("2026-05-01") &
      sessions_dt$device_type %chin% c("mobile_ios", "mobile_android")
  )
  n_mm_leak <- as.integer(round(0.14 * length(mm_idx)))
  leak_mm_idx <- sample(mm_idx, size = n_mm_leak, replace = FALSE)
  sessions_dt[leak_mm_idx, `:=`(utm_source = NA_character_, utm_campaign = NA_character_)]
  
  # Vectorized funnel progression (1=page_view .. 6=booking_confirmed)
  is_conv <- sessions_dt$converted
  in_exp <- !is.na(sessions_dt$exp_variant)
  is_mobile_ps <- sessions_dt$device_type %chin% c("mobile_ios", "mobile_android") &
    sessions_dt$channel %chin% c("meta_prospecting", "tiktok_broad")
  is_desktop_g <- sessions_dt$device_type == "desktop" &
    sessions_dt$channel %chin% c("google_search_brand", "google_search_nonbrand")
  
  max_step <- rep(1L, n_sess)
  max_step[is_conv] <- 6L
  
  nc_mask <- !is_conv
  reach_quiz <- rep(FALSE, n_sess)
  reach_quiz[nc_mask & in_exp] <- TRUE
  nc_noexp <- nc_mask & (!in_exp)
  reach_quiz[nc_noexp] <- runif(sum(nc_noexp)) < 0.42
  max_step[reach_quiz] <- 2L
  
  reach_step2 <- reach_quiz & (runif(n_sess) < 0.72)
  max_step[reach_step2] <- 3L
  
  p_pricing <- rep(0.74, n_sess)
  p_pricing[is_mobile_ps] <- 0.78
  p_pricing[is_desktop_g] <- 0.76
  reach_pricing <- reach_step2 & (runif(n_sess) < p_pricing)
  max_step[reach_pricing] <- 4L
  
  # Trap 4 calibrated conditional probability for pricing_view -> slot_selected
  reach_slot <- rep(FALSE, n_sess)
  seg_defs <- list(
    list(mask = is_mobile_ps, target = 0.590),
    list(mask = is_desktop_g, target = 0.810),
    list(mask = (!is_mobile_ps) & (!is_desktop_g), target = 0.700)
  )
  for (seg in seg_defs) {
    n_conv_seg <- sum(is_conv & seg$mask)
    sub_m <- reach_pricing & seg$mask
    n_nc_pricing <- sum(sub_m)
    if (n_nc_pricing > 0L) {
      total_pricing <- n_conv_seg + n_nc_pricing
      desired_slot <- seg$target * total_pricing
      needed_p <- min(max((desired_slot - n_conv_seg) / n_nc_pricing, 0.05), 0.96)
      reach_slot[sub_m] <- runif(n_nc_pricing) < needed_p
    }
  }
  max_step[reach_slot] <- 5L
  sessions_dt[, max_step := max_step]
  
  # Trap 1: Drop 18% of mobile_ios + Safari booking_confirmed pixels
  isc_idx <- which(is_conv & sessions_dt$device_type == "mobile_ios" & sessions_dt$browser == "Safari")
  n_drop <- as.integer(round(0.18 * length(isc_idx)))
  drop_idx <- sample(isc_idx, size = n_drop, replace = FALSE)
  pixel_dropped <- rep(FALSE, n_sess)
  pixel_dropped[drop_idx] <- TRUE
  
  # Trap 2c: Duplicate 6.5% of remaining mobile_ios + Safari booking_confirmed pixels within 30s
  rem_isc_idx <- setdiff(isc_idx, drop_idx)
  n_dup <- as.integer(round(0.065 * length(rem_isc_idx)))
  dup_idx <- sample(rem_isc_idx, size = n_dup, replace = FALSE)
  pixel_duplicated <- rep(FALSE, n_sess)
  pixel_duplicated[dup_idx] <- TRUE
  
  # Step timestamps (strictly monotonic)
  d1 <- sample(12:54, n_sess, replace = TRUE)
  d2 <- sample(20:74, n_sess, replace = TRUE)
  d3 <- sample(25:94, n_sess, replace = TRUE)
  d4 <- sample(30:139, n_sess, replace = TRUE)
  d5 <- sample(25:109, n_sess, replace = TRUE)
  
  ts1 <- sessions_dt$start_ts
  ts2 <- ts1 + d1
  ts3 <- ts2 + d2
  ts4 <- ts3 + d3
  ts5 <- ts4 + d4
  ts6 <- ts5 + d5
  ts_list <- list(ts1, ts2, ts3, ts4, ts5, ts6)
  
  sessions_dt[, quiz_start_ts := ts2]
  sessions_dt[, booking_ts := ts6]
  
  step_names <- c("page_view", "quiz_start", "quiz_step_2", "pricing_view", "slot_selected", "booking_confirmed")
  base_cols <- c(
    "user_pseudo_id", "session_id", "device_type", "browser", "us_state",
    "utm_source", "utm_medium", "utm_campaign", "landing_page"
  )
  
  event_chunks <- vector("list", 7L)
  for (s_i in 1:6) {
    m <- if (s_i < 6L) (max_step >= s_i) else (max_step == 6L & !pixel_dropped)
    chunk <- sessions_dt[m, ..base_cols]
    chunk[, event_timestamp := ts_list[[s_i]][m]]
    chunk[, event_name := step_names[s_i]]
    event_chunks[[s_i]] <- chunk
  }
  dup_chunk <- sessions_dt[pixel_duplicated, ..base_cols]
  dup_chunk[, event_timestamp := ts6[pixel_duplicated] + sample(3:28, sum(pixel_duplicated), replace = TRUE)]
  dup_chunk[, event_name := "booking_confirmed"]
  event_chunks[[7L]] <- dup_chunk
  
  # Add ~50,000 prior returning research sessions (~390,000 total sessions -> ~900,000 events)
  n_ret_sessions <- 50000L
  elig_idx <- which(sessions_dt$date >= (START_DATE + 2L))
  ret_idx <- sample(elig_idx, size = n_ret_sessions, replace = FALSE)
  ret_base <- copy(sessions_dt[ret_idx])
  days_earlier <- sample(1:8, n_ret_sessions, replace = TRUE)
  sec_earlier <- sample(300:7199, n_ret_sessions, replace = TRUE)
  ret_start <- pmax(
    as.POSIXct(START_DATE, tz = "UTC") + 3600,
    ret_base$start_ts - days_earlier * 86400 - sec_earlier
  )
  ret_base[, start_ts := ret_start]
  ret_base[, session_id := sprintf("ses_ret_%07d", seq_len(n_ret_sessions))]
  
  # Ensure prior returning sessions shifted into April (< 2026-05-01) never inherit post-May NULL UTMs
  pre_may_fix <- which(ret_base$start_ts < as.POSIXct("2026-05-01 00:00:00", tz = "UTC") & is.na(ret_base$utm_source))
  if (length(pre_may_fix) > 0L) {
    ret_base[pre_may_fix, utm_source := "meta"]
    ret_base[pre_may_fix, utm_campaign := v_sample(CHANNEL_CAMPAIGNS[["meta_prospecting"]], length(pre_may_fix), replace = TRUE)]
  }
  
  ret_pv <- ret_base[, ..base_cols]
  ret_pv[, `:=`(event_timestamp = ret_base$start_ts, event_name = "page_view")]
  
  qs_mask <- runif(n_ret_sessions) < 0.35
  ret_qs <- ret_base[qs_mask, ..base_cols]
  ret_qs[, `:=`(
    event_timestamp = ret_base$start_ts[qs_mask] + sample(15:64, sum(qs_mask), replace = TRUE),
    event_name = "quiz_start"
  )]
  
  raw_web_events_dt <- rbindlist(c(event_chunks, list(ret_pv, ret_qs)), use.names = TRUE)
  setorder(raw_web_events_dt, event_timestamp, session_id, event_name)
  raw_web_events_dt[, event_id := sprintf("evt_%08d", seq_len(.N))]
  setcolorder(raw_web_events_dt, c(
    "event_id", "user_pseudo_id", "session_id", "event_timestamp", "event_name",
    "device_type", "browser", "us_state", "utm_source", "utm_medium", "utm_campaign", "landing_page"
  ))
  
  # 3. Build raw_experiment_assignments (45,000 rows)
  exp_sess <- sessions_dt[!is.na(exp_variant)]
  stopifnot(nrow(exp_sess) == 45000L)
  raw_exp_dt <- exp_sess[, .(
    user_pseudo_id,
    experiment_id = EXP_ID,
    variant = exp_variant,
    assigned_at = quiz_start_ts,
    device_type,
    channel_clean = channel
  )]
  
  # 4. Build raw_patients_crm (~14,100 rows, 1:1 with converted primary sessions)
  crm_sess <- sessions_dt[converted == TRUE]
  n_crm <- nrow(crm_sess)
  
  self_rep_map <- c(
    meta_prospecting = "Instagram / Facebook",
    meta_retargeting = "Instagram / Facebook",
    google_search_nonbrand = "Google Search",
    google_search_brand = "Google Search",
    tiktok_broad = "TikTok",
    bing_search = "Web Search / Organic",
    organic_seo = "Web Search / Organic",
    direct = "Other",
    referral = "Friend / Doctor Referral"
  )
  self_rep_choices <- c("Google Search", "Instagram / Facebook", "TikTok", "Friend / Doctor Referral", "Web Search / Organic", "Other")
  acq_self <- unname(self_rep_map[crm_sess$channel])
  noise_idx <- which(runif(n_crm) < 0.14)
  acq_self[noise_idx] <- v_sample(self_rep_choices, length(noise_idx), replace = TRUE)
  
  state_comp_adj <- c(
    CA =  0.018, NY =  0.015, MA =  0.022, WA =  0.012, CO =  0.010,
    TX = -0.012, FL = -0.015, GA = -0.018, NC = -0.008, VA =  0.005,
    IL =  0.006, OH = -0.010, MI = -0.014, NJ =  0.008, PA = -0.005
  )
  state_adj <- unname(state_comp_adj[crm_sess$us_state])
  
  var_vec <- crm_sess$exp_variant
  comp_probs <- fcase(
    var_vec == "control",                   0.830 + state_adj,
    var_vec == "variant_a_upfront_pricing", 0.850 + state_adj,
    var_vec == "variant_b_short_quiz",      0.695 + state_adj,
    default = 0.825 + state_adj
  )
  ret_probs <- fcase(
    var_vec == "control",                   0.640,
    var_vec == "variant_a_upfront_pricing", 0.680,
    var_vec == "variant_b_short_quiz",      0.510,
    default = 0.640
  )
  sub_probs <- fcase(
    var_vec == "control",                   0.85,
    var_vec == "variant_a_upfront_pricing", 0.88,
    var_vec == "variant_b_short_quiz",      0.74,
    default = 0.85
  )
  
  is_completed <- runif(n_crm) < comp_probs
  rem_u <- runif(n_crm)
  first_visit_status <- fifelse(is_completed, "completed", fifelse(rem_u < 0.63, "no_show", "canceled"))
  
  is_sub <- is_completed & (runif(n_crm) < sub_probs)
  plan_type <- fifelse(is_sub, "monthly_subscription", "initial_eval_only")
  
  # Guarantee 0 initial_eval_only patients with retained_60d_flag = 1
  cond_ret_probs <- pmin(pmax(ret_probs / sub_probs, 0.0), 0.98)
  retained_60d <- as.integer(is_sub & (runif(n_crm) < cond_ret_probs))
  
  initial_eval_fee <- fifelse(is_completed, 195.0, 0.0)
  months_billed <- fifelse(retained_60d == 1L, fifelse(runif(n_crm) < 0.20, 2L, 3L), 0L)
  revenue_90d <- fcase(
    !is_completed,                 0.0,
    plan_type == "initial_eval_only", 195.0,
    retained_60d == 0L,            195.0 + 129.0,
    default =                      195.0 + months_billed * 129.0
  )
  
  raw_crm_dt <- data.table(
    patient_id = sprintf("pat_%06d", seq_len(n_crm)),
    user_pseudo_id = crm_sess$user_pseudo_id,
    created_at = crm_sess$booking_ts,
    us_state = crm_sess$us_state,
    acquisition_channel_self_reported = acq_self,
    first_visit_status = first_visit_status,
    plan_type = plan_type,
    initial_eval_fee_usd = initial_eval_fee,
    retained_60d_flag = retained_60d,
    revenue_90d_usd = revenue_90d
  )
  
  # 5. Build vectorized raw_touchpoints_log (all converted users + 45,000 non-converted users)
  nc_sample_idx <- sample(which(!sessions_dt$converted), size = 45000L, replace = FALSE)
  tp_users <- rbindlist(list(crm_sess, sessions_dt[nc_sample_idx]))
  n_tp_users <- nrow(tp_users)
  
  tp_users[, last_ts := fifelse(converted, booking_ts, start_ts)]
  u_nt <- runif(n_tp_users)
  is_bd_conv <- tp_users$converted & (tp_users$channel %chin% c("google_search_brand", "direct"))
  n_touches <- fcase(
    is_bd_conv,        fcase(u_nt < 0.24, 1L, u_nt < 0.66, 2L, u_nt < 0.90, 3L, default = 4L),
    tp_users$converted, fcase(u_nt < 0.62, 1L, u_nt < 0.90, 2L, default = 3L),
    default =          fcase(u_nt < 0.74, 1L, u_nt < 0.94, 2L, default = 3L)
  )
  
  assist_probs_bd <- c(0.16, 0.06, 0.03, 0.01, 0.35, 0.015, 0.33, 0.02, 0.025)
  assist_probs_bd <- assist_probs_bd / sum(assist_probs_bd)
  assist_probs_gen <- c(0.27, 0.14, 0.05, 0.015, 0.24, 0.025, 0.22, 0.015, 0.025)
  assist_probs_gen <- assist_probs_gen / sum(assist_probs_gen)
  
  rep_u <- rep(seq_len(n_tp_users), times = n_touches)
  pos_vec <- sequence(n_touches)
  n_tot_vec <- n_touches[rep_u]
  is_final <- (pos_vec == n_tot_vec)
  n_tp_rows <- length(rep_u)
  
  tp_dt <- data.table(
    user_pseudo_id = tp_users$user_pseudo_id[rep_u],
    last_ts = tp_users$last_ts[rep_u],
    last_ch = tp_users$channel[rep_u],
    user_converted = tp_users$converted[rep_u],
    is_bd = is_bd_conv[rep_u],
    touchpoint_position = pos_vec,
    is_final = is_final
  )
  
  # Sample assist channels vectorized
  ch_vec <- character(n_tp_rows)
  m_assist_bd <- (!is_final) & tp_dt$is_bd
  m_assist_gen <- (!is_final) & (!tp_dt$is_bd)
  ch_vec[m_assist_bd] <- v_sample(ALL_CHANNELS, sum(m_assist_bd), replace = TRUE, prob = assist_probs_bd)
  ch_vec[m_assist_gen] <- v_sample(ALL_CHANNELS, sum(m_assist_gen), replace = TRUE, prob = assist_probs_gen)
  ch_vec[is_final] <- tp_dt$last_ch[is_final]
  tp_dt[, channel_clean := ch_vec]
  
  # Map campaign_id vectorized
  tp_camp <- character(n_tp_rows)
  for (ch in ALL_CHANNELS) {
    idx <- which(ch_vec == ch)
    if (length(idx) > 0L) {
      tp_camp[idx] <- v_sample(CHANNEL_CAMPAIGNS[[ch]], length(idx), replace = TRUE)
    }
  }
  tp_dt[, campaign_id := tp_camp]
  
  # Backward cumulative timestamp offsets (4 hours .. 10 days per gap)
  tp_dt[, gap_after_sec := fifelse(is_final, 0L, sample((4L * 3600L):(10L * 24L * 3600L - 1L), n_tp_rows, replace = TRUE))]
  tp_dt[, offset_sec := rev(cumsum(rev(gap_after_sec))), by = user_pseudo_id]
  tp_dt[, touchpoint_timestamp := last_ts - offset_sec]
  tp_dt[, converted_flag := as.integer(user_converted & is_final)]
  tp_dt[, touchpoint_id := sprintf("tp_%07d", seq_len(.N))]
  
  raw_tp_dt <- tp_dt[, .(
    touchpoint_id,
    user_pseudo_id,
    touchpoint_timestamp,
    touchpoint_position,
    channel_clean,
    campaign_id,
    converted_flag
  )]
  
  list(
    raw_web_events = raw_web_events_dt,
    raw_patients_crm = raw_crm_dt,
    raw_experiment_assignments = raw_exp_dt,
    raw_touchpoints_log = raw_tp_dt
  )
}

main <- function() {
  script_dir <- tryCatch(dirname(normalizePath(sys.frame(1)$ofile)), error = function(e) "data_generation")
  project_root <- normalizePath(file.path(script_dir, ".."), mustWork = FALSE)
  if (!dir.exists(file.path(project_root, "data_generation"))) {
    project_root <- getwd()
  }
  
  raw_dir <- file.path(project_root, "data", "raw")
  dir.create(raw_dir, recursive = TRUE, showWarnings = FALSE)
  db_path <- file.path(project_root, "data", "claritycare.duckdb")
  
  message("Generating raw_ad_platform_daily_spend...")
  spend_res <- generate_spend_and_targets()
  
  message("Generating raw_web_events, raw_patients_crm, raw_experiment_assignments, raw_touchpoints_log...")
  sess_res <- build_sessions_crm_experiment_touchpoints(spend_res$daily_paid_dt)
  
  tables <- c(
    list(raw_ad_platform_daily_spend = spend_res$raw_spend_dt),
    sess_res
  )
  
  for (nm in names(tables)) {
    pq_path <- file.path(raw_dir, paste0(nm, ".parquet"))
    arrow::write_parquet(tables[[nm]], pq_path)
    message(sprintf("  Wrote %-28s %9s rows -> %s", nm, format(nrow(tables[[nm]]), big.mark = ","), pq_path))
  }
  
  if (file.exists(db_path)) unlink(db_path)
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = db_path)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  
  DBI::dbExecute(con, "SET TimeZone = 'UTC'")
  for (nm in names(tables)) {
    pq_fwd <- gsub("\\\\", "/", normalizePath(file.path(raw_dir, paste0(nm, ".parquet"))))
    DBI::dbExecute(con, sprintf("CREATE OR REPLACE TABLE %s AS SELECT * FROM read_parquet('%s')", nm, pq_fwd))
  }
  
  elapsed <- (proc.time() - t_start)[["elapsed"]]
  message(sprintf("Loaded all 5 raw tables into %s in %.2f seconds.", db_path, elapsed))
}

if (sys.nframe() == 0L) {
  main()
}
