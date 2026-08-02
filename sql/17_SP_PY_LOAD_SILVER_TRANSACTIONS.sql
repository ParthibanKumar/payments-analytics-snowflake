USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.COMMON;

CREATE OR REPLACE PROCEDURE SP_LOAD_SILVER_TRANSACTIONS()
RETURNS VARIANT
LANGUAGE SQL
AS
$$
DECLARE
    v_run_id     VARCHAR;
    v_start_ts   TIMESTAMP_NTZ;
    v_end_ts     TIMESTAMP_NTZ;
    v_duration   NUMBER(10,2);
    v_rejected   NUMBER;
    v_merged     NUMBER;
    v_error      VARCHAR;
BEGIN
    v_run_id   := UUID_STRING();
    v_start_ts := CURRENT_TIMESTAMP();

    -- ========== STEP 1: quarantine rows that fail business rules ==========
    INSERT INTO PAYMENTS_DB.SILVER.TRANSACTIONS_REJECTS
    SELECT
        CASE
          WHEN TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) IS NULL
               THEN 'Invalid transaction timestamp format'
          WHEN TRY_TO_DECIMAL(AMOUNT, 18, 2) IS NULL
               THEN 'Invalid amount'
          WHEN TRY_TO_DECIMAL(SIGNED_AMOUNT, 18, 2) IS NULL
               THEN 'Invalid signed amount'
          WHEN TRIM(CUSTOMER_ID) IS NULL THEN 'Missing customer id'
          WHEN TRIM(ACCOUNT_ID)  IS NULL THEN 'Missing account id'
          WHEN TRIM(STATUS)      IS NULL THEN 'Missing status'
          ELSE 'Unknown validation failure'
        END,
        :v_run_id,
        CURRENT_TIMESTAMP(),
        TRANSACTION_ID, TRANSACTION_DATETIME, CUSTOMER_ID, CUSTOMER_NAME,
        CUSTOMER_DOB, CUSTOMER_EMAIL, CUSTOMER_CITY, CUSTOMER_STATE, CUSTOMER_SEGMENT,
        ACCOUNT_ID, ACCOUNT_TYPE, ACCOUNT_OPEN_DATE,
        CARD_ID, CARD_TYPE, CARD_NETWORK, CARD_LAST4,
        MERCHANT_ID, MERCHANT_NAME, MERCHANT_CATEGORY, MCC,
        MERCHANT_CITY, MERCHANT_STATE,
        BRANCH_ID, BRANCH_NAME, BRANCH_CITY, BRANCH_STATE,
        TRANSACTION_TYPE, CHANNEL, STATUS, CURRENCY, AMOUNT, SIGNED_AMOUNT,
        SRC_FILE_NAME, SRC_FILE_ROW_NUMBER
    FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS b
    WHERE (
            TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) IS NULL
         OR TRY_TO_DECIMAL(AMOUNT, 18, 2)              IS NULL
         OR TRY_TO_DECIMAL(SIGNED_AMOUNT, 18, 2)       IS NULL
         OR TRIM(CUSTOMER_ID) IS NULL
         OR TRIM(ACCOUNT_ID)  IS NULL
         OR TRIM(STATUS)      IS NULL
          )
      AND NOT EXISTS (
            SELECT 1 FROM PAYMENTS_DB.SILVER.TRANSACTIONS_REJECTS r
            WHERE r.TRANSACTION_ID      = b.TRANSACTION_ID
              AND r.SRC_FILE_NAME       = b.SRC_FILE_NAME
              AND r.SRC_FILE_ROW_NUMBER = b.SRC_FILE_ROW_NUMBER
          );

    v_rejected := SQLROWCOUNT;

    -- ========== STEP 2: merge the good rows ==========
    MERGE INTO PAYMENTS_DB.SILVER.TRANSACTIONS tgt
    USING (
        SELECT
            TRIM(TRANSACTION_ID)                                AS TRANSACTION_ID,
            TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME)          AS TRANSACTION_TS,
            TO_DATE(TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME)) AS TRANSACTION_DATE,
            TRIM(CUSTOMER_ID)                                   AS CUSTOMER_ID,
            TRIM(ACCOUNT_ID)                                    AS ACCOUNT_ID,
            NULLIF(TRIM(CARD_ID),     '')                       AS CARD_ID,
            NULLIF(TRIM(MERCHANT_ID), '')                       AS MERCHANT_ID,
            NULLIF(TRIM(BRANCH_ID),   '')                       AS BRANCH_ID,
            INITCAP(TRIM(TRANSACTION_TYPE))                     AS TRANSACTION_TYPE,
            INITCAP(TRIM(CHANNEL))                              AS CHANNEL,
            INITCAP(TRIM(STATUS))                               AS STATUS,
            UPPER(TRIM(CURRENCY))                               AS CURRENCY,
            TRY_TO_DECIMAL(AMOUNT,        18, 2)                AS AMOUNT,
            TRY_TO_DECIMAL(SIGNED_AMOUNT, 18, 2)                AS SIGNED_AMOUNT,
            UPPER(TRIM(STATUS)) = 'APPROVED'                    AS IS_APPROVED,
            UPPER(TRIM(STATUS)) = 'DECLINED'                    AS IS_DECLINED,
            SRC_FILE_NAME,
            SRC_FILE_ROW_NUMBER,
            LOAD_TS                                             AS BRONZE_LOAD_TS,
            RECORD_HASH
        FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
        WHERE TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) IS NOT NULL
          AND TRY_TO_DECIMAL(AMOUNT, 18, 2)              IS NOT NULL
          AND TRY_TO_DECIMAL(SIGNED_AMOUNT, 18, 2)       IS NOT NULL
          AND TRIM(CUSTOMER_ID) IS NOT NULL
          AND TRIM(ACCOUNT_ID)  IS NOT NULL
          AND TRIM(STATUS)      IS NOT NULL
    ) src
    ON tgt.TRANSACTION_ID = src.TRANSACTION_ID

    WHEN MATCHED AND tgt.RECORD_HASH <> src.RECORD_HASH THEN UPDATE SET
        tgt.TRANSACTION_TS   = src.TRANSACTION_TS,
        tgt.TRANSACTION_DATE = src.TRANSACTION_DATE,
        tgt.STATUS           = src.STATUS,
        tgt.AMOUNT           = src.AMOUNT,
        tgt.SIGNED_AMOUNT    = src.SIGNED_AMOUNT,
        tgt.IS_APPROVED      = src.IS_APPROVED,
        tgt.IS_DECLINED      = src.IS_DECLINED,
        tgt.SILVER_LOAD_TS   = CURRENT_TIMESTAMP(),
        tgt.RECORD_HASH      = src.RECORD_HASH

    WHEN NOT MATCHED THEN INSERT
        (TRANSACTION_ID, TRANSACTION_TS, TRANSACTION_DATE, CUSTOMER_ID, ACCOUNT_ID,
         CARD_ID, MERCHANT_ID, BRANCH_ID, TRANSACTION_TYPE, CHANNEL, STATUS, CURRENCY,
         AMOUNT, SIGNED_AMOUNT, IS_APPROVED, IS_DECLINED, SRC_FILE_NAME,
         SRC_FILE_ROW_NUMBER, BRONZE_LOAD_TS, SILVER_LOAD_TS, RECORD_HASH)
    VALUES
        (src.TRANSACTION_ID, src.TRANSACTION_TS, src.TRANSACTION_DATE, src.CUSTOMER_ID,
         src.ACCOUNT_ID, src.CARD_ID, src.MERCHANT_ID, src.BRANCH_ID, src.TRANSACTION_TYPE,
         src.CHANNEL, src.STATUS, src.CURRENCY, src.AMOUNT, src.SIGNED_AMOUNT,
         src.IS_APPROVED, src.IS_DECLINED, src.SRC_FILE_NAME, src.SRC_FILE_ROW_NUMBER,
         src.BRONZE_LOAD_TS, CURRENT_TIMESTAMP(), src.RECORD_HASH);

    v_merged   := SQLROWCOUNT;
    v_end_ts   := CURRENT_TIMESTAMP();
    v_duration := DATEDIFF(millisecond, v_start_ts, v_end_ts) / 1000.0;

    INSERT INTO PAYMENTS_DB.COMMON.PIPELINE_LOG
      (RUN_ID, PROCEDURE_NAME, STATUS, ROWS_AFFECTED, MESSAGE,
       EXECUTED_BY, START_TS, END_TS, DURATION_SEC)
    VALUES
      (:v_run_id, 'SP_LOAD_SILVER_TRANSACTIONS', 'SUCCESS', :v_merged,
       'Merged ' || :v_merged || ' rows, rejected ' || :v_rejected,
       CURRENT_ROLE(), :v_start_ts, :v_end_ts, :v_duration);

    RETURN OBJECT_CONSTRUCT('run_id', v_run_id,
                            'rows_merged',   v_merged,
                            'rows_rejected', v_rejected,
                            'duration_sec',  v_duration);

EXCEPTION
    WHEN OTHER THEN
        v_end_ts := CURRENT_TIMESTAMP();
        v_error  := 'SQLCODE ' || SQLCODE || ': ' || SQLERRM;
        INSERT INTO PAYMENTS_DB.COMMON.PIPELINE_LOG
          (RUN_ID, PROCEDURE_NAME, STATUS, MESSAGE, EXECUTED_BY, START_TS, END_TS)
        VALUES
          (:v_run_id, 'SP_LOAD_SILVER_TRANSACTIONS', 'FAILED', :v_error,
           CURRENT_ROLE(), :v_start_ts, :v_end_ts);
        RAISE;
END;
$$;








-- USE ROLE FR_PAYMENTS_ENGINEER;
-- USE WAREHOUSE WH_PAYMENTS_DEV;
-- USE SCHEMA PAYMENTS_DB.COMMON;

-- CREATE OR REPLACE PROCEDURE SP_PY_LOAD_SILVER_TRANSACTIONS()
-- RETURNS VARIANT
-- LANGUAGE PYTHON
-- RUNTIME_VERSION = '3.11'
-- PACKAGES = ('snowflake-snowpark-python')
-- HANDLER = 'main'
-- AS
-- $$
-- import uuid
-- from snowflake.snowpark.functions import col, trim, upper, initcap, iff, lit, when_matched, when_not_matched
-- from snowflake.snowpark.functions import try_cast, to_date, nullif, current_timestamp, current_role
-- from snowflake.snowpark.types import DecimalType, TimestampType

-- def main(session):
--     run_id = str(uuid.uuid4())
--     start_ts = session.sql("SELECT CURRENT_TIMESTAMP()").collect()[0][0]

--     try:
--         bronze = session.table("PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS")

--         src = bronze.select(
--             trim(col("TRANSACTION_ID")).alias("TRANSACTION_ID"),
--             try_cast(col("TRANSACTION_DATETIME"), TimestampType()).alias("TRANSACTION_TS"),
--             to_date(try_cast(col("TRANSACTION_DATETIME"), TimestampType())).alias("TRANSACTION_DATE"),
--             trim(col("CUSTOMER_ID")).alias("CUSTOMER_ID"),
--             trim(col("ACCOUNT_ID")).alias("ACCOUNT_ID"),
--             nullif(trim(col("CARD_ID")), lit("")).alias("CARD_ID"),
--             nullif(trim(col("MERCHANT_ID")), lit("")).alias("MERCHANT_ID"),
--             nullif(trim(col("BRANCH_ID")), lit("")).alias("BRANCH_ID"),
--             initcap(trim(col("TRANSACTION_TYPE"))).alias("TRANSACTION_TYPE"),
--             initcap(trim(col("CHANNEL"))).alias("CHANNEL"),
--             initcap(trim(col("STATUS"))).alias("STATUS"),
--             upper(trim(col("CURRENCY"))).alias("CURRENCY"),
--             try_cast(col("AMOUNT"), DecimalType(18, 2)).alias("AMOUNT"),
--             try_cast(col("SIGNED_AMOUNT"), DecimalType(18, 2)).alias("SIGNED_AMOUNT"),
--             (upper(trim(col("STATUS"))) == lit("APPROVED")).alias("IS_APPROVED"),
--             (upper(trim(col("STATUS"))) == lit("DECLINED")).alias("IS_DECLINED"),
--             col("SRC_FILE_NAME"),
--             col("SRC_FILE_ROW_NUMBER"),
--             col("LOAD_TS").alias("BRONZE_LOAD_TS"),
--             col("RECORD_HASH")
--         )

--         tgt = session.table("PAYMENTS_DB.SILVER.TRANSACTIONS")

--         result = tgt.merge(
--             src,
--             tgt["TRANSACTION_ID"] == src["TRANSACTION_ID"],
--             [
--                 when_matched(tgt["RECORD_HASH"] != src["RECORD_HASH"]).update({
--                     "TRANSACTION_TS":   src["TRANSACTION_TS"],
--                     "TRANSACTION_DATE": src["TRANSACTION_DATE"],
--                     "STATUS":           src["STATUS"],
--                     "AMOUNT":           src["AMOUNT"],
--                     "SIGNED_AMOUNT":    src["SIGNED_AMOUNT"],
--                     "IS_APPROVED":      src["IS_APPROVED"],
--                     "IS_DECLINED":      src["IS_DECLINED"],
--                     "SILVER_LOAD_TS":   current_timestamp(),
--                     "RECORD_HASH":      src["RECORD_HASH"]
--                 }),
--                 when_not_matched().insert({
--                     "TRANSACTION_ID":      src["TRANSACTION_ID"],
--                     "TRANSACTION_TS":      src["TRANSACTION_TS"],
--                     "TRANSACTION_DATE":    src["TRANSACTION_DATE"],
--                     "CUSTOMER_ID":         src["CUSTOMER_ID"],
--                     "ACCOUNT_ID":          src["ACCOUNT_ID"],
--                     "CARD_ID":             src["CARD_ID"],
--                     "MERCHANT_ID":         src["MERCHANT_ID"],
--                     "BRANCH_ID":           src["BRANCH_ID"],
--                     "TRANSACTION_TYPE":    src["TRANSACTION_TYPE"],
--                     "CHANNEL":             src["CHANNEL"],
--                     "STATUS":              src["STATUS"],
--                     "CURRENCY":            src["CURRENCY"],
--                     "AMOUNT":              src["AMOUNT"],
--                     "SIGNED_AMOUNT":       src["SIGNED_AMOUNT"],
--                     "IS_APPROVED":         src["IS_APPROVED"],
--                     "IS_DECLINED":         src["IS_DECLINED"],
--                     "SRC_FILE_NAME":       src["SRC_FILE_NAME"],
--                     "SRC_FILE_ROW_NUMBER": src["SRC_FILE_ROW_NUMBER"],
--                     "BRONZE_LOAD_TS":      src["BRONZE_LOAD_TS"],
--                     "SILVER_LOAD_TS":      current_timestamp(),
--                     "RECORD_HASH":         src["RECORD_HASH"]
--                 })
--             ]
--         )

--         rows_inserted = result.rows_inserted
--         rows_updated  = result.rows_updated

--         session.sql(f"""
--             INSERT INTO PAYMENTS_DB.COMMON.PIPELINE_LOG
--               (RUN_ID, PROCEDURE_NAME, STATUS, ROWS_AFFECTED, MESSAGE,
--                EXECUTED_BY, START_TS, END_TS, DURATION_SEC)
--             SELECT '{run_id}', 'SP_PY_LOAD_SILVER_TRANSACTIONS', 'SUCCESS',
--                    {rows_inserted + rows_updated},
--                    'Inserted {rows_inserted}, updated {rows_updated}',
--                    CURRENT_ROLE(), '{start_ts}', CURRENT_TIMESTAMP(),
--                    DATEDIFF(millisecond, '{start_ts}', CURRENT_TIMESTAMP()) / 1000.0
--         """).collect()

--         return {
--             'run_id':        run_id,
--             'rows_inserted': rows_inserted,
--             'rows_updated':  rows_updated
--         }

--     except Exception as e:
--         msg = str(e).replace("'", "''")
--         session.sql(f"""
--             INSERT INTO PAYMENTS_DB.COMMON.PIPELINE_LOG
--               (RUN_ID, PROCEDURE_NAME, STATUS, MESSAGE, EXECUTED_BY, START_TS, END_TS)
--             SELECT '{run_id}', 'SP_PY_LOAD_SILVER_TRANSACTIONS', 'FAILED',
--                    '{msg}', CURRENT_ROLE(), '{start_ts}', CURRENT_TIMESTAMP()
--         """).collect()
--         raise
-- $$;





CALL SP_LOAD_SILVER_TRANSACTIONS();


-- CALL SP_PY_LOAD_SILVER_TRANSACTIONS();



SELECT SRC_FILE_NAME, COUNT(*) 
FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS 
GROUP BY 1;

SELECT TRANSACTION_ID, TRANSACTION_DATETIME, CUSTOMER_ID, ACCOUNT_ID,
       TRANSACTION_TYPE, CHANNEL, STATUS, CURRENCY, AMOUNT, SIGNED_AMOUNT
FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
WHERE SRC_FILE_NAME LIKE '%NEW%';

SELECT TRANSACTION_ID,
       TRANSACTION_DATETIME,
       TRY_TO_TIMESTAMP_NTZ(TRANSACTION_DATETIME) AS parsed
FROM PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS
WHERE SRC_FILE_NAME LIKE '%NEW%';


SELECT * FROM PAYMENTS_DB.COMMON.PIPELINE_LOG;

SELECT TRY_TO_TIMESTAMP_NTZ('02/08/2026 20:36')                        AS default_format,
       TRY_TO_TIMESTAMP_NTZ('02/08/2026 20:36', 'DD/MM/YYYY HH24:MI')  AS with_format,
       TRY_TO_TIMESTAMP_NTZ('2025-11-11 23:44:18')                     AS iso_format;

SELECT * FROM PAYMENTS_DB.SILVER.TRANSACTIONS_REJECTS;