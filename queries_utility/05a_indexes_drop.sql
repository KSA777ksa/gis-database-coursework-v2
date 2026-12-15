-- Снятие пользовательских индексов: нужно для чистого замера «до».
DROP INDEX IF EXISTS gis.ix_run_started_brin;
DROP INDEX IF EXISTS gis.ix_run_qc_note_gin;
DROP INDEX IF EXISTS gis.ix_run_defect_started;
DROP INDEX IF EXISTS gis.ix_assignment_tool_run;
DROP INDEX IF EXISTS gis.ix_work_order_well;

ANALYZE gis.work_order;
ANALYZE gis.tool_assignment;
ANALYZE gis.logging_run;