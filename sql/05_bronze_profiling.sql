/* =============================================================
   05 - Data profiling: understand the data BEFORE designing Silver
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: YES (read-only)

   Each query answers a specific design question. Results from the
   5,000-row file are recorded as comments.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.BRONZE;

-- 1. Is TRANSACTION_ID unique? Decides whether the fact grain is safe.
--    RESULT: 5000 / 5000 -> true natural key, no dedup needed in the fact.
SELECT COUNT(*) AS total, COUNT(DISTINCT TRANSACTION_ID) AS distinct_ids
FROM RAW_TRANSACTIONS;

-- 2. Which columns are null in practice? Drives NOT NULL and unknown members.
--    RESULT: card 1032, branch 2634, merchant 1857, customer 0, account 0
--    These are NOT dirty data. Withdrawal 760 + Deposit 760 + Transfer 337
--    = 1857 = null_merchant exactly. An ATM withdrawal has no merchant.
--    -> model with unknown members (-1), never drop the rows.
SELECT COUNT_IF(CARD_ID     IS NULL) AS null_card,
       COUNT_IF(BRANCH_ID   IS NULL) AS null_branch,
       COUNT_IF(MERCHANT_ID IS NULL) AS null_merchant,
       COUNT_IF(CUSTOMER_ID IS NULL) AS null_customer,
       COUNT_IF(ACCOUNT_ID  IS NULL) AS null_account
FROM RAW_TRANSACTIONS;
-- COUNT_IF counts rows matching a condition without filtering the result set,
-- so many independent questions can be asked in ONE pass. WHERE could only
-- answer one per query.

-- 3. Does every cast succeed? Anything > 0 becomes a Silver quarantine rule.
--    RESULT: all zero. TRY_TO_* returns NULL instead of throwing, which is
--    what makes it possible to COUNT bad values rather than be stopped by
--    the first one.
SELECT COUNT_IF(TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) IS NULL) AS bad_txn_ts,
       COUNT_IF(TRY_TO_DATE(CUSTOMER_DOB)                  IS NULL) AS bad_dob,
       COUNT_IF(TRY_TO_DATE(ACCOUNT_OPEN_DATE)             IS NULL) AS bad_open_date,
       COUNT_IF(TRY_TO_DECIMAL(AMOUNT, 18, 2)              IS NULL) AS bad_amount,
       COUNT_IF(TRY_TO_DECIMAL(SIGNED_AMOUNT, 18, 2)       IS NULL) AS bad_signed
FROM RAW_TRANSACTIONS;

-- 4. Categorical domains.
--    RESULT: status Approved 3989 / Declined 1011; currency INR only
--    -> single currency means DIM_CURRENCY is not worth building.
SELECT 'status' AS col, STATUS AS val, COUNT(*) AS n FROM RAW_TRANSACTIONS GROUP BY 1,2
UNION ALL SELECT 'channel',      CHANNEL,          COUNT(*) FROM RAW_TRANSACTIONS GROUP BY 1,2
UNION ALL SELECT 'txn_type',     TRANSACTION_TYPE, COUNT(*) FROM RAW_TRANSACTIONS GROUP BY 1,2
UNION ALL SELECT 'card_network', CARD_NETWORK,     COUNT(*) FROM RAW_TRANSACTIONS GROUP BY 1,2
UNION ALL SELECT 'currency',     CURRENCY,         COUNT(*) FROM RAW_TRANSACTIONS GROUP BY 1,2
ORDER BY 1, 3 DESC;

-- 5. State codes.
--    RESULT: 8 uppercase + 8 lowercase (264 rows). Without UPPER() in Silver,
--    DIM_CUSTOMER would contain 16 states instead of 8.
SELECT CUSTOMER_STATE, COUNT(*) AS n FROM RAW_TRANSACTIONS GROUP BY 1 ORDER BY 1;

-- 6. Do customer attributes vary within the file? Decides Type 2 vs Type 1.
--    RESULT: 84 -> real change to track, Type 2 is justified.
SELECT COUNT(*) AS customers_with_varying_attributes
FROM (SELECT CUSTOMER_ID FROM RAW_TRANSACTIONS GROUP BY CUSTOMER_ID
      HAVING COUNT(DISTINCT CUSTOMER_EMAIL)   > 1
          OR COUNT(DISTINCT CUSTOMER_CITY)    > 1
          OR COUNT(DISTINCT CUSTOMER_SEGMENT) > 1);
