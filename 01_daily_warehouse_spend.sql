-- 01 Daily compute spend by warehouse (read-only)
-- Answers: what did each warehouse cost per day, compute vs cloud services?
-- Note: cloud services shown here are before the daily 10% billing adjustment.
-- ---------- Parameters (edit) ----------
SET credit_price = 3.00;      -- your contracted price per credit, in your billing currency
SET lookback_days = 30;

SELECT TO_DATE(start_time)                         AS usage_date,
       warehouse_name,
       ROUND(SUM(credits_used_compute), 4)         AS compute_credits,
       ROUND(SUM(credits_used_cloud_services), 4)  AS cloud_services_credits,
       ROUND(SUM(credits_used_compute) * $credit_price, 2) AS compute_cost
FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY
WHERE start_time >= DATEADD('DAY', -$lookback_days, CURRENT_DATE())
GROUP BY 1, 2
ORDER BY usage_date DESC, compute_cost DESC;
