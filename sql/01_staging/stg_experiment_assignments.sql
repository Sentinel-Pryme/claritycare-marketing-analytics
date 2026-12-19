-- Staging: Q3 A/B/n experiment user assignments
-- Grain: 1 row per user_pseudo_id (45,000 users)

SELECT
    user_pseudo_id,
    TRIM(experiment_id) AS experiment_id,
    LOWER(TRIM(variant)) AS variant,
    CAST(assigned_at AS TIMESTAMP) AS assigned_at,
    CAST(CAST(assigned_at AS TIMESTAMP) AS DATE) AS assigned_date,
    LOWER(TRIM(device_type)) AS device_type,
    LOWER(TRIM(channel_clean)) AS channel_clean
FROM raw_experiment_assignments
ORDER BY user_pseudo_id
