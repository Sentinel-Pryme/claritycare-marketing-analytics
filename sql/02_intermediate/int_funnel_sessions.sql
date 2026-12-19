-- Intermediate: Ordered sequential web funnel at session grain
-- Uses chained window functions (LAG / LEAD / conditional MIN OVER) to enforce
-- strictly monotonic sequential timestamp progression per session_id even on dirty logs.

WITH ordered_events AS (
    SELECT
        session_id,
        user_pseudo_id,
        event_date,
        month_start,
        channel_clean,
        device_type,
        browser,
        us_state,
        landing_page,
        event_name,
        event_timestamp,
        LAG(event_name) OVER (
            PARTITION BY session_id
            ORDER BY event_timestamp ASC, event_id ASC
        ) AS prev_event_name,
        LAG(event_timestamp) OVER (
            PARTITION BY session_id
            ORDER BY event_timestamp ASC, event_id ASC
        ) AS prev_event_ts,
        LEAD(event_name) OVER (
            PARTITION BY session_id
            ORDER BY event_timestamp ASC, event_id ASC
        ) AS next_event_name,
        MIN(CASE WHEN event_name = 'page_view' THEN event_timestamp END) OVER (
            PARTITION BY session_id
        ) AS ts_page_view
    FROM stg_web_events
    WHERE NOT is_duplicate_booking_event
),

chained_step_2 AS (
    SELECT
        *,
        MIN(CASE WHEN event_name = 'quiz_start' AND event_timestamp >= ts_page_view THEN event_timestamp END) OVER (
            PARTITION BY session_id
        ) AS ts_quiz_start
    FROM ordered_events
),

chained_step_3 AS (
    SELECT
        *,
        MIN(CASE WHEN event_name = 'quiz_step_2' AND event_timestamp >= ts_quiz_start THEN event_timestamp END) OVER (
            PARTITION BY session_id
        ) AS ts_quiz_step_2
    FROM chained_step_2
),

chained_step_4 AS (
    SELECT
        *,
        MIN(CASE WHEN event_name = 'pricing_view' AND event_timestamp >= ts_quiz_step_2 THEN event_timestamp END) OVER (
            PARTITION BY session_id
        ) AS ts_pricing_view
    FROM chained_step_3
),

chained_step_5 AS (
    SELECT
        *,
        MIN(CASE WHEN event_name = 'slot_selected' AND event_timestamp >= ts_pricing_view THEN event_timestamp END) OVER (
            PARTITION BY session_id
        ) AS ts_slot_selected
    FROM chained_step_4
),

session_timestamps AS (
    SELECT
        session_id,
        MIN(user_pseudo_id) AS user_pseudo_id,
        MIN(event_date) AS session_date,
        MIN(month_start) AS month_start,
        ARG_MIN(channel_clean, event_timestamp) AS channel_clean,
        ARG_MIN(device_type, event_timestamp) AS device_type,
        ARG_MIN(browser, event_timestamp) AS browser,
        ARG_MIN(us_state, event_timestamp) AS us_state,
        ARG_MIN(landing_page, event_timestamp) AS landing_page,
        MAX(ts_page_view) AS ts_page_view,
        MAX(ts_quiz_start) AS ts_quiz_start,
        MAX(ts_quiz_step_2) AS ts_quiz_step_2,
        MAX(ts_pricing_view) AS ts_pricing_view,
        MAX(ts_slot_selected) AS ts_slot_selected,
        MIN(CASE WHEN event_name = 'booking_confirmed' AND event_timestamp >= ts_slot_selected THEN event_timestamp END) AS ts_booking_confirmed,
        MAX(CASE WHEN event_name = 'booking_confirmed' THEN EPOCH(event_timestamp) - EPOCH(prev_event_ts) END) AS last_step_delta_sec
    FROM chained_step_5
    GROUP BY session_id
),

sequential_flags AS (
    SELECT
        *,
        CASE WHEN ts_page_view IS NOT NULL THEN 1 ELSE 0 END AS reached_page_view,
        CASE WHEN ts_quiz_start IS NOT NULL THEN 1 ELSE 0 END AS reached_quiz_start,
        CASE WHEN ts_quiz_step_2 IS NOT NULL THEN 1 ELSE 0 END AS reached_quiz_step_2,
        CASE WHEN ts_pricing_view IS NOT NULL THEN 1 ELSE 0 END AS reached_pricing_view,
        CASE WHEN ts_slot_selected IS NOT NULL THEN 1 ELSE 0 END AS reached_slot_selected,
        CASE WHEN ts_booking_confirmed IS NOT NULL THEN 1 ELSE 0 END AS reached_booking_confirmed
    FROM session_timestamps
)

SELECT
    session_id,
    user_pseudo_id,
    session_date,
    month_start,
    channel_clean,
    device_type,
    browser,
    us_state,
    landing_page,
    reached_page_view,
    reached_quiz_start,
    reached_quiz_step_2,
    reached_pricing_view,
    reached_slot_selected,
    reached_booking_confirmed,
    CASE WHEN reached_quiz_start = 1 THEN EPOCH(ts_quiz_start) - EPOCH(ts_page_view) END AS sec_pv_to_quiz,
    CASE WHEN reached_quiz_step_2 = 1 THEN EPOCH(ts_quiz_step_2) - EPOCH(ts_quiz_start) END AS sec_quiz_to_step2,
    CASE WHEN reached_pricing_view = 1 THEN EPOCH(ts_pricing_view) - EPOCH(ts_quiz_step_2) END AS sec_step2_to_pricing,
    CASE WHEN reached_slot_selected = 1 THEN EPOCH(ts_slot_selected) - EPOCH(ts_pricing_view) END AS sec_pricing_to_slot,
    CASE WHEN reached_booking_confirmed = 1 THEN EPOCH(ts_booking_confirmed) - EPOCH(ts_slot_selected) END AS sec_slot_to_booking
FROM sequential_flags
ORDER BY session_id
