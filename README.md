# CreditLedger — Snowflake FinOps & Chargeback SQL Starter Kit

*FinOps & Chargeback for Snowflake* · by **Jackson Factory**

**[Download the packaged ZIP or preview the upcoming 100% self-serve Snowflake Native App →](https://creditledger.apps.grok.bot?utm_source=github&utm_medium=readme&utm_campaign=starter_kit)**

Five strictly read-only queries against `SNOWFLAKE.ACCOUNT_USAGE` to see where Snowflake compute goes, how much is idle, and how to charge it back to cost centers in a way that reconciles to the metered bill.

The kit is free, runs entirely inside your own Snowflake account from a Snowsight worksheet, and needs no sales call or demo.

## Required privileges
A role with access to the shared SNOWFLAKE database, e.g.:
```sql
GRANT IMPORTED PRIVILEGES ON DATABASE SNOWFLAKE TO ROLE finops_reader;
```
(Alternatively the SNOWFLAKE database roles USAGE_VIEWER / GOVERNANCE_VIEWER.) Plus a small warehouse to run the queries. Nothing is created or modified.

## How to run
1. Open a Snowsight SQL worksheet, choose the role and a warehouse.
2. Edit the `SET` parameters at the top (`credit_price`, period, lookback).
3. In 03–05, replace the **EXAMPLE** rows in `mapping_rules` with your own warehouse/role/user/query-tag → cost center rules. Objects carrying a `COST_CENTER` tag are picked up automatically.
4. Run all statements in the file (the SETs must run first).

Account Usage data lags up to a few hours (attribution up to ~8 h); the default period is the last full month.

## What each query answers
| File | Question |
|---|---|
| 01_daily_warehouse_spend.sql | What did each warehouse cost per day (compute and cloud services)? |
| 02_idle_waste_check.sql | How much compute was paid for while no query was running? |
| 03_chargeback_allocation.sql | How much does each cost center owe, idle time included? |
| 04_unallocated_spend.sql | Which users/roles/warehouses are not mapped yet? |
| 05_month_end_chargeback_export.sql | A CSV-ready month-end export with a reconciliation check line. |

## How allocation works
- Source of truth: `WAREHOUSE_METERING_HISTORY.CREDITS_USED_COMPUTE` (includes idle).
- `QUERY_ATTRIBUTION_HISTORY` excludes idle time, so each cost center's share of active credits is used to spread **all** metered credits of that warehouse-day, idle included.
- Adaptive Warehouses (detected via `QUERY_HISTORY.WAREHOUSE_SIZE = 'ADAPTIVE'` and via hours present in `QUERY_METERING_HISTORY`) are billed per query and have no `QUERY_ATTRIBUTION_HISTORY` rows. 03–05 weight their queries with `QUERY_METERING_HISTORY.CREDITS_USED_COMPUTE`, summed per `QUERY_ID` (a query can span several metering hours). Query execution time remains the last fallback weight.
- 02 reports Adaptive hours with 0 idle (query credits = metered compute), adds `WAREHOUSE_TYPE` (STANDARD / ADAPTIVE / MIXED if converted in the window), and skips the latest 6 hours (`exclude_recent_hours`) so lagging attribution is not shown as idle. Hours with no queries inherit the warehouse's nearest known type.
- Snowflake's Account Usage view list marks `QUERY_METERING_HISTORY` as available to all accounts. The view's own page says it is available to Adaptive Compute (Enterprise Edition or higher). If 03–05 fail on that view, replace the `qm` CTE with the one-line stub given in the file comment. 02 also uses this view to detect Adaptive hours; if it fails there, remove the `QUERY_METERING_HISTORY` branch of `type_signals`.
- Warehouse-days with credits but no queries become `UNALLOCATED (NO QUERIES)`, so totals still reconcile.

## Tested
Run end-to-end on a Snowflake trial account (Enterprise, AWS Stockholm) in December 2026, including Adaptive Warehouses; month-end reconciliation difference was 0.

## Limits
Covers warehouse compute only: storage, serverless features, AI services and the cloud-services billing adjustment are not allocated. Credit price is a flat parameter; use `ORGANIZATION_USAGE` for billed currency amounts. Large accounts: QUERY_HISTORY scans can be heavy; narrow the period first.

## Preview: Upcoming CreditLedger Native App
The free SQL kit is available now. The upcoming CreditLedger Snowflake Native App is planned to add a UI on the same logic, maintained mapping rules with an unallocated queue, and ERP/GL export templates. The screens below are mockups of that app. *(Example data — not real customer results)*

### 1. Spend & Idle Waste Overview
Monthly compute, active vs. idle by warehouse (`STANDARD` / `ADAPTIVE`), and flagged idle-waste candidates.

![Spend & Idle Waste Overview — example data, not real customer results](assets/dashboard-tab1-spend-idle.png)

*Spend & Idle Waste Overview. (Example data — not real customer results)*

### 2. Cost-Center Chargeback Matrix
Allocated credits and cost per cost center, with idle credits spread in proportion to each cost center's active share, and a `Reconciled: 0.00 variance` check against `WAREHOUSE_METERING_HISTORY`.

![Cost-Center Chargeback Matrix — example data, not real customer results](assets/dashboard-tab2-chargeback.png)

*Cost-Center Chargeback Matrix. (Example data — not real customer results)*

### 3. Unallocated Queue & Month-End ERP Export
Unmapped roles, users, query tags and warehouses to fix before month-end, plus a preview of the ERP/GL CSV export with a reconciliation check line.

![Unallocated Queue & Month-End ERP Export — example data, not real customer results](assets/dashboard-tab3-erp-export.png)

*Unallocated Queue & Month-End ERP Export. (Example data — not real customer results)*

## Free starter vs. a future app
This starter kit is free. A future chargeback app built on the same logic would add a UI, maintained mapping rules with an unallocated queue, and ERP/GL export templates (currency, fiscal year, column names).

**[Get the packaged ZIP and follow the upcoming 100% self-serve Snowflake Native App →](https://creditledger.apps.grok.bot?utm_source=github&utm_medium=readme&utm_campaign=starter_kit)**

## License
MIT License. Copyright (c) 2026 Jackson Factory. See [LICENSE](LICENSE).

---

CreditLedger — FinOps & Chargeback for Snowflake · by Jackson Factory  
*Independent product by Jackson Factory, not affiliated with Snowflake Inc.*
