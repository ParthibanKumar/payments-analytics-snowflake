/* =============================================================
   15 - Validation procedures (Python / Snowpark)
   Run as    : FR_PAYMENTS_ENGINEER
   Rerunnable: YES - CREATE OR REPLACE is deployment, CALL is execution

   WHY PYTHON HERE AND SQL ELSEWHERE
     Iteration over a list of tables, per-item error isolation via try/except
     inside the loop, and structured nested output. Snowflake Scripting would
     need a cursor or five copy-pasted blocks, and its EXCEPTION block sits at
     the end of the procedure so the first failure ends the run.
   ============================================================= */


USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.COMMON;

CREATE OR REPLACE PROCEDURE SP_VALIDATE_SOURCES()
RETURNS VARIANT
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
def main(session):
    # table name -> minimum acceptable row count
    required = {
        'PAYMENTS_DB.BRONZE.RAW_TRANSACTIONS': 1,
        'PAYMENTS_DB.SILVER.TRANSACTIONS':     1,
        'PAYMENTS_DB.SILVER.CUSTOMERS':        1,
        'PAYMENTS_DB.GOLD.DIM_CUSTOMER':       1,
        'PAYMENTS_DB.GOLD.FCT_TRANSACTIONS':   1
    }

    results = []

    for table, min_rows in required.items():
        check = {'table': table, 'exists': False, 'row_count': None,
                 'row_check_passed': False, 'error': None}
        try:
            rows = session.sql("SELECT COUNT(*) AS N FROM " + table).collect()
            check['exists'] = True
            check['row_count'] = rows[0]['N']
            check['row_check_passed'] = check['row_count'] >= min_rows
            if not check['row_check_passed']:
                check['error'] = "Expected at least " + str(min_rows) + " row(s), found " + str(check['row_count'])
        except Exception as e:
            check['error'] = str(e)
        results.append(check)

    passed = all(c['exists'] and c['row_check_passed'] for c in results)

    return {'status': 'PASSED' if passed else 'FAILED', 'checks': results}
$$;

CALL SP_VALIDATE_SOURCES();