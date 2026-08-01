/* =============================================================
   03 - File format, Azure storage integration, external stage
   Run as    : ACCOUNTADMIN (integration) then FR_PAYMENTS_ENGINEER
   Rerunnable: YES

   ARCHITECTURE
     ADLS Gen2 (Azure)  ->  external stage  ->  COPY INTO  ->  Bronze table
                              ^
                    storage integration (Entra ID trust, no secrets)

   A STAGE HOLDS NO DATA. It is a pointer: a path plus how to authenticate.
   Data only enters Snowflake when COPY INTO runs.
   ============================================================= */

-- ---------- File format (the parsing spec; = DML in Ab Initio) ----------
USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.COMMON;

CREATE OR REPLACE FILE FORMAT FF_CSV_STD
  TYPE                         = CSV
  FIELD_DELIMITER              = ','
  RECORD_DELIMITER             = '\r\n'   -- file written on Windows (CRLF).
                                          -- Omit this and a stray \r sticks to
                                          -- the last column and breaks casts.
  SKIP_HEADER                  = 1        -- also discards the UTF-8 BOM
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'      -- quoted values may contain commas
  NULL_IF                      = ('', 'NULL', 'null', 'N/A')
  EMPTY_FIELD_AS_NULL          = TRUE     -- ATM rows have blank card fields;
                                          -- without this they load as '' and
                                          -- IS NULL checks silently return 0
  TRIM_SPACE                   = TRUE
  ERROR_ON_COLUMN_COUNT_MISMATCH = TRUE   -- fail loudly on a truncated file
  ENCODING                     = 'UTF8'
  COMMENT                      = 'Standard CSV: comma, quoted, header row, CRLF';

-- ---------- Storage integration: Entra ID trust, no SAS token ----------
-- Only ACCOUNTADMIN can create this. That is deliberate: it grants access
-- to an external system.
USE ROLE ACCOUNTADMIN;

CREATE OR REPLACE STORAGE INTEGRATION AZ_PAYMENTS_INT
  TYPE                      = EXTERNAL_STAGE
  STORAGE_PROVIDER          = 'AZURE'
  AZURE_TENANT_ID           = 'a107ead3-8ab8-4404-8c10-a2c1537dd4b3'      -- <<< REPLACE
  ENABLED                   = TRUE
  STORAGE_ALLOWED_LOCATIONS = ('azure://satraingen2.blob.core.windows.net/landing/')
  COMMENT                   = 'Trust to ADLS Gen2 landing container';
  -- STORAGE_ALLOWED_LOCATIONS is the security boundary: a stage using this
  -- integration cannot be pointed anywhere outside these prefixes.
  -- Note: blob.core.windows.net, NOT dfs. - ADLS Gen2 is reached via blob here.

/* MANUAL STEPS, in this order:
   1. DESC STORAGE INTEGRATION AZ_PAYMENTS_INT;
   2. Open AZURE_CONSENT_URL in a browser, sign in, Accept.
      THIS is the moment Snowflake's service principal is created in your tenant.
      Before this, there is nothing in Azure to grant permission to.
   3. Azure portal -> storage account -> Access Control (IAM) -> Add role assignment
        Role   : Storage Blob Data Contributor   (NOT "Storage Account Contributor")
        Member : search the part of AZURE_MULTI_TENANT_APP_NAME BEFORE the underscore
   4. Wait ~5 min for propagation.
*/
DESC STORAGE INTEGRATION AZ_PAYMENTS_INT;

-- The engineer role cannot use an integration it was not granted.
-- Missing this produces "integration does not exist or not authorized",
-- which looks like a broken integration but is just a missing grant.
GRANT USAGE ON INTEGRATION AZ_PAYMENTS_INT TO ROLE FR_PAYMENTS_ENGINEER;

-- ---------- External stage ----------
USE ROLE FR_PAYMENTS_ENGINEER;
USE SCHEMA PAYMENTS_DB.COMMON;

CREATE OR REPLACE STAGE STG_AZ_LANDING
  STORAGE_INTEGRATION = AZ_PAYMENTS_INT
  URL                 = 'azure://satraingen2.blob.core.windows.net/landing/_raw/'
  COMMENT             = 'External stage over ADLS Gen2 landing container';
  -- Deliberately NO FILE_FORMAT attached. The stage stays a dumb pointer and
  -- each COPY states its own parsing rules. Attach a format to the stage only
  -- when the stage is single-purpose.

-- Verify the whole chain: consent + RBAC + integration + stage
LIST @STG_AZ_LANDING;

-- Query the file across the cloud boundary WITHOUT loading it.
-- Useful for profiling a file before it pollutes the warehouse.
SELECT $1 AS transaction_id, $2 AS transaction_datetime,
       $29 AS status, $31 AS amount
FROM @STG_AZ_LANDING/raw_transactions.csv
(FILE_FORMAT => PAYMENTS_DB.COMMON.FF_CSV_STD)
LIMIT 10;
