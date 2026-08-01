/* =============================================================
   01 - Account objects: warehouse, database, schemas
   Run as   : ACCOUNTADMIN (switches to SYSADMIN internally)
   Rerunnable: YES
   ============================================================= */

USE ROLE SYSADMIN;
-- Not ACCOUNTADMIN. Whichever role is active at CREATE time OWNS the object
-- forever. Objects should be owned by the object branch of the role tree.

-- Compute. Separate from storage: dropping this loses no data.
-- AUTO_SUSPEND + AUTO_RESUME is the primary cost control in Snowflake.
CREATE WAREHOUSE IF NOT EXISTS WH_PAYMENTS_DEV
  WAREHOUSE_SIZE      = 'XSMALL'      -- 1 credit/hour; each size up doubles it
  AUTO_SUSPEND        = 60            -- seconds idle before parking
  AUTO_RESUME         = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT             = 'Dev compute for payments platform';

CREATE DATABASE IF NOT EXISTS PAYMENTS_DB
  COMMENT = 'Payments analytics platform';

-- Medallion layers
CREATE SCHEMA IF NOT EXISTS PAYMENTS_DB.BRONZE COMMENT = 'Raw landed data, no transformation';
CREATE SCHEMA IF NOT EXISTS PAYMENTS_DB.SILVER COMMENT = 'Cleansed, typed, conformed entities';
CREATE SCHEMA IF NOT EXISTS PAYMENTS_DB.GOLD   COMMENT = 'Star schema for consumption';
CREATE SCHEMA IF NOT EXISTS PAYMENTS_DB.COMMON COMMENT = 'Stages, file formats, procedures';

-- Every new database gets a PUBLIC schema visible to the PUBLIC role.
-- Drop it so nothing lands somewhere world-readable by accident.
DROP SCHEMA IF EXISTS PAYMENTS_DB.PUBLIC;

-- Verify
SHOW WAREHOUSES LIKE 'WH_PAYMENTS%';
SHOW SCHEMAS IN DATABASE PAYMENTS_DB;
SELECT CURRENT_ROLE(), CURRENT_WAREHOUSE(), CURRENT_DATABASE(), CURRENT_SCHEMA();
