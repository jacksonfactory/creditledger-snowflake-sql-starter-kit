-- 05 Month-end chargeback export + reconciliation (read-only)
-- Answers: a finance-ready line per cost center and warehouse that sums exactly to metered compute.
-- Export the result to CSV from Snowsight. Rename columns to your ERP's (GL account, cost centre...).
-- ---------- Parameters (edit) ----------
SET credit_price = 3.00;      -- your contracted price per credit, in your billing currency
SET period_start = DATE_TRUNC('MONTH', DATEADD('MONTH', -1, CURRENT_DATE()))::DATE; -- inclusive
SET period_end   = DATE_TRUNC('MONTH', CURRENT_DATE())::DATE;                        -- exclusive
SET gl_account = '6540';      -- EXAMPLE expense account for cloud/data platform costs

WITH
-- ---------- Cost-center mapping (EDIT THESE EXAMPLE ROWS) ----------
-- match_type: QUERY_TAG | USER | ROLE | WAREHOUSE. Lower priority number wins.
-- Objects tagged with a COST_CENTER tag (warehouse/user/role) are picked up automatically
-- below the explicit rules. Anything unmatched becomes 'UNALLOCATED'.
mapping_rules (match_type, match_value, cost_center, priority) AS (
  SELECT * FROM VALUES
    ('QUERY_TAG', 'EXAMPLE_FINANCE_DBT', 'CC-EXAMPLE-FINANCE',   1),  -- EXAMPLE ROW
    ('USER',      'EXAMPLE_POWERBI_SVC', 'CC-EXAMPLE-BI',        2),  -- EXAMPLE ROW
    ('ROLE',      'EXAMPLE_MKT_ANALYST', 'CC-EXAMPLE-MARKETING', 3),  -- EXAMPLE ROW
    ('WAREHOUSE', 'EXAMPLE_ETL_WH',      'CC-EXAMPLE-DATA-PLATFORM', 4) -- EXAMPLE ROW
),
tag_rules AS (  -- COST_CENTER object tags, change tag name if yours differs
  SELECT domain AS match_type, object_name AS match_value, tag_value AS cost_center,
         CASE domain WHEN 'USER' THEN 5 WHEN 'ROLE' THEN 6 ELSE 7 END AS priority
  FROM SNOWFLAKE.ACCOUNT_USAGE.TAG_REFERENCES
  WHERE object_deleted IS NULL
    AND UPPER(tag_name) = 'COST_CENTER'
    AND domain IN ('WAREHOUSE', 'USER', 'ROLE')
),
all_rules AS (
  SELECT UPPER(match_type) match_type, UPPER(match_value) match_value, cost_center, priority FROM mapping_rules
  UNION ALL
  SELECT UPPER(match_type), UPPER(match_value), cost_center, priority FROM tag_rules
),
-- ---------- Core allocation (no edits needed) ----------
-- 1) Metered warehouse compute per warehouse per day (source of truth, includes idle time).
metered AS (
  SELECT warehouse_name, TO_DATE(start_time) AS usage_date,
         SUM(credits_used_compute) AS metered_credits
  FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY
  WHERE start_time >= $period_start AND start_time < $period_end
  GROUP BY 1, 2
),
-- 2a) Adaptive Warehouses: QUERY_ATTRIBUTION_HISTORY has no rows for them; per-query credits
--     live in QUERY_METERING_HISTORY (one row per query per metering hour -> aggregated per query_id).
--     Each row is the query's own credits (child queries of a CALL have their own query_id), so
--     summing per query_id does not double-count parent/child.
--     STANDARD EDITION: if this view does not exist on your account, replace this CTE with:
--     qm AS (SELECT NULL::VARCHAR AS query_id, NULL::FLOAT AS adaptive_credits WHERE FALSE),
qm AS (
  SELECT query_id, SUM(credits_used_compute) AS adaptive_credits
  FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_METERING_HISTORY
  WHERE query_start_time >= DATEADD('DAY', -1, $period_start) AND query_start_time < $period_end
  GROUP BY query_id
),
-- 2) Query-level weights. QUERY_ATTRIBUTION_HISTORY (standard) excludes idle time;
--    Adaptive queries use QUERY_METERING_HISTORY; EXECUTION_TIME is the last fallback weight.
q AS (
  SELECT qh.query_id, qh.warehouse_name, TO_DATE(qh.start_time) AS usage_date,
         qh.user_name, qh.role_name, qh.query_tag,
         COALESCE(qa.credits_attributed_compute, qm.adaptive_credits) AS attr_credits, -- standard: attribution; adaptive: metering
         qh.execution_time             AS exec_ms
  FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY qh
  LEFT JOIN SNOWFLAKE.ACCOUNT_USAGE.QUERY_ATTRIBUTION_HISTORY qa ON qa.query_id = qh.query_id
  LEFT JOIN qm ON qm.query_id = qh.query_id
  WHERE qh.start_time >= $period_start AND qh.start_time < $period_end
    AND qh.warehouse_name IS NOT NULL
),
-- 3) Resolve each query to one cost center (best-priority matching rule).
q_cc AS (
  SELECT q.*, COALESCE(r.cost_center, 'UNALLOCATED') AS cost_center
  FROM q
  LEFT JOIN all_rules r
    ON (r.match_type = 'QUERY_TAG' AND r.match_value = UPPER(q.query_tag))
    OR (r.match_type = 'USER'      AND r.match_value = UPPER(q.user_name))
    OR (r.match_type = 'ROLE'      AND r.match_value = UPPER(q.role_name))
    OR (r.match_type = 'WAREHOUSE' AND r.match_value = UPPER(q.warehouse_name))
  QUALIFY ROW_NUMBER() OVER (PARTITION BY q.query_id ORDER BY r.priority NULLS LAST) = 1
),
-- 4) Per warehouse-day: use attributed credits if any exist, else execution time.
wd AS (
  SELECT warehouse_name, usage_date,
         SUM(COALESCE(attr_credits, 0)) AS sum_attr, SUM(COALESCE(exec_ms, 0)) AS sum_exec
  FROM q_cc GROUP BY 1, 2
),
weights AS (
  SELECT c.warehouse_name, c.usage_date, c.cost_center, c.user_name, c.role_name,
         SUM(COALESCE(c.attr_credits, 0)) AS active_credits,
         SUM(CASE WHEN wd.sum_attr > 0 THEN COALESCE(c.attr_credits, 0) / wd.sum_attr
                  WHEN wd.sum_exec > 0 THEN COALESCE(c.exec_ms, 0) / wd.sum_exec
                  ELSE 0 END) AS share
  FROM q_cc c JOIN wd USING (warehouse_name, usage_date)
  GROUP BY 1, 2, 3, 4, 5
),
-- 5) Spread 100% of metered credits (active + idle) by share. Warehouse-days with
--    metered credits but no queries go to 'UNALLOCATED (NO QUERIES)' so totals reconcile.
allocated AS (
  SELECT m.warehouse_name, m.usage_date,
         COALESCE(w.cost_center, 'UNALLOCATED (NO QUERIES)') AS cost_center,
         w.user_name, w.role_name,
         COALESCE(w.active_credits, 0) AS active_credits,
         m.metered_credits * COALESCE(w.share, 1) AS allocated_credits
  FROM metered m
  LEFT JOIN weights w ON w.warehouse_name = m.warehouse_name AND w.usage_date = m.usage_date
),
export AS (
  SELECT TO_CHAR($period_start, 'YYYY-MM') AS period, $gl_account AS gl_account,
         cost_center, warehouse_name,
         ROUND(SUM(allocated_credits), 4) AS credits,
         ROUND(SUM(allocated_credits) * $credit_price, 2) AS amount
  FROM allocated GROUP BY 1, 2, 3, 4
)
SELECT period, gl_account, cost_center, warehouse_name, credits, amount, NULL AS check_note FROM export
UNION ALL
-- Reconciliation line: difference should be ~0 (rounding only).
SELECT TO_CHAR($period_start, 'YYYY-MM'), 'CHECK', 'RECONCILIATION', 'ALL WAREHOUSES',
       ROUND((SELECT SUM(credits) FROM export) - (SELECT SUM(metered_credits) FROM metered), 4),
       NULL, 'export credits minus WAREHOUSE_METERING_HISTORY compute credits'
ORDER BY 3, 4;
