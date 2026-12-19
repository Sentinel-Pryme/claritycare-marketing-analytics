-- Mart: Q3 A/B/n Experiment Readout (User-level grain)
-- Links 45,000 exposed users to post-assignment deduplicated web bookings and CRM clinical/90d revenue guardrails.

WITH user_web_booking AS (
    SELECT
        e.user_pseudo_id,
        MAX(CASE WHEN w.event_name = 'booking_confirmed' AND NOT w.is_duplicate_booking_event THEN 1 ELSE 0 END) AS web_booking_flag,
        MAX(CASE WHEN w.event_name = 'pricing_view' THEN 1 ELSE 0 END) AS reached_pricing_flag,
        MAX(CASE WHEN w.event_name = 'slot_selected' THEN 1 ELSE 0 END) AS reached_slot_flag
    FROM stg_experiment_assignments e
    JOIN stg_web_events w
        ON e.user_pseudo_id = w.user_pseudo_id
       AND w.event_timestamp >= e.assigned_at
    GROUP BY 1
)

SELECT
    e.user_pseudo_id,
    e.experiment_id,
    e.variant,
    e.assigned_at,
    e.assigned_date,
    e.device_type,
    e.channel_clean,
    COALESCE(w.reached_pricing_flag, 0) AS reached_pricing_flag,
    COALESCE(w.reached_slot_flag, 0) AS reached_slot_flag,
    COALESCE(w.web_booking_flag, 0) AS web_booking_flag,
    CASE WHEN c.patient_id IS NOT NULL THEN 1 ELSE 0 END AS crm_booking_flag,
    c.patient_id,
    c.first_visit_status,
    COALESCE(c.is_completed_visit, 0) AS is_completed_visit,
    COALESCE(c.is_no_show, 0) AS is_no_show,
    COALESCE(c.is_canceled, 0) AS is_canceled,
    c.plan_type,
    CAST(COALESCE(c.initial_eval_fee_usd, 0.00) AS DECIMAL(12, 2)) AS initial_eval_fee_usd,
    COALESCE(c.retained_60d_flag, 0) AS retained_60d_flag,
    CAST(COALESCE(c.revenue_90d_usd, 0.00) AS DECIMAL(12, 2)) AS revenue_90d_usd
FROM stg_experiment_assignments e
LEFT JOIN user_web_booking w
    ON e.user_pseudo_id = w.user_pseudo_id
LEFT JOIN stg_patients_crm c
    ON e.user_pseudo_id = c.user_pseudo_id
ORDER BY e.user_pseudo_id
