/* =============================================================
   06 - Silver: DDL for six conformed entity tables
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: CREATE OR REPLACE - safe here, but DESTROYS DATA.
               Use ALTER TABLE for changes once populated.

   DESIGN: entity split (not one flat table)
     Bronze = one wide denormalised row per transaction
     Silver = one row per ENTITY, deduplicated, cleansed, typed
     Gold   = surrogate keys + history

   Each attribute is cleansed exactly ONCE, in the table that owns it.

   CONSTRAINTS: Snowflake enforces only NOT NULL. PRIMARY KEY, UNIQUE and
   FOREIGN KEY are metadata - accepted and ignored. Declared anyway for
   documentation, BI relationship detection and optimizer hints.
   Uniqueness must be enforced by the load logic.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.SILVER;

-- ---------- 1. TRANSACTIONS ----------
CREATE OR REPLACE TABLE TRANSACTIONS (
  TRANSACTION_ID        VARCHAR        NOT NULL,
  TRANSACTION_TS        TIMESTAMP_NTZ  NOT NULL,
  TRANSACTION_DATE      DATE           NOT NULL,  -- derived; join key to DIM_DATE
  CUSTOMER_ID           VARCHAR        NOT NULL,
  ACCOUNT_ID            VARCHAR        NOT NULL,
  CARD_ID               VARCHAR,                  -- nullable: ATM/transfer rows
  MERCHANT_ID           VARCHAR,                  -- nullable: withdrawals etc
  BRANCH_ID             VARCHAR,                  -- nullable: online rows
  TRANSACTION_TYPE      VARCHAR        NOT NULL,
  CHANNEL               VARCHAR        NOT NULL,
  STATUS                VARCHAR        NOT NULL,
  CURRENCY              VARCHAR        NOT NULL,
  AMOUNT                DECIMAL(18,2)  NOT NULL,  -- DECIMAL not FLOAT: binary
  SIGNED_AMOUNT         DECIMAL(18,2)  NOT NULL,  -- float cannot hold 0.10
                                                  -- exactly and sums drift
  IS_APPROVED           BOOLEAN        NOT NULL,
  IS_DECLINED           BOOLEAN        NOT NULL,
  SRC_FILE_NAME         VARCHAR,
  SRC_FILE_ROW_NUMBER   NUMBER,
  BRONZE_LOAD_TS        TIMESTAMP_NTZ,
  SILVER_LOAD_TS        TIMESTAMP_NTZ  NOT NULL,
  RECORD_HASH           VARCHAR,
  CONSTRAINT PK_SILVER_TRANSACTIONS PRIMARY KEY (TRANSACTION_ID)
)
COMMENT = 'Silver: cleansed typed transactions. Grain: one row per transaction';

-- ---------- 2. CUSTOMERS ----------
CREATE OR REPLACE TABLE CUSTOMERS (
  CUSTOMER_ID         VARCHAR       NOT NULL,
  CUSTOMER_NAME       VARCHAR       NOT NULL,
  CUSTOMER_DOB        DATE,
  CUSTOMER_EMAIL      VARCHAR,
  CUSTOMER_CITY       VARCHAR,
  CUSTOMER_STATE      VARCHAR,
  CUSTOMER_SEGMENT    VARCHAR,
  SOURCE_LAST_SEEN_TS TIMESTAMP_NTZ NOT NULL,  -- ts of latest transaction;
                                               -- decides which version is current
  SILVER_LOAD_TS      TIMESTAMP_NTZ NOT NULL,
  ATTRIBUTE_HASH      VARCHAR       NOT NULL,  -- MD5 of descriptive attributes
                                               -- only. Gold's Type 2 MERGE
                                               -- compares ONE column instead of
                                               -- six IS DISTINCT FROM tests.
  CONSTRAINT PK_SILVER_CUSTOMERS PRIMARY KEY (CUSTOMER_ID)
)
COMMENT = 'Silver: one row per customer, current state';

-- ---------- 3. ACCOUNTS ----------
CREATE OR REPLACE TABLE ACCOUNTS (
  ACCOUNT_ID          VARCHAR       NOT NULL,
  CUSTOMER_ID         VARCHAR       NOT NULL,
  ACCOUNT_TYPE        VARCHAR,
  ACCOUNT_OPEN_DATE   DATE,
  SOURCE_LAST_SEEN_TS TIMESTAMP_NTZ NOT NULL,
  SILVER_LOAD_TS      TIMESTAMP_NTZ NOT NULL,
  ATTRIBUTE_HASH      VARCHAR       NOT NULL,
  CONSTRAINT PK_SILVER_ACCOUNTS PRIMARY KEY (ACCOUNT_ID),
  CONSTRAINT FK_SILVER_ACCOUNTS_CUSTOMER
    FOREIGN KEY (CUSTOMER_ID) REFERENCES CUSTOMERS (CUSTOMER_ID)
)
COMMENT = 'Silver: one row per account';

-- ---------- 4. CARDS ----------
CREATE OR REPLACE TABLE CARDS (
  CARD_ID             VARCHAR       NOT NULL,
  ACCOUNT_ID          VARCHAR,
  CARD_TYPE           VARCHAR,
  CARD_NETWORK        VARCHAR,
  CARD_LAST4          VARCHAR,                 -- PII: masking policy applied later
  SOURCE_LAST_SEEN_TS TIMESTAMP_NTZ NOT NULL,
  SILVER_LOAD_TS      TIMESTAMP_NTZ NOT NULL,
  ATTRIBUTE_HASH      VARCHAR       NOT NULL,
  CONSTRAINT PK_SILVER_CARDS PRIMARY KEY (CARD_ID),
  CONSTRAINT FK_SILVER_CARDS_ACCOUNT
    FOREIGN KEY (ACCOUNT_ID) REFERENCES ACCOUNTS (ACCOUNT_ID)
)
COMMENT = 'Silver: one row per card';

-- ---------- 5. MERCHANTS ----------
CREATE OR REPLACE TABLE MERCHANTS (
  MERCHANT_ID         VARCHAR       NOT NULL,
  MERCHANT_NAME       VARCHAR,
  MERCHANT_CATEGORY   VARCHAR,
  MCC                 VARCHAR,                 -- VARCHAR not NUMBER: it is a
                                               -- code, leading zeros matter
                                               -- (0742 = veterinary services)
  MERCHANT_CITY       VARCHAR,
  MERCHANT_STATE      VARCHAR,
  SOURCE_LAST_SEEN_TS TIMESTAMP_NTZ NOT NULL,
  SILVER_LOAD_TS      TIMESTAMP_NTZ NOT NULL,
  ATTRIBUTE_HASH      VARCHAR       NOT NULL,
  CONSTRAINT PK_SILVER_MERCHANTS PRIMARY KEY (MERCHANT_ID)
)
COMMENT = 'Silver: one row per merchant';

-- ---------- 6. BRANCHES ----------
CREATE OR REPLACE TABLE BRANCHES (
  BRANCH_ID           VARCHAR       NOT NULL,
  BRANCH_NAME         VARCHAR,
  BRANCH_CITY         VARCHAR,
  BRANCH_STATE        VARCHAR,
  SOURCE_LAST_SEEN_TS TIMESTAMP_NTZ NOT NULL,
  SILVER_LOAD_TS      TIMESTAMP_NTZ NOT NULL,
  ATTRIBUTE_HASH      VARCHAR       NOT NULL,
  CONSTRAINT PK_SILVER_BRANCHES PRIMARY KEY (BRANCH_ID)
)
COMMENT = 'Silver: one row per branch';


USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.SILVER;

CREATE OR REPLACE TABLE TRANSACTIONS_REJECTS (
  -- reject metadata
  REJECT_REASON         VARCHAR,
  RUN_ID                VARCHAR,
  REJECTED_TS           TIMESTAMP_NTZ,
  -- the original Bronze row, untransformed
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
  -- lineage carried from Bronze
  SRC_FILE_NAME         VARCHAR,
  SRC_FILE_ROW_NUMBER   NUMBER
)
COMMENT = 'Silver quarantine: rows failing business-rule validation, stored as-is';