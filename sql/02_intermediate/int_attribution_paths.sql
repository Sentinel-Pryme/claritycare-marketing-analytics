-- Intermediate: Multi-touch user attribution weights (converted journeys)
-- Computes Last-Touch, First-Touch, Linear, and 7-day half-life Time-Decay weights
-- so every converted user's weights sum to exactly 1.0 per model.

WITH converted_touches AS (
    SELECT
        touchpoint_id,
        user_pseudo_id,
        touchpoint_timestamp,
        touchpoint_position,
        channel_clean,
        campaign_id,
        total_touchpoints,
        last_touch_timestamp,
        FIRST_VALUE(channel_clean) OVER (
            PARTITION BY user_pseudo_id
            ORDER BY touchpoint_position ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        ) AS first_touch_channel,
        LAST_VALUE(channel_clean) OVER (
            PARTITION BY user_pseudo_id
            ORDER BY touchpoint_position ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        ) AS last_touch_channel,
        STRING_AGG(channel_clean, ' > ') OVER (
            PARTITION BY user_pseudo_id
            ORDER BY touchpoint_position ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        ) AS touchpoint_path,
        -- 7-day half-life decay weight prior to per-user normalization
        POWER(0.5, GREATEST(0.0, (EPOCH(last_touch_timestamp) - EPOCH(touchpoint_timestamp)) / (7.0 * 86400.0))) AS raw_decay_weight
    FROM stg_touchpoints
    WHERE user_converted_flag = 1
),

normalized_weights AS (
    SELECT
        *,
        SUM(raw_decay_weight) OVER (PARTITION BY user_pseudo_id) AS sum_decay_weight
    FROM converted_touches
)

SELECT
    touchpoint_id,
    user_pseudo_id,
    touchpoint_timestamp,
    touchpoint_position,
    total_touchpoints,
    channel_clean,
    campaign_id,
    first_touch_channel,
    last_touch_channel,
    touchpoint_path,
    CASE WHEN touchpoint_position = total_touchpoints THEN 1.0 ELSE 0.0 END AS w_last_touch,
    CASE WHEN touchpoint_position = 1 THEN 1.0 ELSE 0.0 END AS w_first_touch,
    1.0 / CAST(total_touchpoints AS DOUBLE) AS w_linear,
    raw_decay_weight / NULLIF(sum_decay_weight, 0.0) AS w_time_decay
FROM normalized_weights
ORDER BY touchpoint_id
