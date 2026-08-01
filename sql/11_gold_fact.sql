/* =============================================================
   11 - Gold: FCT_TRANSACTIONS
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: *** NO *** - INSERT would double the rows.
               Converted to MERGE in the stored procedure (script 13).

   A FACT HOLDS: surrogate keys, measures, degenerate dimensions.
   NOT descriptive attributes - no customer name, no merchant city.
   Those live in the dimensions and arrive by joining.

   TRANSACTION_TYPE / CHANNEL / STATUS / CURRENCY are DEGENERATE DIMENSIONS:
   low-cardinality attributes with no other properties worth a table of
   their own. Standard Kimball practice.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.GOLD;

CREATE OR REPLACE TABLE FCT_TRANSACTIONS (
  TRANSACTION_ID   VARCHAR       NOT NULL,
  -- All six SKs are NOT NULL. That is the payoff of unknown members: every
  -- fact row has a real key in every dimension, so NO join can drop a row.
  DATE_SK          NUMBER(8)     NOT NULL,
  CUSTOMER_SK      NUMBER        NOT NULL,
  ACCOUNT_SK       NUMBER        NOT NULL,
  CARD_SK          NUMBER        NOT NULL,
  MERCHANT_SK      NUMBER        NOT NULL,
  BRANCH_SK        NUMBER        NOT NULL,
  TRANSACTION_TS   TIMESTAMP_NTZ NOT NULL,
  TRANSACTION_TYPE VARCHAR       NOT NULL,   -- degenerate dimensions
  CHANNEL          VARCHAR       NOT NULL,
  STATUS           VARCHAR       NOT NULL,
  CURRENCY         VARCHAR       NOT NULL,
  AMOUNT           DECIMAL(18,2) NOT NULL,   -- measures
  SIGNED_AMOUNT    DECIMAL(18,2) NOT NULL,
  IS_APPROVED      BOOLEAN       NOT NULL,
  IS_DECLINED      BOOLEAN       NOT NULL,
  DW_INSERTED_TS   TIMESTAMP_NTZ NOT NULL,
  CONSTRAINT PK_FCT_TRANSACTIONS PRIMARY KEY (TRANSACTION_ID),
  CONSTRAINT FK_FCT_DATE     FOREIGN KEY (DATE_SK)     REFERENCES DIM_DATE     (DATE_SK),
  CONSTRAINT FK_FCT_CUSTOMER FOREIGN KEY (CUSTOMER_SK) REFERENCES DIM_CUSTOMER (CUSTOMER_SK),
  CONSTRAINT FK_FCT_ACCOUNT  FOREIGN KEY (ACCOUNT_SK)  REFERENCES DIM_ACCOUNT  (ACCOUNT_SK),
  CONSTRAINT FK_FCT_CARD     FOREIGN KEY (CARD_SK)     REFERENCES DIM_CARD     (CARD_SK),
  CONSTRAINT FK_FCT_MERCHANT FOREIGN KEY (MERCHANT_SK) REFERENCES DIM_MERCHANT (MERCHANT_SK),
  CONSTRAINT FK_FCT_BRANCH   FOREIGN KEY (BRANCH_SK)   REFERENCES DIM_BRANCH   (BRANCH_SK)
)
COMMENT = 'Gold: transaction fact. Grain: one row per transaction';

/* ---------- Key resolution ----------
   Each LEFT JOIN is one lookup. Worked example, transaction T0000001:

     Silver holds business keys:
       CUSTOMER_ID A00240, CARD_ID null, MERCHANT_ID M0066, BRANCH_ID null

     Question asked                                    Answer
     -------------------------------------------------- ------
     Which row is customer C0178 AS AT 11 Nov 2025?     SK 42
     Which row is account A00240?                       SK 87
     Which row is card null?                            none -> -1
     Which row is merchant M0066?                       SK 66
     Which row is branch null?                          none -> -1

   LEFT JOIN, never INNER: an inner join drops the fact row when no dimension
   matches. That would silently delete 1,857 withdrawals and the revenue total
   would be wrong with NO error message.
   COALESCE(..., -1) then points at the "Not Applicable" member.
*/
INSERT INTO FCT_TRANSACTIONS
SELECT
  s.TRANSACTION_ID,
  TO_NUMBER(TO_CHAR(s.TRANSACTION_DATE, 'YYYYMMDD')),  -- derived, no join needed
  COALESCE(dc.CUSTOMER_SK, -1),
  COALESCE(da.ACCOUNT_SK,  -1),
  COALESCE(dk.CARD_SK,     -1),
  COALESCE(dm.MERCHANT_SK, -1),
  COALESCE(db.BRANCH_SK,   -1),
  s.TRANSACTION_TS, s.TRANSACTION_TYPE, s.CHANNEL, s.STATUS, s.CURRENCY,
  s.AMOUNT, s.SIGNED_AMOUNT, s.IS_APPROVED, s.IS_DECLINED,
  CURRENT_TIMESTAMP()
FROM PAYMENTS_DB.SILVER.TRANSACTIONS s
-- TEMPORAL JOIN: the whole reason Type 2 exists. A March transaction finds the
-- version current in March, not today's. If C0178 was in Chennai in March and
-- Mumbai now, March rows carry SK 42 and July rows carry SK 1001, so analysis
-- by city is historically accurate.
-- Matching on CUSTOMER_ID alone would find ALL versions and duplicate the row.
LEFT JOIN DIM_CUSTOMER dc
       ON dc.CUSTOMER_ID = s.CUSTOMER_ID
      AND s.TRANSACTION_TS BETWEEN dc.EFFECTIVE_FROM AND dc.EFFECTIVE_TO
-- The other four have exactly one row per business key, so the ID alone is
-- unambiguous.
LEFT JOIN DIM_ACCOUNT  da ON da.ACCOUNT_ID  = s.ACCOUNT_ID
LEFT JOIN DIM_CARD     dk ON dk.CARD_ID     = s.CARD_ID
LEFT JOIN DIM_MERCHANT dm ON dm.MERCHANT_ID = s.MERCHANT_ID
LEFT JOIN DIM_BRANCH   db ON db.BRANCH_ID   = s.BRANCH_ID;

-- ---------- Verify ----------
SELECT COUNT(*) AS fact_rows FROM FCT_TRANSACTIONS;     -- expect 5000

-- Unknown counts must match the Bronze null profile exactly.
-- Customer and account should be ZERO.
SELECT COUNT_IF(CUSTOMER_SK = -1) AS unk_customer,   -- 0
       COUNT_IF(ACCOUNT_SK  = -1) AS unk_account,    -- 0
       COUNT_IF(CARD_SK     = -1) AS unk_card,       -- 1032
       COUNT_IF(MERCHANT_SK = -1) AS unk_merchant,   -- 1857
       COUNT_IF(BRANCH_SK   = -1) AS unk_branch      -- 2634
FROM FCT_TRANSACTIONS;

-- CONTROL TOTAL RECONCILIATION: row count AND amount sum must match between
-- layers. This is the check proving the pipeline neither lost nor invented money.
SELECT (SELECT COUNT(*)   FROM PAYMENTS_DB.SILVER.TRANSACTIONS) AS silver_rows,
       (SELECT COUNT(*)   FROM FCT_TRANSACTIONS)                AS gold_rows,
       (SELECT SUM(AMOUNT) FROM PAYMENTS_DB.SILVER.TRANSACTIONS) AS silver_amt,
       (SELECT SUM(AMOUNT) FROM FCT_TRANSACTIONS)                AS gold_amt;

-- No fact row lost its transaction (fan-out check on the temporal join)
SELECT COUNT(*) AS dup_facts FROM (
  SELECT TRANSACTION_ID FROM FCT_TRANSACTIONS GROUP BY 1 HAVING COUNT(*) > 1);
