/* =============================================================
   07 - Silver: transformation and load
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: *** NO *** - these are INSERTs. Running twice DOUBLES the data.
               Converted to MERGE inside the stored procedures (script 13).

   DEDUP PATTERN
     Bronze has one row per TRANSACTION, so a customer appearing in 30
     transactions appears 30 times.
     ROW_NUMBER() OVER (PARTITION BY <key> ORDER BY <ts> DESC) then rn = 1
     keeps the NEWEST row per entity.

     Why not GROUP BY? MAX(CUSTOMER_EMAIL) returns the alphabetically largest
     email, which is meaningless. ROW_NUMBER picks an entire ROW, keeping the
     attributes internally consistent.

     SRC_FILE_ROW_NUMBER DESC is the tiebreaker: without it, two rows sharing
     a timestamp make the result NON-DETERMINISTIC and a rerun could produce
     a different answer.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.SILVER;

-- ---------- 1. TRANSACTIONS (no dedup: TRANSACTION_ID already unique) ----------
INSERT INTO TRANSACTIONS
SELECT
  TRIM(TRANSACTION_ID),
  TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME),        -- TRY_ not TO_: a bad value
  TO_DATE(TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME)),-- next month yields NULL
                                                      -- instead of killing the load
  TRIM(CUSTOMER_ID),
  TRIM(ACCOUNT_ID),
  NULLIF(TRIM(CARD_ID),     ''),   -- belt and braces: if a single space slipped
  NULLIF(TRIM(MERCHANT_ID), ''),   -- through, TRIM makes it empty and NULLIF
  NULLIF(TRIM(BRANCH_ID),   ''),   -- makes it NULL. Otherwise '' and NULL become
                                   -- two distinct "missing" values downstream.
  INITCAP(TRIM(TRANSACTION_TYPE)),
  INITCAP(TRIM(CHANNEL)),
  INITCAP(TRIM(STATUS)),
  UPPER(TRIM(CURRENCY)),
  TRY_TO_DECIMAL(AMOUNT,        18, 2),
  TRY_TO_DECIMAL(SIGNED_AMOUNT, 18, 2),
  UPPER(TRIM(STATUS)) = 'APPROVED',   -- business rule encoded ONCE, here.
  UPPER(TRIM(STATUS)) = 'DECLINED',   -- Not NOT IS_APPROVED: a future 'Pending'
                                      -- must not count as declined.
  SRC_FILE_NAME,
  SRC_FILE_ROW_NUMBER,
  LOAD_TS,
  CURRENT_TIMESTAMP(),
  RECORD_HASH
FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS;

-- ---------- 2. CUSTOMERS ----------
INSERT INTO CUSTOMERS
WITH ranked AS (
  SELECT
    TRIM(b.CUSTOMER_ID)                          AS CUSTOMER_ID,
    INITCAP(TRIM(b.CUSTOMER_NAME))               AS CUSTOMER_NAME,
    TRY_TO_DATE(b.CUSTOMER_DOB)                  AS CUSTOMER_DOB,
    LOWER(TRIM(b.CUSTOMER_EMAIL))                AS CUSTOMER_EMAIL,
    INITCAP(TRIM(b.CUSTOMER_CITY))               AS CUSTOMER_CITY,
    UPPER(TRIM(b.CUSTOMER_STATE))                AS CUSTOMER_STATE,  -- 16 -> 8 states
    INITCAP(TRIM(b.CUSTOMER_SEGMENT))            AS CUSTOMER_SEGMENT,
    TRY_TO_TIMESTAMP_NTZ(b.TRANSACTION_DATETIME) AS TXN_TS,
    ROW_NUMBER() OVER (
      PARTITION BY TRIM(b.CUSTOMER_ID)
      ORDER BY TRY_TO_TIMESTAMP_NTZ(b.TRANSACTION_DATETIME) DESC,
               b.SRC_FILE_ROW_NUMBER DESC
    ) AS rn
  FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS b
)
SELECT CUSTOMER_ID, CUSTOMER_NAME, CUSTOMER_DOB, CUSTOMER_EMAIL,
       CUSTOMER_CITY, CUSTOMER_STATE, CUSTOMER_SEGMENT,
       TXN_TS, CURRENT_TIMESTAMP(),
       MD5(TO_VARCHAR(ARRAY_CONSTRUCT(CUSTOMER_NAME, CUSTOMER_DOB, CUSTOMER_EMAIL,
                                      CUSTOMER_CITY, CUSTOMER_STATE, CUSTOMER_SEGMENT)))
FROM ranked WHERE rn = 1;

-- ---------- 3. ACCOUNTS ----------
INSERT INTO ACCOUNTS
WITH ranked AS (
  SELECT
    TRIM(ACCOUNT_ID)                           AS ACCOUNT_ID,
    TRIM(CUSTOMER_ID)                          AS CUSTOMER_ID,
    INITCAP(TRIM(ACCOUNT_TYPE))                AS ACCOUNT_TYPE,
    TRY_TO_DATE(ACCOUNT_OPEN_DATE)             AS ACCOUNT_OPEN_DATE,
    TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) AS TXN_TS,
    ROW_NUMBER() OVER (PARTITION BY TRIM(ACCOUNT_ID)
      ORDER BY TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) DESC,
               SRC_FILE_ROW_NUMBER DESC) AS rn
  FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
)
SELECT ACCOUNT_ID, CUSTOMER_ID, ACCOUNT_TYPE, ACCOUNT_OPEN_DATE,
       TXN_TS, CURRENT_TIMESTAMP(),
       MD5(TO_VARCHAR(ARRAY_CONSTRUCT(CUSTOMER_ID, ACCOUNT_TYPE, ACCOUNT_OPEN_DATE)))
FROM ranked WHERE rn = 1;

-- ---------- 4. CARDS ----------
-- WHERE CARD_ID IS NOT NULL: without it, all 1032 cardless transactions
-- collapse into ONE row with CARD_ID = NULL - a meaningless dimension member.
-- Those transactions are not lost: they keep NULL CARD_ID in TRANSACTIONS and
-- resolve to the unknown member (-1) in Gold.
-- Principle: a dimension contains only entities that exist. "No card" is not a card.
INSERT INTO CARDS
WITH ranked AS (
  SELECT
    TRIM(CARD_ID)                              AS CARD_ID,
    TRIM(ACCOUNT_ID)                           AS ACCOUNT_ID,
    INITCAP(TRIM(CARD_TYPE))                   AS CARD_TYPE,
    INITCAP(TRIM(CARD_NETWORK))                AS CARD_NETWORK,
    TRIM(CARD_LAST4)                           AS CARD_LAST4,  -- digits: no INITCAP
    TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) AS TXN_TS,
    ROW_NUMBER() OVER (PARTITION BY TRIM(CARD_ID)
      ORDER BY TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) DESC,
               SRC_FILE_ROW_NUMBER DESC) AS rn
  FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
  WHERE CARD_ID IS NOT NULL
)
SELECT CARD_ID, ACCOUNT_ID, CARD_TYPE, CARD_NETWORK, CARD_LAST4,
       TXN_TS, CURRENT_TIMESTAMP(),
       MD5(TO_VARCHAR(ARRAY_CONSTRUCT(ACCOUNT_ID, CARD_TYPE, CARD_NETWORK, CARD_LAST4)))
FROM ranked WHERE rn = 1;

-- ---------- 5. MERCHANTS ----------
INSERT INTO MERCHANTS
WITH ranked AS (
  SELECT
    TRIM(MERCHANT_ID)                          AS MERCHANT_ID,
    INITCAP(TRIM(MERCHANT_NAME))               AS MERCHANT_NAME,
    INITCAP(TRIM(MERCHANT_CATEGORY))           AS MERCHANT_CATEGORY,
    TRIM(MCC)                                  AS MCC,
    INITCAP(TRIM(MERCHANT_CITY))               AS MERCHANT_CITY,
    UPPER(TRIM(MERCHANT_STATE))                AS MERCHANT_STATE,
    TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) AS TXN_TS,
    ROW_NUMBER() OVER (PARTITION BY TRIM(MERCHANT_ID)
      ORDER BY TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) DESC,
               SRC_FILE_ROW_NUMBER DESC) AS rn
  FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
  WHERE MERCHANT_ID IS NOT NULL
)
SELECT MERCHANT_ID, MERCHANT_NAME, MERCHANT_CATEGORY, MCC,
       MERCHANT_CITY, MERCHANT_STATE, TXN_TS, CURRENT_TIMESTAMP(),
       MD5(TO_VARCHAR(ARRAY_CONSTRUCT(MERCHANT_NAME, MERCHANT_CATEGORY, MCC,
                                      MERCHANT_CITY, MERCHANT_STATE)))
FROM ranked WHERE rn = 1;

-- ---------- 6. BRANCHES ----------
INSERT INTO BRANCHES
WITH ranked AS (
  SELECT
    TRIM(BRANCH_ID)                            AS BRANCH_ID,
    INITCAP(TRIM(BRANCH_NAME))                 AS BRANCH_NAME,
    INITCAP(TRIM(BRANCH_CITY))                 AS BRANCH_CITY,
    UPPER(TRIM(BRANCH_STATE))                  AS BRANCH_STATE,
    TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) AS TXN_TS,
    ROW_NUMBER() OVER (PARTITION BY TRIM(BRANCH_ID)
      ORDER BY TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) DESC,
               SRC_FILE_ROW_NUMBER DESC) AS rn
  FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
  WHERE BRANCH_ID IS NOT NULL
)
SELECT BRANCH_ID, BRANCH_NAME, BRANCH_CITY, BRANCH_STATE,
       TXN_TS, CURRENT_TIMESTAMP(),
       MD5(TO_VARCHAR(ARRAY_CONSTRUCT(BRANCH_NAME, BRANCH_CITY, BRANCH_STATE)))
FROM ranked WHERE rn = 1;

-- ---------- Verify ----------
SELECT 'transactions' AS entity, COUNT(*) AS n FROM TRANSACTIONS
UNION ALL SELECT 'customers', COUNT(*) FROM CUSTOMERS
UNION ALL SELECT 'accounts',  COUNT(*) FROM ACCOUNTS
UNION ALL SELECT 'cards',     COUNT(*) FROM CARDS
UNION ALL SELECT 'merchants', COUNT(*) FROM MERCHANTS
UNION ALL SELECT 'branches',  COUNT(*) FROM BRANCHES;

-- Reconciliation: null profile must MATCH Bronze exactly (1032/1857/2634).
-- Same counts = the transformation moved everything and invented nothing.
SELECT COUNT_IF(TRANSACTION_TS IS NULL) AS null_ts,
       COUNT_IF(AMOUNT         IS NULL) AS null_amount,
       COUNT_IF(CARD_ID        IS NULL) AS null_card,
       COUNT_IF(MERCHANT_ID    IS NULL) AS null_merchant,
       COUNT_IF(BRANCH_ID      IS NULL) AS null_branch
FROM TRANSACTIONS;

-- Uniqueness proof: Snowflake does NOT enforce the PK, so check it yourself.
SELECT COUNT(*) AS dup_customers FROM (
  SELECT CUSTOMER_ID FROM CUSTOMERS GROUP BY 1 HAVING COUNT(*) > 1);

-- Referential integrity checked by hand (no FK enforcement)
SELECT COUNT(*) AS orphan_cards
FROM CARDS c LEFT JOIN ACCOUNTS a ON c.ACCOUNT_ID = a.ACCOUNT_ID
WHERE a.ACCOUNT_ID IS NULL;
