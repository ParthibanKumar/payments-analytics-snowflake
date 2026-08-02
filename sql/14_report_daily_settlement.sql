USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.GOLD;

CREATE OR REPLACE VIEW VW_RPT_DAILY_SETTLEMENT AS
SELECT
    FULL_DATE,
    DAY_NAME,
    IS_WEEKEND,
    TRANSACTION_TYPE,
    CHANNEL,

    COUNT(*)                                                  AS txn_count,
    COUNT(CASE WHEN IS_APPROVED THEN 1 END)                   AS approved_count,

    -- gross value regardless of direction
    SUM(CASE WHEN IS_APPROVED THEN AMOUNT ELSE 0 END)         AS gross_amount,

    -- net position: SIGNED_AMOUNT is negative for outflows
    SUM(CASE WHEN IS_APPROVED THEN SIGNED_AMOUNT ELSE 0 END)  AS net_settlement_amount,

    SUM(CASE WHEN IS_APPROVED AND SIGNED_AMOUNT > 0
             THEN SIGNED_AMOUNT ELSE 0 END)                   AS inflow_amount,
    ABS(SUM(CASE WHEN IS_APPROVED AND SIGNED_AMOUNT < 0
             THEN SIGNED_AMOUNT ELSE 0 END))                  AS outflow_amount,

    ROUND(AVG(CASE WHEN IS_APPROVED THEN AMOUNT END), 2)      AS avg_approved_amount,
    MAX(CASE WHEN IS_APPROVED THEN AMOUNT END)                AS largest_approved_txn

FROM VW_TRANSACTIONS_ENRICHED
GROUP BY 1,2,3,4,5
;



-- Daily net position
SELECT FULL_DATE,
       SUM(txn_count)                        AS txns,
       ROUND(SUM(gross_amount), 2)           AS gross,
       ROUND(SUM(inflow_amount), 2)          AS inflow,
       ROUND(SUM(outflow_amount), 2)         AS outflow,
       ROUND(SUM(net_settlement_amount), 2)  AS net_position
FROM VW_RPT_DAILY_SETTLEMENT
GROUP BY 1
ORDER BY 1 DESC
LIMIT 15;

-- Weekday vs weekend behaviour
SELECT IS_WEEKEND,
       COUNT(DISTINCT FULL_DATE)                            AS days,
       SUM(txn_count)                                       AS txns,
       ROUND(SUM(txn_count) / COUNT(DISTINCT FULL_DATE), 0) AS avg_txns_per_day,
       ROUND(SUM(gross_amount) / COUNT(DISTINCT FULL_DATE), 2) AS avg_value_per_day
FROM VW_RPT_DAILY_SETTLEMENT
GROUP BY 1;

-- Mix by transaction type
SELECT TRANSACTION_TYPE,
       SUM(txn_count) AS txns,
       ROUND(SUM(gross_amount), 2) AS gross,
       ROUND(100.0 * SUM(txn_count) / SUM(SUM(txn_count)) OVER (), 2) AS pct_of_volume
FROM VW_RPT_DAILY_SETTLEMENT
GROUP BY 1
ORDER BY txns DESC;