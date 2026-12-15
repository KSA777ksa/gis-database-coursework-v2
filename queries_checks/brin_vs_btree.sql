-- =====================================================================
-- queries_checks/08_brin_vs_btree.sql
-- Временный B-tree по started_at против постоянного BRIN.
-- =====================================================================

SELECT 'Опыт · B-tree против BRIN на диапазоне за июнь 2025' AS probe;

CREATE INDEX ix_tmp_run_started_btree ON gis.logging_run (started_at);
ANALYZE gis.logging_run;

EXPLAIN (ANALYZE, BUFFERS)
SELECT run_id, order_id, started_at, run_status
FROM gis.logging_run
WHERE started_at >= timestamptz '2025-06-01 00:00:00+05'
  AND started_at <  timestamptz '2025-07-01 00:00:00+05';

SELECT pg_size_pretty(pg_relation_size('gis.ix_tmp_run_started_btree')) AS btree_size,
       pg_size_pretty(pg_relation_size('gis.ix_run_started_brin'))      AS brin_size;

DROP INDEX gis.ix_tmp_run_started_btree;
ANALYZE gis.logging_run;