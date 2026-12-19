-- Staging: Multi-touch marketing touchpoints log
-- Grain: 1 row per touchpoint_id

SELECT
    touchpoint_id,
    user_pseudo_id,
    CAST(touchpoint_timestamp AS TIMESTAMP) AS touchpoint_timestamp,
    CAST(touchpoint_position AS INTEGER) AS touchpoint_position,
    LOWER(TRIM(channel_clean)) AS channel_clean,
    TRIM(campaign_id) AS campaign_id,
    CAST(converted_flag AS INTEGER) AS converted_flag,
    MAX(CAST(converted_flag AS INTEGER)) OVER (PARTITION BY user_pseudo_id) AS user_converted_flag,
    COUNT(*) OVER (PARTITION BY user_pseudo_id) AS total_touchpoints,
    MAX(CAST(touchpoint_timestamp AS TIMESTAMP)) OVER (PARTITION BY user_pseudo_id) AS last_touch_timestamp
FROM raw_touchpoints_log
ORDER BY touchpoint_id
