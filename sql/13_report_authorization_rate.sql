USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.GOLD;

CREATE OR REPLACE VIEW VW_RPT_AUTHORIZATION_RATE AS
SELECT
    FULL_DATE,
    MONTH_YEAR,
    CHANNEL,
    CARD_NETWORK,
    MERCHANT_CATEGORY,
    CUSTOMER_SEGMENT,

    -- volume
    COUNT(*)                                    AS total_transactions,
    -- COUNT_IF(IS_APPROVED)                       AS approved_count,
    -- COUNT_IF(IS_DECLINED)                       AS declined_count,
    COUNT(CASE WHEN IS_APPROVED THEN 1 END) AS approved_count,
    COUNT(CASE WHEN IS_DECLINED THEN 1 END) AS declined_count, 
    -- value
    SUM(AMOUNT)                                 AS total_amount,
    -- SUM(IFF(IS_APPROVED, AMOUNT, 0))            AS approved_amount,
    -- SUM(IFF(IS_DECLINED, AMOUNT, 0))            AS declined_amount,
    SUM (CASE WHEN IS_APPROVED THEN AMOUNT ELSE 0 END) AS approved_amount,
    SUM(CASE WHEN IS_DECLINED THEN AMOUNT ELSE 0 END) AS declined_amount,
    -- the metrics that matter
    ROUND(100.0 * COUNT_IF(IS_APPROVED) / NULLIF(COUNT(*), 0), 2)
                                                AS auth_rate_pct,
    ROUND(100.0 * SUM(IFF(IS_APPROVED, AMOUNT, 0))
                / NULLIF(SUM(AMOUNT), 0), 2)    AS auth_rate_by_value_pct,

    -- lost revenue: the number that gets a meeting booked
    SUM(IFF(IS_DECLINED, AMOUNT, 0))            AS declined_value_at_risk,
    ROUND(AVG(AMOUNT), 2)                       AS avg_transaction_amount

FROM VW_TRANSACTIONS_ENRICHED
GROUP BY 1,2,3,4,5,6
;

SELECT COUNT(*) FROM VW_RPT_AUTHORIZATION_RATE


-- 1. Auth rate by channel
SELECT CHANNEL,
       SUM(total_transactions) AS txns,
       SUM(approved_count)     AS approved,
       ROUND(100.0 * SUM(approved_count) / SUM(total_transactions), 2) AS auth_rate_pct,
       ROUND(SUM(declined_value_at_risk), 2) AS value_at_risk
FROM VW_RPT_AUTHORIZATION_RATE
GROUP BY 1
ORDER BY auth_rate_pct;

-- 2. Worst merchant categories by value at risk
SELECT MERCHANT_CATEGORY,
       SUM(total_transactions) AS txns,
       ROUND(100.0 * SUM(approved_count) / SUM(total_transactions), 2) AS auth_rate_pct,
       ROUND(SUM(declined_value_at_risk), 2) AS value_at_risk
FROM VW_RPT_AUTHORIZATION_RATE
WHERE MERCHANT_CATEGORY <> 'Not Applicable'
GROUP BY 1
ORDER BY value_at_risk DESC;

-- 3. Network comparison
SELECT CARD_NETWORK,
       SUM(total_transactions) AS txns,
       ROUND(100.0 * SUM(approved_count) / SUM(total_transactions), 2) AS auth_rate_pct
FROM VW_RPT_AUTHORIZATION_RATE
WHERE CARD_NETWORK <> 'Not Applicable'
GROUP BY 1
ORDER BY auth_rate_pct DESC;