create or replace task PAYMENTS_DB.COMMON.T_01_VALIDATE
	warehouse=WH_PAYMENTS_DEV
	schedule='USING CRON 0 2 1 1 * UTC'
	COMMENT='Root task: validate source tables before the pipeline runs'
	as CALL PAYMENTS_DB.COMMON.SP_CHECK_VALIDATION();