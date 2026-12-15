-- =====================================================================
-- mart/14_mart_queries.sql
-- Проверки витрины (М1-М5) и бизнес-агрегаты на звезде (М6-М7).
-- =====================================================================

SELECT 'М1 · сверка витрины с OLTP: строки и суммы мер' AS check;

WITH o AS (SELECT count(*) n, sum(recorded_m) m, sum(cost_rub) c, sum(npt_hours) h FROM gis.logging_run),
     f AS (SELECT count(*) n, sum(recorded_m) m, sum(cost_rub) c, sum(npt_hours) h FROM mart.fact_logging_run)
SELECT o.n AS oltp_rows, f.n AS mart_rows,
       o.m AS oltp_meters, f.m AS mart_meters,
       o.c AS oltp_cost,   f.c AS mart_cost,
       CASE WHEN o.n = f.n AND o.m = f.m AND o.h = f.h
                 AND o.c IS NOT DISTINCT FROM f.c
            THEN 'PASS' ELSE 'FAIL' END AS result
FROM o, f;


SELECT 'М2 · SCD-2 наглядно: две версии скважины 5' AS check;

SELECT well_sk, well_id, well_no, well_status, effective_from, effective_to, is_current
FROM mart.dim_well
WHERE well_id = 5
ORDER BY effective_from;

SELECT versions, count(*) AS wells
FROM (SELECT well_id, count(*) AS versions FROM mart.dim_well GROUP BY well_id) t
GROUP BY versions
ORDER BY versions;


SELECT 'М3 · контроль версий: пересечения, разрывы, флаг is_current' AS check;

SELECT
  (SELECT count(*)
     FROM mart.dim_well a
     JOIN mart.dim_well b ON a.well_id = b.well_id AND a.well_sk < b.well_sk
                         AND a.effective_from <= b.effective_to
                         AND b.effective_from <= a.effective_to)          AS overlaps,
  (SELECT count(*) FROM mart.dim_well d
    WHERE NOT d.is_current
      AND NOT EXISTS (SELECT 1 FROM mart.dim_well n
                       WHERE n.well_id = d.well_id
                         AND n.effective_from = d.effective_to + 1))       AS gaps,
  (SELECT count(*) FROM mart.dim_well WHERE is_current)                    AS current_versions,
  (SELECT count(*) FROM gis.well)                                          AS wells_total;


SELECT 'М4 · фонд скважин на две даты (point-in-time)' AS check;

SELECT p.report_date, w.well_status, count(*) AS wells
FROM (VALUES (DATE '2016-06-01'), (DATE '2026-12-15')) AS p(report_date)
JOIN mart.dim_well w ON p.report_date BETWEEN w.effective_from AND w.effective_to
GROUP BY p.report_date, w.well_status
ORDER BY p.report_date, wells DESC;


SELECT 'М5 · атрибуция фактов: рейс без версии и рейсы в фазе бурения' AS check;

SELECT count(*) AS runs_without_version
FROM gis.logging_run r
JOIN gis.work_order o ON o.order_id = r.order_id
WHERE NOT EXISTS (
    SELECT 1 FROM mart.dim_well d
    WHERE d.well_id = o.well_id
      AND r.started_at::date BETWEEN d.effective_from AND d.effective_to);

SELECT d.well_status, count(*) AS runs, sum(f.recorded_m) AS meters
FROM mart.fact_logging_run f
JOIN mart.dim_well d ON d.well_sk = f.well_sk
GROUP BY d.well_status
ORDER BY runs DESC;


SELECT 'М6 · звезда: брак и руб./м по месторождению и году' AS check;

SELECT d.field_name, t.year_no,
       count(*)                                                   AS runs,
       sum(f.recorded_m)                                           AS meters,
       round(100.0 * count(*) FILTER (WHERE f.is_defect) / count(*), 1) AS defect_pct,
       round(sum(f.cost_rub)
             / nullif(sum(f.recorded_m) FILTER (WHERE NOT f.is_wip AND NOT f.is_defect), 0), 2) AS rub_per_m
FROM mart.fact_logging_run f
JOIN mart.dim_well d ON d.well_sk = f.well_sk
JOIN mart.dim_date t ON t.date_sk = f.date_sk
GROUP BY d.field_name, t.year_no
ORDER BY d.field_name, t.year_no;


SELECT 'М7 · звезда: качество подрядчиков (сверка с Q2)' AS check;

SELECT c.contractor_name,
       count(*)                                                        AS runs,
       round(100.0 * count(*) FILTER (WHERE f.is_defect) / count(*), 1)  AS defect_pct,
       round(100.0 * count(*) FILTER (WHERE f.is_repeat) / count(*), 1)  AS repeat_pct,
       round(sum(f.npt_hours) * 1000 / nullif(sum(f.recorded_m), 0), 2)  AS npt_per_1000m
FROM mart.fact_logging_run f
JOIN mart.dim_contractor c ON c.contractor_sk = f.contractor_sk
WHERE NOT f.is_wip
GROUP BY c.contractor_name
ORDER BY defect_pct;