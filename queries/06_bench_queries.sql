-- =====================================================================
-- queries/06_bench_queries.sql
-- EXPLAIN (ANALYZE, BUFFERS): время в мс + прочитанные страницы.
-- Выполнить скрипт ДВА раза подряд; в отчёт брать второй прогон (кеш прогрет).
-- Настройки планировщика не подкручиваем.
-- =====================================================================

SET max_parallel_workers_per_gather = 0;
SET enable_seqscan = on;


SELECT 'B1 · наряд-заказы скважины 5 (ix_work_order_well)' AS benchmark;

EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, order_no, order_purpose, plan_start_date, plan_end_date, order_status
FROM gis.work_order
WHERE well_id = 5;


SELECT 'B2 · рейсы прибора 1 (ix_assignment_tool_run)' AS benchmark;

EXPLAIN (ANALYZE, BUFFERS)
SELECT run_id
FROM gis.tool_assignment
WHERE tool_id = 1;


SELECT 'B3 · проблемные рейсы за 08-14 июня 2025 (ix_run_defect_started)' AS benchmark;

EXPLAIN (ANALYZE, BUFFERS)
SELECT run_id, order_id, started_at, run_status, defect_reason, npt_hours
FROM gis.logging_run
WHERE run_status IN ('Брак', 'Принят частично')
  AND started_at >= timestamptz '2025-06-08 00:00:00+05'
  AND started_at <  timestamptz '2025-06-15 00:00:00+05';


SELECT 'B4 · приборы в рейсах с прихватом или отказом, расширенный Б5 (GIN)' AS benchmark;

EXPLAIN (ANALYZE, BUFFERS)
SELECT t.tool_model, t.serial_no, count(*) AS defect_runs
FROM gis.logging_run r
JOIN gis.tool_assignment ta ON ta.run_id  = r.run_id
JOIN gis.logging_tool   t  ON t.tool_id  = ta.tool_id
WHERE r.qc_note IS NOT NULL
  AND to_tsvector('russian', r.qc_note) @@ to_tsquery('russian', 'прихват | отказ')
GROUP BY t.tool_model, t.serial_no
ORDER BY defect_runs DESC;


--SELECT 'B5 · все рейсы за июнь 2025 (ix_run_started_brin)' AS benchmark;
--
--EXPLAIN (ANALYZE, BUFFERS)
--SELECT run_id, order_id, started_at, run_status
--FROM gis.logging_run
--WHERE started_at >= timestamptz '2025-06-01 00:00:00+05'
--  AND started_at <  timestamptz '2025-07-01 00:00:00+05';