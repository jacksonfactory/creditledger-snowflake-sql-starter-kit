-- 02 Idle / waste check per warehouse (read-only)
-- Answers: how much of each warehouse's compute was idle (paid but no query running)?
-- Standard warehouses: idle = CREDITS_USED_COMPUTE - CREDITS_ATTRIBUTED_COMPUTE_QUERIES (Snowflake's method).
-- Adaptive Warehouses are billed per query (no idle billing); their attributed column is NULL or 0,
-- so for Adaptive hours query credits = metered compute and idle = 0.
-- Detection: QUERY_HISTORY.WAREHOUSE_SIZE = 'ADAPTIVE', plus any hour present in
-- QUERY_METERING_HISTORY (Adaptive-only). QUERY_HISTORY.WAREHOUSE_SIZE can be NULL on Adaptive queries.
-- If QUERY_METERING_HISTORY is unavailable, delete that UNION ALL branch.
-- ---------- Parameters (edit) ----------
SET credit_price = 3.00;      -- your contracted price per credit, in your billing currency
SET lookback_days = 30;
SET exclude_recent_hours = 6;  -- skip latest hours: attribution lags up to 6 h

WITH type_signals AS (
  SELECT warehouse_name, DATE_TRUNC('HOUR', start_time) AS usage_hour,
         IFF(UPPER(warehouse_size) = 'ADAPTIVE', 'ADAPTIVE', 'STANDARD') AS signal
  FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
  WHERE start_time >= DATEADD('DAY', -$lookback_days - 1, CURRENT_DATE())
    AND warehouse_name IS NOT NULL AND warehouse_size IS NOT NULL
  UNION ALL
  SELECT warehouse_name, DATE_TRUNC('HOUR', query_metering_hour) AS usage_hour, 'ADAPTIVE' AS signal
  FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_METERING_HISTORY
  WHERE query_metering_hour >= DATEADD('DAY', -$lookback_days - 1, CURRENT_DATE())
    AND warehouse_name IS NOT NULL
),
qh_hours AS (  -- known type per warehouse-hour from queries that ran in it
  SELECT warehouse_name, usage_hour,
         IFF(BOOLOR_AGG(signal = 'ADAPTIVE'), 'ADAPTIVE', 'STANDARD') AS hour_type
  FROM type_signals
  GROUP BY 1, 2
),
m AS (
  SELECT wm.warehouse_name, wm.start_time, wm.credits_used_compute,
         wm.credits_attributed_compute_queries, h.hour_type
  FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY wm
  LEFT JOIN qh_hours h
    ON h.warehouse_name = wm.warehouse_name AND h.usage_hour = DATE_TRUNC('HOUR', wm.start_time)
  WHERE wm.start_time >= DATEADD('DAY', -$lookback_days, CURRENT_DATE())
    AND wm.end_time <= DATEADD('HOUR', -$exclude_recent_hours, CURRENT_TIMESTAMP())
),
typed AS (  -- hours without queries inherit the nearest earlier known type, else the next later one
  SELECT m.*,
         COALESCE(hour_type,
                  LAG(hour_type) IGNORE NULLS OVER (PARTITION BY warehouse_name ORDER BY start_time),
                  LEAD(hour_type) IGNORE NULLS OVER (PARTITION BY warehouse_name ORDER BY start_time),
                  'STANDARD') AS wh_type
  FROM m
),
hours AS (
  SELECT warehouse_name, wh_type, credits_used_compute AS compute_credits,
         IFF(wh_type = 'ADAPTIVE', credits_used_compute, credits_attributed_compute_queries) AS query_credits
  FROM typed
)
SELECT warehouse_name,
       CASE WHEN COUNT(DISTINCT wh_type) > 1 THEN 'MIXED' ELSE MAX(wh_type) END AS warehouse_type,
       ROUND(SUM(compute_credits), 2) AS compute_credits,
       ROUND(SUM(query_credits), 2) AS query_credits,
       ROUND(SUM(compute_credits) - SUM(query_credits), 2) AS idle_credits,
       ROUND(100 * (SUM(compute_credits) - SUM(query_credits))
             / NULLIF(SUM(compute_credits), 0), 1) AS idle_pct,
       ROUND((SUM(compute_credits) - SUM(query_credits)) * $credit_price, 2) AS idle_cost,
       CASE WHEN COUNT(DISTINCT wh_type) > 1 THEN 'MIXED: converted in window; adaptive hours counted as no idle'
            WHEN MAX(wh_type) = 'ADAPTIVE' THEN 'ADAPTIVE: billed per query, no idle'
            WHEN COUNT(query_credits) = 0 THEN 'NO ATTRIBUTION DATA (too recent?)' END AS note
FROM hours
GROUP BY warehouse_name
ORDER BY idle_cost DESC NULLS LAST;
