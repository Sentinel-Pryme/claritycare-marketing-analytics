-- Staging: Web clickstream events
-- Normalizes mixed-case UTMs, recovers May+ Meta mobile UTM leaks via landing page,
-- and flags duplicate booking_confirmed reloads within 60 seconds per user.

WITH normalized_events AS (
    SELECT
        event_id,
        user_pseudo_id,
        session_id,
        CAST(event_timestamp AS TIMESTAMP) AS event_timestamp,
        CAST(CAST(event_timestamp AS TIMESTAMP) AS DATE) AS event_date,
        LOWER(TRIM(event_name)) AS event_name,
        LOWER(TRIM(device_type)) AS device_type,
        TRIM(browser) AS browser,
        UPPER(TRIM(us_state)) AS us_state,
        utm_source AS utm_source_raw,
        utm_medium AS utm_medium_raw,
        utm_campaign AS utm_campaign_raw,
        LOWER(TRIM(utm_source)) AS utm_source_norm,
        LOWER(TRIM(utm_medium)) AS utm_medium_norm,
        LOWER(TRIM(utm_campaign)) AS utm_campaign_norm,
        TRIM(landing_page) AS landing_page,
        (
            (utm_source IS NOT NULL AND utm_source != LOWER(utm_source))
            OR (utm_medium IS NOT NULL AND utm_medium != LOWER(utm_medium))
        ) AS had_utm_casing_issue,
        (
            CAST(event_timestamp AS TIMESTAMP) >= TIMESTAMP '2026-05-01 00:00:00'
            AND LOWER(TRIM(device_type)) IN ('mobile_ios', 'mobile_android')
            AND TRIM(landing_page) IN ('/lp/meta-anxiety-quiz', '/lp/meta-adhd-care')
            AND utm_source IS NULL
        ) AS is_may_meta_utm_leak
    FROM raw_web_events
),

channel_mapped AS (
    SELECT
        *,
        CASE
            WHEN utm_source_norm = 'meta'
                AND (landing_page LIKE '%retargeting%' OR landing_page LIKE '%resume%')
                THEN 'meta_retargeting'
            WHEN utm_source_norm = 'meta'
                OR landing_page IN ('/lp/meta-anxiety-quiz', '/lp/meta-adhd-care')
                THEN 'meta_prospecting'
            WHEN utm_source_norm = 'google'
                AND utm_medium_norm = 'cpc'
                AND landing_page IN ('/', '/lp/brand-psychiatry')
                THEN 'google_search_brand'
            WHEN utm_source_norm = 'google' AND utm_medium_norm = 'cpc'
                THEN 'google_search_nonbrand'
            WHEN utm_source_norm = 'tiktok'
                THEN 'tiktok_broad'
            WHEN utm_source_norm = 'bing'
                THEN 'bing_search'
            WHEN utm_source_norm = 'google' AND utm_medium_norm = 'organic'
                THEN 'organic_seo'
            WHEN utm_source_norm = '(direct)'
                THEN 'direct'
            WHEN utm_source_norm = 'referral'
                THEN 'referral'
            ELSE 'unattributed'
        END AS channel_clean,
        LAG(event_timestamp) OVER (
            PARTITION BY user_pseudo_id, event_name
            ORDER BY event_timestamp, event_id
        ) AS prev_same_event_ts
    FROM normalized_events
)

SELECT
    event_id,
    user_pseudo_id,
    session_id,
    event_timestamp,
    event_date,
    CAST(DATE_TRUNC('month', event_date) AS DATE) AS month_start,
    event_name,
    device_type,
    browser,
    us_state,
    utm_source_raw,
    utm_medium_raw,
    utm_campaign_raw,
    utm_source_norm,
    utm_medium_norm,
    utm_campaign_norm,
    landing_page,
    channel_clean,
    had_utm_casing_issue,
    is_may_meta_utm_leak,
    (utm_source_raw IS NULL AND channel_clean = 'meta_prospecting') AS utm_recovered_flag,
    (
        event_name = 'booking_confirmed'
        AND prev_same_event_ts IS NOT NULL
        AND (EPOCH(event_timestamp) - EPOCH(prev_same_event_ts)) <= 60
    ) AS is_duplicate_booking_event
FROM channel_mapped
ORDER BY event_id
