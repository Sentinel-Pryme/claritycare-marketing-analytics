-- Staging: Ad platform daily spend & reported conversions
-- Grain: date x channel x campaign_id x ad_group x us_region

WITH source_spend AS (
    SELECT
        CAST(date AS DATE) AS date,
        LOWER(TRIM(channel)) AS channel_clean,
        TRIM(campaign_id) AS campaign_id,
        TRIM(ad_group) AS ad_group,
        TRIM(us_region) AS us_region,
        CAST(impressions AS BIGINT) AS impressions,
        CAST(clicks AS BIGINT) AS clicks,
        CAST(spend_usd AS DECIMAL(12, 2)) AS spend_usd,
        CAST(platform_reported_conversions AS BIGINT) AS platform_reported_conversions
    FROM raw_ad_platform_daily_spend
)

SELECT
    date,
    CAST(DATE_TRUNC('month', date) AS DATE) AS month_start,
    CAST(DATE_TRUNC('week', date) AS DATE) AS week_start,
    'Q' || CAST(EXTRACT(QUARTER FROM date) AS VARCHAR) AS quarter_label,
    channel_clean,
    CASE
        WHEN channel_clean LIKE 'meta_%' THEN 'Meta'
        WHEN channel_clean LIKE 'google_%' THEN 'Google'
        WHEN channel_clean LIKE 'tiktok_%' THEN 'TikTok'
        WHEN channel_clean LIKE 'bing_%' THEN 'Bing'
        ELSE 'Other'
    END AS platform_group,
    TRUE AS is_paid_channel,
    campaign_id,
    ad_group,
    us_region,
    impressions,
    clicks,
    spend_usd,
    platform_reported_conversions
FROM source_spend
ORDER BY date, channel_clean, campaign_id, ad_group, us_region
