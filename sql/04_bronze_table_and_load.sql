/* =============================================================
   04 - Bronze: raw landing table, reject quarantine, COPY
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: COPY is idempotent (load metadata skips known files for 64 days)

   BRONZE PRINCIPLE
     Accept the file, do not judge it. Every column is VARCHAR.
     If AMOUNT were NUMBER and one row said "N/A", that row is rejected and
     you lose the evidence of what the source actually sent.
     Cast in Silver, where failures can be quarantined AND inspected.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.BRONZE;

CREATE OR REPLACE TABLE RAW_TRANSACTIONS (
  TRANSACTION_ID        VARCHAR,
  TRANSACTION_DATETIME  VARCHAR,
  CUSTOMER_ID           VARCHAR,
  CUSTOMER_NAME         VARCHAR,
  CUSTOMER_DOB          VARCHAR,
  CUSTOMER_EMAIL        VARCHAR,
  CUSTOMER_CITY         VARCHAR,
  CUSTOMER_STATE        VARCHAR,
  CUSTOMER_SEGMENT      VARCHAR,
  ACCOUNT_ID            VARCHAR,
  ACCOUNT_TYPE          VARCHAR,
  ACCOUNT_OPEN_DATE     VARCHAR,
  CARD_ID               VARCHAR,
  CARD_TYPE             VARCHAR,
  CARD_NETWORK          VARCHAR,
  CARD_LAST4            VARCHAR,
  MERCHANT_ID           VARCHAR,
  MERCHANT_NAME         VARCHAR,
  MERCHANT_CATEGORY     VARCHAR,
  MCC                   VARCHAR,
  MERCHANT_CITY         VARCHAR,
  MERCHANT_STATE        VARCHAR,
  BRANCH_ID             VARCHAR,
  BRANCH_NAME           VARCHAR,
  BRANCH_CITY           VARCHAR,
  BRANCH_STATE          VARCHAR,
  TRANSACTION_TYPE      VARCHAR,
  CHANNEL               VARCHAR,
  STATUS                VARCHAR,
  CURRENCY              VARCHAR,
  AMOUNT                VARCHAR,
  SIGNED_AMOUNT         VARCHAR,
  -- audit and lineage (not in the source file)
  SRC_FILE_NAME           VARCHAR,        -- which file
  SRC_FILE_ROW_NUMBER     NUMBER,         -- which physical line
  SRC_FILE_LAST_MODIFIED  TIMESTAMP_NTZ,  -- when the blob was written
  SRC_FILE_CONTENT_KEY    VARCHAR,        -- content hash of the file
  LOAD_TS                 TIMESTAMP_NTZ,  -- when we loaded it
  LOAD_ROLE               VARCHAR,        -- who loaded it
  RECORD_HASH             VARCHAR         -- fingerprint of the row
)
COMMENT = 'Bronze: raw landed transactions, untyped, append-only';

-- ---------- Reject quarantine ----------
-- Production does not abort on bad rows and lose them. It captures them.
CREATE TABLE IF NOT EXISTS RAW_TRANSACTIONS_REJECTS (
  ERROR_MESSAGE   VARCHAR,
  SRC_FILE_NAME   VARCHAR,
  FILE_LINE       NUMBER,
  FILE_CHARACTER  NUMBER,
  ERROR_CATEGORY  VARCHAR,
  ERROR_CODE      VARCHAR,
  SQL_STATE       VARCHAR,
  COLUMN_NAME     VARCHAR,
  ROW_NUMBER      NUMBER,
  ROW_START_LINE  NUMBER,
  REJECTED_RECORD VARCHAR,     -- the original delimited line, verbatim
  REJECTED_TS     TIMESTAMP_NTZ,
  COPY_JOB_ID     VARCHAR
)
COMMENT = 'Quarantine: rows rejected at Bronze load, retained for analysis';

-- ---------- The load ----------
-- Transform form of COPY (FROM (SELECT ...)) is required because we add
-- columns that do not exist in the file.
-- $1..$32 are positional: SKIP_HEADER discarded the names. Aliased for
-- readability - a reviewer should not have to count commas.
COPY INTO RAW_TRANSACTIONS
FROM (
  SELECT
    $1  AS TRANSACTION_ID,
    $2  AS TRANSACTION_DATETIME,
    $3  AS CUSTOMER_ID,
    $4  AS CUSTOMER_NAME,
    $5  AS CUSTOMER_DOB,
    $6  AS CUSTOMER_EMAIL,
    $7  AS CUSTOMER_CITY,
    $8  AS CUSTOMER_STATE,
    $9  AS CUSTOMER_SEGMENT,
    $10 AS ACCOUNT_ID,
    $11 AS ACCOUNT_TYPE,
    $12 AS ACCOUNT_OPEN_DATE,
    $13 AS CARD_ID,
    $14 AS CARD_TYPE,
    $15 AS CARD_NETWORK,
    $16 AS CARD_LAST4,
    $17 AS MERCHANT_ID,
    $18 AS MERCHANT_NAME,
    $19 AS MERCHANT_CATEGORY,
    $20 AS MCC,
    $21 AS MERCHANT_CITY,
    $22 AS MERCHANT_STATE,
    $23 AS BRANCH_ID,
    $24 AS BRANCH_NAME,
    $25 AS BRANCH_CITY,
    $26 AS BRANCH_STATE,
    $27 AS TRANSACTION_TYPE,
    $28 AS CHANNEL,
    $29 AS STATUS,
    $30 AS CURRENCY,
    $31 AS AMOUNT,
    $32 AS SIGNED_AMOUNT,
    METADATA$FILENAME            AS SRC_FILE_NAME,
    METADATA$FILE_ROW_NUMBER     AS SRC_FILE_ROW_NUMBER,
    METADATA$FILE_LAST_MODIFIED  AS SRC_FILE_LAST_MODIFIED,
    METADATA$FILE_CONTENT_KEY    AS SRC_FILE_CONTENT_KEY,
    CURRENT_TIMESTAMP()          AS LOAD_TS,
    CURRENT_ROLE()               AS LOAD_ROLE,
    -- ARRAY_CONSTRUCT not string concat: preserves field positions and keeps
    -- NULL distinct from empty string, so two different rows cannot collide.
    MD5(TO_VARCHAR(ARRAY_CONSTRUCT(
      $1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,
      $17,$18,$19,$20,$21,$22,$23,$24,$25,$26,$27,$28,$29,$30,$31,$32)))
                                 AS RECORD_HASH
  FROM @PAYMENTS_DB.COMMON.STG_AZ_LANDING
)
FILE_FORMAT = (FORMAT_NAME = PAYMENTS_DB.COMMON.FF_CSV_STD);
-- ON_ERROR    = 'CONTINUE'
-- FORCE = TRUE;   -- load good rows, skip bad ones, capture below.
                            -- Alternatives: ABORT_STATEMENT (all-or-nothing),
                            -- SKIP_FILE (abandon the file).

-- ---------- Capture rejects ----------
-- JOB_ID => '_last' means "the most recent COPY into this table IN THIS SESSION".
-- That session dependency is why this must run immediately after the COPY,
-- and why both belong inside one stored procedure.
INSERT INTO RAW_TRANSACTIONS_REJECTS
SELECT ERROR, FILE, LINE, CHARACTER, CATEGORY, CODE, SQL_STATE,
       COLUMN_NAME, ROW_NUMBER, ROW_START_LINE, REJECTED_RECORD,
       CURRENT_TIMESTAMP(), LAST_QUERY_ID()
FROM TABLE(VALIDATE(RAW_TRANSACTIONS, JOB_ID => '_last'));

-- ---------- Verify ----------
SELECT COUNT(*) AS row_count FROM RAW_TRANSACTIONS;          -- expect 5000
SELECT COUNT(*) AS reject_count FROM RAW_TRANSACTIONS_REJECTS;

-- Load reconciliation: file, count, line range, when, by whom
SELECT SRC_FILE_NAME,
       COUNT(*)                 AS rows_loaded,
       MIN(SRC_FILE_ROW_NUMBER) AS first_line,
       MAX(SRC_FILE_ROW_NUMBER) AS last_line,
       MAX(LOAD_TS)             AS loaded_at,
       MAX(LOAD_ROLE)           AS loaded_by
FROM RAW_TRANSACTIONS GROUP BY 1;

-- Platform's own record. ROW_PARSED vs ROW_COUNT: a gap means rows were skipped.
SELECT FILE_NAME, STATUS, ROW_COUNT, ROW_PARSED,
       ERROR_COUNT, FIRST_ERROR_MESSAGE, LAST_LOAD_TIME
FROM TABLE(INFORMATION_SCHEMA.COPY_HISTORY(
  TABLE_NAME => 'PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS',
  START_TIME => DATEADD(hour, -2, CURRENT_TIMESTAMP())));


SELECT COUNT(DISTINCT(TRANSACTION_ID)) FROM RAW_TRANSACTIONS;

DELETE FROM RAW_TRANSACTIONS;