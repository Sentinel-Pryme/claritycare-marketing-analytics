-- Intermediate: Pre-aggregated daily x channel spine bridge
-- Independently aggregates ad spend, web clickstream, and CRM bookings at
-- (date, channel_clean) BEFORE joining so zero fan-out occurs.

WITH spend_daily AS (
    SELECT
        date,
        channel_clean,
        MAX(CASE WHEN is_paid_channel THEN 1 ELSE 0 END) = 1 AS is_paid_channel,
        SUM(impressions) AS impressions,
        SUM(clicks) AS clicks,
        CAST(SUM(spend_usd) AS DECIMAL(12, 2)) AS spend_usd,
        SUM(platform_reported_conversions) AS platform_reported_conversions
    FROM stg_ad_spend
    GROUP BY 1, 2
),

web_sessions_daily AS (
    SELECT
        session_date AS date,
        channel_clean,
        COUNT(*) AS sessions,
        SUM(reached_quiz_start) AS quiz_starts,
        SUM(reached_pricing_view) AS pricing_views,
        SUM(reached_slot_selected) AS slot_selecteds
    FROM int_funnel_sessions
    GROUP BY 1, 2
),

web_bookings_daily AS (
    SELECT
        event_date AS date,
        channel_clean,
        SUM(CASE WHEN event_name = 'booking_confirmed' THEN 1 ELSE 0 END) AS raw_web_bookings,
        SUM(CASE WHEN event_name = 'booking_confirmed' AND NOT is_duplicate_booking_event THEN 1 ELSE 0 END) AS dedup_web_bookings,
        SUM(CASE WHEN event_name = 'booking_confirmed' AND is_duplicate_booking_event THEN 1 ELSE 0 END) AS duplicate_web_bookings
    FROM stg_web_events
    GROUP BY 1, 2
),

crm_daily AS (
    SELECT
        created_date AS date,
        channel_clean,
        COUNT(*) AS crm_bookings,
        SUM(is_completed_visit) AS completed_visits,
        SUM(is_no_show) AS no_show_visits,
        SUM(is_canceled) AS canceled_visits,
        SUM(retained_60d_flag) AS retained_60d_count,
        CAST(SUM(revenue_90d_usd) AS DECIMAL(12, 2)) AS revenue_90d_usd
    FROM stg_patients_crm
    GROUP BY 1, 2
),

date_channel_spine AS (
    SELECT date, channel_clean FROM spend_daily
    UNION
    SELECT date, channel_clean FROM web_sessions_daily
    UNION
    SELECT date, channel_clean FROM web_bookings_daily
    UNION
    SELECT date, channel_clean FROM crm_daily
)

SELECT
    sp.date,
    CAST(DATE_TRUNC('month', sp.date) AS DATE) AS month_start,
    'Q' || CAST(EXTRACT(QUARTER FROM sp.date) AS VARCHAR) AS quarter_label,
    sp.channel_clean,
    COALESCE(
        sd.is_paid_channel,
        sp.channel_clean IN (
            'meta_prospecting', 'meta_retargeting',
            'google_search_nonbrand', 'google_search_brand',
            'tiktok_broad', 'bing_search'
        )
    ) AS is_paid_channel,
    COALESCE(sd.impressions, 0) AS impressions,
    COALESCE(sd.clicks, 0) AS clicks,
    CAST(COALESCE(sd.spend_usd, 0.00) AS DECIMAL(12, 2)) AS spend_usd,
    COALESCE(sd.platform_reported_conversions, 0) AS platform_reported_conversions,
    COALESCE(ws.sessions, 0) AS sessions,
    COALESCE(ws.quiz_starts, 0) AS quiz_starts,
    COALESCE(ws.pricing_views, 0) AS pricing_views,
    COALESCE(ws.slot_selecteds, 0) AS slot_selecteds,
    COALESCE(wb.raw_web_bookings, 0) AS raw_web_bookings,
    COALESCE(wb.dedup_web_bookings, 0) AS dedup_web_bookings,
    COALESCE(wb.duplicate_web_bookings, 0) AS duplicate_web_bookings,
    COALESCE(cd.crm_bookings, 0) AS crm_bookings,
    COALESCE(cd.completed_visits, 0) AS completed_visits,
    COALESCE(cd.no_show_visits, 0) AS no_show_visits,
    COALESCE(cd.canceled_visits, 0) AS canceled_visits,
    COALESCE(cd.retained_60d_count, 0) AS retained_60d_count,
    CAST(COALESCE(cd.revenue_90d_usd, 0.00) AS DECIMAL(12, 2)) AS revenue_90d_usd
FROM date_channel_spine sp
LEFT JOIN spend_daily sd
    ON sp.date = sd.date AND sp.channel_clean = sd.channel_clean
LEFT JOIN web_sessions_daily ws
    ON sp.date = ws.date AND sp.channel_clean = ws.channel_clean
LEFT JOIN web_bookings_daily wb
    ON sp.date = wb.date AND sp.channel_clean = wb.channel_clean
LEFT JOIN crm_daily cd
    ON sp.date = cd.date AND sp.channel_clean = cd.channel_clean
ORDER BY sp.date, sp.channel_clean
