/* =============================================================
   99 - Teardown: drop everything this project created
   Run as: ACCOUNTADMIN

   Having a teardown script is a real production signal: it means the
   environment lifecycle was considered, not just the happy path.
   Also the fast path to rebuilding when the 30-day trial expires.
   ============================================================= */

USE ROLE ACCOUNTADMIN;

DROP DATABASE IF EXISTS PAYMENTS_DB;          -- cascades to all schemas/objects
DROP WAREHOUSE IF EXISTS WH_PAYMENTS_DEV;
DROP STORAGE INTEGRATION IF EXISTS AZ_PAYMENTS_INT;

USE ROLE USERADMIN;
DROP ROLE IF EXISTS FR_PAYMENTS_ENGINEER;
DROP ROLE IF EXISTS FR_PAYMENTS_ANALYST;
DROP ROLE IF EXISTS AR_PAYMENTS_COMMON_RW;
DROP ROLE IF EXISTS AR_PAYMENTS_BRONZE_RW;
DROP ROLE IF EXISTS AR_PAYMENTS_SILVER_RW;
DROP ROLE IF EXISTS AR_PAYMENTS_GOLD_RW;
DROP ROLE IF EXISTS AR_PAYMENTS_GOLD_READ;

-- Recovery within the Time Travel window (Enterprise: up to 90 days):
--   UNDROP DATABASE PAYMENTS_DB;
