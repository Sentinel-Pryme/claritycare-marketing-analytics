-- Mart: Monthly x Channel Performance & Unit Economics
-- Preserves exact monthly spend reconciliation while providing channel Paid CAC
-- alongside monthly Blended CAC, MER, and 90-day LTV:CAC.

WITH monthly_channel AS (
    SELECT
        month_start,
        quarter_label,
        channel_clean,
        is_paid_channel,
        CAST(SUM(spend_usd) AS DECIMAL(12, 2)) AS spend_usd,
        SUM(impressions) AS impressions,
        SUM(clicks) AS clicks,
        SUM(sessions) AS sessions,
        SUM(platform_reported_conversions) AS platform_reported_conversions,
        SUM(dedup_web_bookings) AS dedup_web_bookings,
        SUM(crm_bookings) AS crm_bookings,
        SUM(completed_visits) AS completed_visits,
        SUM(retained_60d_count) AS retained_60d_count,
        CAST(SUM(revenue_90d_usd) AS DECIMAL(12, 2)) AS revenue_90d_usd
    FROM int_daily_channel_bridge
    GROUP BY 1, 2, 3, 4
),

monthly_totals AS (
    SELECT
        month_start,
        CAST(SUM(spend_usd) AS DECIMAL(12, 2)) AS total_monthly_spend_usd,
        SUM(completed_visits) AS total_monthly_completed_visits,
        CAST(SUM(revenue_90d_usd) AS DECIMAL(12, 2)) AS total_monthly_revenue_90d_usd
    FROM monthly_channel
    GROUP BY 1
)

SELECT
    mc.month_start,
    mc.quarter_label,
    mc.channel_clean,
    mc.is_paid_channel,
    mc.spend_usd,
    mc.impressions,
    mc.clicks,
    mc.sessions,
    mc.platform_reported_conversions,
    mc.dedup_web_bookings,
    mc.crm_bookings,
    mc.completed_visits,
    mc.retained_60d_count,
    mc.revenue_90d_usd,
    CASE
        WHEN mc.is_paid_channel AND mc.platform_reported_conversions > 0
        THEN ROUND(mc.spend_usd / mc.platform_reported_conversions, 2)
    END AS platform_reported_cpa,
    CASE
        WHEN mc.is_paid_channel AND mc.completed_visits > 0
        THEN ROUND(mc.spend_usd / mc.completed_visits, 2)
    END AS paid_cac,
    CASE
        WHEN mc.completed_visits > 0
        THEN ROUND(mc.revenue_90d_usd / mc.completed_visits, 2)
    END AS avg_revenue_90d_per_completed_patient,
    CASE
        WHEN mc.is_paid_channel AND mc.spend_usd > 0
        THEN ROUND(mc.revenue_90d_usd / mc.spend_usd, 2)
    END AS ltv_90d_to_cac_ratio,
    ROUND(mt.total_monthly_spend_usd / NULLIF(mt.total_monthly_completed_visits, 0), 2) AS monthly_blended_cac,
    ROUND(mt.total_monthly_revenue_90d_usd / NULLIF(mt.total_monthly_spend_usd, 0), 2) AS monthly_mer
FROM monthly_channel mc
JOIN monthly_totals mt
    ON mc.month_start = mt.month_start
ORDER BY mc.month_start, mc.channel_clean
