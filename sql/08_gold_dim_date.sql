/* =============================================================
   08 - Gold: DIM_DATE
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: *** NO *** - the INSERT would double the rows.
   ============================================================= */

USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.GOLD;

CREATE OR REPLACE TABLE DIM_DATE (
  DATE_SK        NUMBER(8)  NOT NULL,   -- smart key: 20260801 for 1 Aug 2026.
                                        -- The ONE place a meaningful surrogate
                                        -- key is standard practice: sorts
                                        -- correctly, readable when debugging,
                                        -- and derived arithmetically so the
                                        -- fact needs NO join to resolve it.
  FULL_DATE      DATE       NOT NULL,
  DAY_OF_MONTH   NUMBER(2)  NOT NULL,
  DAY_NAME       VARCHAR(9) NOT NULL,
  DAY_OF_WEEK    NUMBER(1)  NOT NULL,
  IS_WEEKEND     BOOLEAN    NOT NULL,
  WEEK_OF_YEAR   NUMBER(2)  NOT NULL,
  MONTH_NUMBER   NUMBER(2)  NOT NULL,
  MONTH_NAME     VARCHAR(9) NOT NULL,
  MONTH_YEAR     VARCHAR(7) NOT NULL,
  QUARTER_NUMBER NUMBER(1)  NOT NULL,
  QUARTER_NAME   VARCHAR(7) NOT NULL,
  YEAR_NUMBER    NUMBER(4)  NOT NULL,
  FISCAL_YEAR    NUMBER(4)  NOT NULL,   -- Indian fiscal year: Apr-Mar
  FISCAL_QUARTER NUMBER(1)  NOT NULL,
  CONSTRAINT PK_DIM_DATE PRIMARY KEY (DATE_SK)
)
COMMENT = 'Gold: date dimension 2020-2030, Indian fiscal year (Apr-Mar)';

-- GENERATED, not derived from the fact. A date dimension must be CONTIGUOUS:
-- if no transaction occurred on 14 March that date must still exist, or a
-- time series shows 13 March followed by 15 March.
INSERT INTO DIM_DATE
WITH date_spine AS (
  -- TABLE(GENERATOR(ROWCOUNT => n)) produces n rows from nothing.
  -- SEQ4() gives each row an incrementing integer starting at 0.
  SELECT DATEADD(day, SEQ4(), '2020-01-01'::DATE) AS d
  FROM TABLE(GENERATOR(ROWCOUNT => 4018))   -- 2020-01-01 .. 2030-12-31
)
SELECT
  TO_NUMBER(TO_CHAR(d, 'YYYYMMDD')),
  d, DAY(d), DAYNAME(d), DAYOFWEEK(d), DAYOFWEEK(d) IN (0, 6),
  WEEKOFYEAR(d), MONTH(d), MONTHNAME(d), TO_CHAR(d, 'YYYY-MM'),
  QUARTER(d), 'Q' || QUARTER(d) || '-' || YEAR(d), YEAR(d),
  CASE WHEN MONTH(d) >= 4 THEN YEAR(d) ELSE YEAR(d) - 1 END,
  CASE WHEN MONTH(d) BETWEEN 4 AND 6 THEN 1
       WHEN MONTH(d) BETWEEN 7 AND 9 THEN 2
       WHEN MONTH(d) BETWEEN 10 AND 12 THEN 3
       ELSE 4 END
FROM date_spine;

SELECT COUNT(*) AS days, MIN(FULL_DATE), MAX(FULL_DATE) FROM DIM_DATE;
SELECT * FROM DIM_DATE WHERE FULL_DATE = '2026-08-01';
