/* =============================================================
   09 - Gold: DIM_CUSTOMER, Slowly Changing Dimension Type 2
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: DDL+initial load NO. The two-pass MERGE YES (idempotent).

   WHY TYPE 2 HERE AND NOWHERE ELSE
     Customer change is business-meaningful: a move from Retail to Premium
     segment must leave March's revenue attributed to Retail.
     A merchant fixing a typo needs no history.
     Modelling everything as Type 2 is a common junior mistake.

   WHY TWO PASSES AND NOT ONE MERGE
     One change requires TWO actions: close the old row AND open a new one.
     MERGE fires ONE action per matched row. A changed customer MATCHES, so
     the NOT MATCHED branch is unreachable and no new row is ever inserted.
     The mismatch is structural: MERGE assumes one source row -> one target row.
     Type 2 produces one source row -> two target rows.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.GOLD;

-- IF NOT EXISTS, never OR REPLACE: replacing resets the counter to 1 and
-- reissues keys the dimension already holds -> duplicate surrogate keys ->
-- every fact join silently corrupted.
CREATE SEQUENCE IF NOT EXISTS SEQ_CUSTOMER_SK START = 1 INCREMENT = 1;

CREATE OR REPLACE TABLE DIM_CUSTOMER (
  CUSTOMER_SK      NUMBER        NOT NULL,  -- surrogate: identifies a VERSION.
                                            -- CUSTOMER_ID appears many times so
                                            -- it can no longer identify a row.
  CUSTOMER_ID      VARCHAR       NOT NULL,  -- business key from the source
  CUSTOMER_NAME    VARCHAR,
  CUSTOMER_DOB     DATE,
  CUSTOMER_EMAIL   VARCHAR,
  CUSTOMER_CITY    VARCHAR,
  CUSTOMER_STATE   VARCHAR,
  CUSTOMER_SEGMENT VARCHAR,
  ATTRIBUTE_HASH   VARCHAR,
  EFFECTIVE_FROM   TIMESTAMP_NTZ NOT NULL,
  EFFECTIVE_TO     TIMESTAMP_NTZ NOT NULL,  -- NOT NULL and 9999-12-31 for open
                                            -- rows. BETWEEN x AND NULL returns
                                            -- NOTHING, so every current row
                                            -- would fail to join.
  IS_CURRENT       BOOLEAN       NOT NULL,  -- technically redundant, but BI
                                            -- users write WHERE IS_CURRENT far
                                            -- more reliably than date logic
  DW_INSERTED_TS   TIMESTAMP_NTZ NOT NULL,
  DW_UPDATED_TS    TIMESTAMP_NTZ NOT NULL,
  CONSTRAINT PK_DIM_CUSTOMER PRIMARY KEY (CUSTOMER_SK)
)
COMMENT = 'Gold: customer dimension, SCD Type 2. Grain: one row per customer version';

-- ---------- Unknown member ----------
-- -1 hardcoded so it can never collide with a sequence value.
-- EFFECTIVE_FROM 1900 so it matches any transaction date.
INSERT INTO DIM_CUSTOMER
SELECT -1, 'UNKNOWN', 'Unknown', NULL, NULL, 'Unknown', 'XX', 'Unknown',
       'UNKNOWN', '1900-01-01'::TIMESTAMP_NTZ, '9999-12-31'::TIMESTAMP_NTZ,
       TRUE, CURRENT_TIMESTAMP(), CURRENT_TIMESTAMP();

-- ---------- Initial load (run ONCE) ----------
-- EFFECTIVE_FROM is 1900-01-01, NOT the load timestamp: this is the point the
-- warehouse first learns these customers exist and we do not know when their
-- current attributes became true. Using the load timestamp would leave every
-- historical transaction BEFORE effective_from, failing to join.
INSERT INTO DIM_CUSTOMER
SELECT SEQ_CUSTOMER_SK.NEXTVAL,       -- fires once per row automatically
       s.CUSTOMER_ID, s.CUSTOMER_NAME, s.CUSTOMER_DOB, s.CUSTOMER_EMAIL,
       s.CUSTOMER_CITY, s.CUSTOMER_STATE, s.CUSTOMER_SEGMENT, s.ATTRIBUTE_HASH,
       '1900-01-01'::TIMESTAMP_NTZ, '9999-12-31'::TIMESTAMP_NTZ, TRUE,
       CURRENT_TIMESTAMP(), CURRENT_TIMESTAMP()
FROM PAYMENTS_DB.SILVER.CUSTOMERS s;


/* =============================================================
   INCREMENTAL: the two-pass MERGE. Run on every subsequent load.
   Both passes belong in ONE transaction: a failure between them leaves rows
   closed with no replacement and the customer vanishes from the current view.
   ============================================================= */
BEGIN;

-- ---------- PASS 1: close changed rows ----------
MERGE INTO DIM_CUSTOMER tgt
USING PAYMENTS_DB.SILVER.CUSTOMERS src
   ON tgt.CUSTOMER_ID = src.CUSTOMER_ID
  AND tgt.IS_CURRENT  = TRUE          -- part of the JOIN, not a later filter.
                                      -- Without it a customer with 3 versions
                                      -- matches 3 times -> nondeterministic
                                      -- merge error.
WHEN MATCHED
 AND tgt.ATTRIBUTE_HASH <> src.ATTRIBUTE_HASH   -- ONE comparison instead of six
                                                -- IS DISTINCT FROM tests. Also
                                                -- NULL-safe: plain <> misses a
                                                -- NULL -> value change because
                                                -- NULL <> NULL is not TRUE.
THEN UPDATE SET
  tgt.EFFECTIVE_TO  = DATEADD(millisecond, -1, src.SOURCE_LAST_SEEN_TS),
                      -- -1ms: the old version expires just BEFORE the new one
                      -- starts. Without the gap both rows are valid at the
                      -- boundary instant and a BETWEEN join DOUBLES the fact row.
  tgt.IS_CURRENT    = FALSE,
  tgt.DW_UPDATED_TS = CURRENT_TIMESTAMP();
  -- NOTE: CUSTOMER_SK is NOT in this SET list, so the old row keeps its key
  -- and remains a valid historical record. Nothing is overwritten.

-- ---------- PASS 2: open new versions ----------
-- ANTI-JOIN pattern. Plain English: "for each customer in Silver, look for an
-- open row in the dimension; keep only the ones where none was found."
-- WHERE d.CUSTOMER_ID IS NULL does NOT mean "customers with a null ID" - it
-- tests whether the LEFT JOIN found a match at all.
--
--   changed customer  -> pass 1 just set IS_CURRENT = FALSE -> no match -> INSERT
--   brand new customer-> never existed                      -> no match -> INSERT
--   unchanged customer-> still has an open row              -> match    -> skipped
INSERT INTO DIM_CUSTOMER
SELECT SEQ_CUSTOMER_SK.NEXTVAL,
       s.CUSTOMER_ID, s.CUSTOMER_NAME, s.CUSTOMER_DOB, s.CUSTOMER_EMAIL,
       s.CUSTOMER_CITY, s.CUSTOMER_STATE, s.CUSTOMER_SEGMENT, s.ATTRIBUTE_HASH,
       s.SOURCE_LAST_SEEN_TS,          -- matches exactly where pass 1 closed
                                       -- the old row: no gap, no overlap
       '9999-12-31'::TIMESTAMP_NTZ, TRUE,
       CURRENT_TIMESTAMP(), CURRENT_TIMESTAMP()
FROM PAYMENTS_DB.SILVER.CUSTOMERS s
LEFT JOIN DIM_CUSTOMER d
       ON d.CUSTOMER_ID = s.CUSTOMER_ID
      AND d.IS_CURRENT  = TRUE
WHERE d.CUSTOMER_ID IS NULL;

COMMIT;

-- ---------- Verify ----------
SELECT COUNT(*) AS total_rows,
       COUNT_IF(IS_CURRENT)        AS current_rows,
       COUNT_IF(CUSTOMER_SK = -1)  AS unknown_member
FROM DIM_CUSTOMER;

-- No overlapping validity windows for any customer
SELECT CUSTOMER_ID, COUNT(*) AS open_rows
FROM DIM_CUSTOMER WHERE IS_CURRENT GROUP BY 1 HAVING COUNT(*) > 1;
