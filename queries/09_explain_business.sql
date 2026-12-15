-- =====================================================================
-- queries/09_explain_business.sql
-- Три плана: два подтверждают работу индексов, третий — честный
-- контрпример (агрегат по всему объёму, Seq Scan оптимален).
-- =====================================================================

SET max_parallel_workers_per_gather = 0;
SET enable_seqscan = on;


-- E1 · Q1: ожидаем Index Scan по ix_work_order_well внутри подзапросов
EXPLAIN (ANALYZE, BUFFERS)
WITH w AS (
    SELECT f.field_name, x.well_no,
           (SELECT max(r.accepted_at)
              FROM gis.work_order o JOIN gis.logging_run r ON r.order_id = o.order_id
             WHERE o.well_id = x.well_id AND r.run_status = 'Принят') AS last_ok,
           (SELECT r.run_status
              FROM gis.work_order o JOIN gis.logging_run r ON r.order_id = o.order_id
             WHERE o.well_id = x.well_id
             ORDER BY r.started_at DESC LIMIT 1)                        AS last_status
    FROM gis.well x
    JOIN gis.field f ON f.field_id = x.field_id
    WHERE x.well_status = 'Действующая'
)
SELECT field_name, well_no, last_ok, last_status
FROM w
WHERE last_ok IS NULL
   OR last_status = 'Брак'
   OR DATE '2026-12-15' - last_ok > 730;


-- E2 · Q5: ожидаем Bitmap Index Scan по ix_run_qc_note_gin в CTE bad
EXPLAIN (ANALYZE, BUFFERS)
WITH bad AS MATERIALIZED (
    SELECT r.run_id
    FROM gis.logging_run r
    WHERE r.qc_note IS NOT NULL
      AND to_tsvector('russian', r.qc_note) @@ to_tsquery('russian', 'прихват | отказ')
)
SELECT t.tool_model, t.serial_no,
       count(*)        AS runs_total,
       count(b.run_id) AS stuck_or_fail_runs
FROM gis.logging_tool t
JOIN gis.tool_assignment ta ON ta.tool_id = t.tool_id
JOIN gis.logging_run r      ON r.run_id  = ta.run_id
LEFT JOIN bad b             ON b.run_id  = r.run_id
WHERE t.calibration_due_date <= DATE '2026-12-15' + 30
GROUP BY t.tool_id, t.tool_model, t.serial_no;


-- E3 · Q2: ожидаем Seq Scan + Hash Join — агрегат по всем рейсам
EXPLAIN (ANALYZE, BUFFERS)
SELECT f.field_name, c.contractor_name,
       count(*)                                     AS runs,
       count(*) FILTER (WHERE r.run_status = 'Брак') AS defect
FROM gis.logging_run r
JOIN gis.work_order o ON o.order_id      = r.order_id
JOIN gis.crew      cr ON cr.crew_id      = o.crew_id
JOIN gis.contractor c ON c.contractor_id = cr.contractor_id
JOIN gis.well       w ON w.well_id       = o.well_id
JOIN gis.field      f ON f.field_id      = w.field_id
WHERE r.run_status <> 'В работе'
GROUP BY 1, 2;