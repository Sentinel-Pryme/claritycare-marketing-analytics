-- Mart: Web Funnel Conversion & Step Latency
-- Segmented by channel_clean, device_type, landing_page, and us_state.

SELECT
    channel_clean,
    device_type,
    landing_page,
    us_state,
    SUM(reached_page_view) AS sessions,
    SUM(reached_quiz_start) AS quiz_starts,
    SUM(reached_quiz_step_2) AS quiz_step_2s,
    SUM(reached_pricing_view) AS pricing_views,
    SUM(reached_slot_selected) AS slot_selecteds,
    SUM(reached_booking_confirmed) AS booking_confirmeds,
    ROUND(1.0 * SUM(reached_quiz_start) / NULLIF(SUM(reached_page_view), 0), 4) AS cvr_pv_to_quiz,
    ROUND(1.0 * SUM(reached_quiz_step_2) / NULLIF(SUM(reached_quiz_start), 0), 4) AS cvr_quiz_to_step2,
    ROUND(1.0 * SUM(reached_pricing_view) / NULLIF(SUM(reached_quiz_step_2), 0), 4) AS cvr_step2_to_pricing,
    ROUND(1.0 * SUM(reached_slot_selected) / NULLIF(SUM(reached_pricing_view), 0), 4) AS cvr_pricing_to_slot,
    ROUND(1.0 - (1.0 * SUM(reached_slot_selected) / NULLIF(SUM(reached_pricing_view), 0)), 4) AS pricing_to_slot_dropoff_rate,
    ROUND(1.0 * SUM(reached_booking_confirmed) / NULLIF(SUM(reached_slot_selected), 0), 4) AS cvr_slot_to_booking,
    ROUND(1.0 * SUM(reached_booking_confirmed) / NULLIF(SUM(reached_page_view), 0), 4) AS cvr_overall_web,
    MEDIAN(sec_pv_to_quiz) AS median_sec_pv_to_quiz,
    MEDIAN(sec_quiz_to_step2) AS median_sec_quiz_to_step2,
    MEDIAN(sec_step2_to_pricing) AS median_sec_step2_to_pricing,
    MEDIAN(sec_pricing_to_slot) AS median_sec_pricing_to_slot,
    MEDIAN(sec_slot_to_booking) AS median_sec_slot_to_booking
FROM int_funnel_sessions
GROUP BY 1, 2, 3, 4
ORDER BY sessions DESC, channel_clean, device_type, landing_page, us_state
