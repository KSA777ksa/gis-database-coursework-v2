-- =====================================================================
-- queries/07_index_metrics.sql — размеры, использование, селективность
-- =====================================================================

SELECT 'М1 · пользовательские индексы: размер и использование' AS metric;

SELECT indexrelname                                AS index_name,
       pg_size_pretty(pg_relation_size(indexrelid)) AS size,
       idx_scan, idx_tup_read, idx_tup_fetch
FROM pg_stat_user_indexes
WHERE schemaname = 'gis' AND indexrelname LIKE 'ix\_%'
ORDER BY pg_relation_size(indexrelid) DESC;


SELECT 'М2 · размеры таблиц и счётчики сканирований' AS metric;

SELECT relname,
       pg_size_pretty(pg_relation_size(relid))       AS heap,
       pg_size_pretty(pg_indexes_size(relid))        AS indexes,
       pg_size_pretty(pg_total_relation_size(relid)) AS total,
       seq_scan, idx_scan
FROM pg_stat_user_tables
WHERE schemaname = 'gis'
ORDER BY pg_total_relation_size(relid) DESC;


SELECT 'М3 · страницы и строки (обоснование BRIN)' AS metric;

SELECT c.relname, c.relpages, c.reltuples::bigint AS approx_rows
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'gis' AND c.relkind = 'r'
ORDER BY c.relpages DESC;


SELECT 'М4 · селективность предикатов бенчмарка' AS metric;

SELECT 'B1 work_order well_id=5' AS probe, count(*) AS rows,
       round(100.0 * count(*) / (SELECT count(*) FROM gis.work_order), 3) AS pct
FROM gis.work_order WHERE well_id = 5
UNION ALL
SELECT 'B2 tool_assignment tool_id=1', count(*),
       round(100.0 * count(*) / (SELECT count(*) FROM gis.tool_assignment), 3)
FROM gis.tool_assignment WHERE tool_id = 1
UNION ALL
SELECT 'B3 logging_run брак за неделю', count(*),
       round(100.0 * count(*) / (SELECT count(*) FROM gis.logging_run), 3)
FROM gis.logging_run
WHERE run_status IN ('Брак','Принят частично')
  AND started_at >= timestamptz '2025-06-08 00:00:00+05'
  AND started_at <  timestamptz '2025-06-15 00:00:00+05'
UNION ALL
SELECT 'B4 logging_run прихват/отказ', count(*),
       round(100.0 * count(*) / (SELECT count(*) FROM gis.logging_run), 3)
FROM gis.logging_run
WHERE qc_note IS NOT NULL
  AND to_tsvector('russian', qc_note) @@ to_tsquery('russian', 'прихват | отказ')
UNION ALL
SELECT 'B5 logging_run июнь 2025', count(*),
       round(100.0 * count(*) / (SELECT count(*) FROM gis.logging_run), 3)
FROM gis.logging_run
WHERE started_at >= timestamptz '2025-06-01 00:00:00+05'
  AND started_at <  timestamptz '2025-07-01 00:00:00+05';


SELECT 'М5 · доля строк в частичных индексах' AS metric;

SELECT (SELECT count(*) FROM gis.logging_run
         WHERE run_status IN ('Брак','Принят частично')) AS rows_in_partial_btree,
       (SELECT count(*) FROM gis.logging_run
         WHERE qc_note IS NOT NULL)                      AS rows_in_partial_gin,
       (SELECT count(*) FROM gis.logging_run)            AS rows_total;


SELECT 'М6 · физическая упорядоченность по времени (для BRIN)' AS metric;

SELECT round(corr(run_id, EXTRACT(epoch FROM started_at))::numeric, 4) AS corr_run_started
FROM gis.logging_run;