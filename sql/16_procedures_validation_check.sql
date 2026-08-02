USE ROLE FR_PAYMENTS_ENGINEER;
USE WAREHOUSE WH_PAYMENTS_DEV;
USE SCHEMA PAYMENTS_DB.COMMON;

CREATE OR REPLACE PROCEDURE SP_CHECK_VALIDATION()
RETURNS VARIANT
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import json

def main(session):

    # call the validation procedure and grab its return value
    rows = session.sql("CALL PAYMENTS_DB.COMMON.SP_VALIDATE_SOURCES()").collect()

    payload = rows[0][0]                 # first row, first column = the VARIANT
    if isinstance(payload, str):         # VARIANT arrives as a JSON string
        payload = json.loads(payload)

    checks = payload['checks']
    failed = [c['table'] for c in checks if not (c['exists'] and c['row_check_passed'])]

    if failed:
        raise Exception(
            "Source validation FAILED for " + str(len(failed)) +
            " table(s): " + ", ".join(failed)
        )

    return {
        'status':        'PASSED',
        'tables_checked': len(checks)
    }
$$;

CALL SP_CHECK_VALIDATION();


-- DROP PROCEDURE IF EXISTS SP_HELLO();
-- DROP PROCEDURE IF EXISTS SP_HELLO_VARIANT();
-- DROP PROCEDURE IF EXISTS SP_COUNT_BRONZE();
-- DROP PROCEDURE IF EXISTS SP_TEST_ROWCOUNT();
-- DROP PROCEDURE IF EXISTS SP_TEST_ROWCOUNT_BROKEN();
-- DROP PROCEDURE IF EXISTS SP_TEST_ERROR();
-- DROP PROCEDURE IF EXISTS SP_TEST_RAISE();
-- DROP PROCEDURE IF EXISTS SP_LOG_DEMO();
-- DROP PROCEDURE IF EXISTS SP_PY_HELLO();
-- DROP PROCEDURE IF EXISTS SP_PY_COUNT_BRONZE();

SHOW PROCEDURES IN SCHEMA PAYMENTS_DB.COMMON;


