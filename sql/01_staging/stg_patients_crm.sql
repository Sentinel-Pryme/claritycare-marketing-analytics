-- Staging: Patient CRM bookings & 90-day clinical/revenue outcomes
-- Grain: 1 row per patient_id (and unique user_pseudo_id)

WITH user_first_web AS (
    SELECT
        user_pseudo_id,
        channel_clean,
        device_type,
        browser,
        landing_page,
        ROW_NUMBER() OVER (
            PARTITION BY user_pseudo_id
            ORDER BY event_timestamp ASC, event_id ASC
        ) AS rn
    FROM stg_web_events
),

dedup_user_web AS (
    SELECT
        user_pseudo_id,
        channel_clean,
        device_type,
        browser,
        landing_page
    FROM user_first_web
    WHERE rn = 1
),

crm_cleaned AS (
    SELECT
        c.patient_id,
        c.user_pseudo_id,
        CAST(c.created_at AS TIMESTAMP) AS created_at,
        CAST(CAST(c.created_at AS TIMESTAMP) AS DATE) AS created_date,
        CAST(DATE_TRUNC('month', CAST(CAST(c.created_at AS TIMESTAMP) AS DATE)) AS DATE) AS month_start,
        'Q' || CAST(EXTRACT(QUARTER FROM CAST(CAST(c.created_at AS TIMESTAMP) AS DATE)) AS VARCHAR) AS quarter_label,
        UPPER(TRIM(c.us_state)) AS us_state,
        TRIM(c.acquisition_channel_self_reported) AS acquisition_channel_self_reported,
        LOWER(TRIM(c.first_visit_status)) AS first_visit_status,
        LOWER(TRIM(c.plan_type)) AS plan_type,
        CAST(c.initial_eval_fee_usd AS DECIMAL(12, 2)) AS initial_eval_fee_usd,
        CAST(c.retained_60d_flag AS INTEGER) AS retained_60d_flag,
        CAST(c.revenue_90d_usd AS DECIMAL(12, 2)) AS revenue_90d_usd,
        COALESCE(
            NULLIF(w.channel_clean, 'unattributed'),
            CASE
                WHEN c.acquisition_channel_self_reported = 'Google Search' THEN 'google_search_nonbrand'
                WHEN c.acquisition_channel_self_reported = 'Instagram / Facebook' THEN 'meta_prospecting'
                WHEN c.acquisition_channel_self_reported = 'TikTok' THEN 'tiktok_broad'
                WHEN c.acquisition_channel_self_reported = 'Friend / Doctor Referral' THEN 'referral'
                WHEN c.acquisition_channel_self_reported = 'Web Search / Organic' THEN 'organic_seo'
                ELSE 'direct'
            END
        ) AS channel_clean,
        w.device_type,
        w.browser,
        w.landing_page
    FROM raw_patients_crm c
    LEFT JOIN dedup_user_web w
        ON c.user_pseudo_id = w.user_pseudo_id
)

SELECT
    *,
    CASE
        WHEN channel_clean IN (
            'meta_prospecting', 'meta_retargeting',
            'google_search_nonbrand', 'google_search_brand',
            'tiktok_broad', 'bing_search'
        ) THEN TRUE
        ELSE FALSE
    END AS is_paid_channel,
    CASE WHEN first_visit_status = 'completed' THEN 1 ELSE 0 END AS is_completed_visit,
    CASE WHEN first_visit_status = 'no_show' THEN 1 ELSE 0 END AS is_no_show,
    CASE WHEN first_visit_status = 'canceled' THEN 1 ELSE 0 END AS is_canceled
FROM crm_cleaned
ORDER BY patient_id
