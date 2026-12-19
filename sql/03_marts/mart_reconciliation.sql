-- Mart: Daily & channel conversion reconciliation bridge
-- Compares Platform-Reported Conversions vs. Raw Web Bookings vs.
-- Deduplicated Web Bookings vs. CRM Total Bookings vs. CRM Completed Visits.

SELECT
    date,
    month_start,
    quarter_label,
    channel_clean,
    is_paid_channel,
    spend_usd,
    platform_reported_conversions,
    raw_web_bookings,
    dedup_web_bookings,
    duplicate_web_bookings AS duplicate_web_bookings_removed,
    crm_bookings,
    completed_visits,
    (crm_bookings - dedup_web_bookings) AS hipaa_pixel_loss_bookings,
    (platform_reported_conversions - crm_bookings) AS platform_over_reporting_gap,
    (platform_reported_conversions - completed_visits) AS platform_vs_completed_gap
FROM int_daily_channel_bridge
ORDER BY date, channel_clean
