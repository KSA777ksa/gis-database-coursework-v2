-- =====================================================================
-- queries/08_business_queries.sql
-- 5 запросов = 5 бизнес-вопросов из раздела 1.
-- Отчётная дата 2026-12-15, норматив давности ГИС 730 дней.
-- =====================================================================

SET max_parallel_workers_per_gather = 0;


-- Q1 · Б1 · Очередь скважин на ГИС.
-- Два одинаковых по конструкции коррелированных подзапроса:
-- дата последней приёмки и статус самого свежего рейса.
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
SELECT field_name, well_no, last_ok,
       DATE '2026-12-15' - last_ok AS days_ago,
       last_status,
       CASE WHEN last_ok IS NULL       THEN 'Нет принятых исследований'
            WHEN last_status = 'Брак'  THEN 'Последний рейс забракован'
            ELSE 'Просрочен норматив давности' END AS queue_reason
FROM w
WHERE last_ok IS NULL
   OR last_status = 'Брак'
   OR DATE '2026-12-15' - last_ok > 730
ORDER BY days_ago DESC NULLS FIRST, field_name, well_no;


-- Q2 · Б2 · Рейтинг подрядчиков внутри каждого месторождения.
-- Только завершённые рейсы; доли через FILTER, место — RANK.
-- Бригада остаётся в JOIN: подрядчик определяется через неё.
WITH q AS (
    SELECT f.field_name, c.contractor_name,
           count(*) AS runs,
           round(100.0 * count(*) FILTER (WHERE r.run_status = 'Брак') / count(*), 1) AS defect_pct,
           round(100.0 * count(*) FILTER (WHERE r.run_type = 'Повторный') / count(*), 1) AS repeat_pct,
           round(sum(r.npt_hours) * 1000 / nullif(sum(r.recorded_m), 0), 2) AS npt_per_1000m
    FROM gis.logging_run r
    JOIN gis.work_order o ON o.order_id      = r.order_id
    JOIN gis.crew      cr ON cr.crew_id      = o.crew_id
    JOIN gis.contractor c ON c.contractor_id = cr.contractor_id
    JOIN gis.well       w ON w.well_id       = o.well_id
    JOIN gis.field      f ON f.field_id      = w.field_id
    WHERE r.run_status <> 'В работе'
    GROUP BY 1, 2
)
SELECT field_name, contractor_name, runs,
       defect_pct, repeat_pct, npt_per_1000m,
       RANK() OVER (PARTITION BY field_name ORDER BY defect_pct) AS rank_in_field
FROM q
ORDER BY field_name, rank_in_field;


-- Q3 · Б3 · Исполнение наряд-заказов.
-- Наряд закрыт = есть рейс 'Принят' с записанными кривыми.
-- В срок = приёмка не позже планового окончания.
-- Сложность программы: число методов, обязательных, физических полей, метраж.
WITH prog AS (
    SELECT om.order_id,
           count(*)                                 AS methods,
           count(*) FILTER (WHERE om.is_mandatory)   AS mandatory,
           count(DISTINCT lm.physical_field)         AS phys_fields,
           sum(om.planned_to_m - om.planned_from_m)  AS planned_m
    FROM gis.ordered_method om
    JOIN gis.logging_method lm ON lm.method_id = om.method_id
    GROUP BY om.order_id
),
acc AS (
    SELECT r.order_id, min(r.accepted_at) AS accepted_at
    FROM gis.logging_run r
    WHERE r.run_status = 'Принят'
      AND EXISTS (SELECT 1 FROM gis.run_curve c WHERE c.run_id = r.run_id)
    GROUP BY r.order_id
)
SELECT f.field_name,
       p.methods                                                       AS methods_in_program,
       count(*)                                                        AS orders,
       round(avg(p.mandatory), 1)                                       AS avg_mandatory,
       round(avg(p.phys_fields), 1)                                     AS avg_phys_fields,
       round(avg(p.planned_m), 0)                                       AS avg_planned_m,
       round(100.0 * count(a.accepted_at) / count(*), 1)                 AS closed_pct,
       round(100.0 * count(*) FILTER (WHERE a.accepted_at <= o.plan_end_date)
             / count(*), 1)                                             AS on_time_pct
FROM gis.work_order o
JOIN gis.well  w ON w.well_id  = o.well_id
JOIN gis.field f ON f.field_id = w.field_id
JOIN prog p      ON p.order_id = o.order_id
LEFT JOIN acc a  ON a.order_id = o.order_id
WHERE o.order_status <> 'Отменён'
GROUP BY f.field_name, p.methods
ORDER BY f.field_name, p.methods;


-- Q4 · Б4 · Удельная стоимость руб./м по месяцам и подрядчикам.
-- Тарифицируются только принятые и частично принятые рейсы.
WITH m AS (
    SELECT date_trunc('month', r.started_at)::date AS month,
           c.contractor_name,
           round(sum(r.cost_rub) / nullif(sum(r.recorded_m), 0), 2) AS rub_per_m
    FROM gis.logging_run r
    JOIN gis.work_order o ON o.order_id      = r.order_id
    JOIN gis.crew      cr ON cr.crew_id      = o.crew_id
    JOIN gis.contractor c ON c.contractor_id = cr.contractor_id
    WHERE r.run_status IN ('Принят', 'Принят частично')
    GROUP BY 1, 2
)
SELECT month, contractor_name, rub_per_m,
       LAG(rub_per_m) OVER (PARTITION BY contractor_name ORDER BY month) AS prev_month,
       round(rub_per_m - LAG(rub_per_m) OVER (PARTITION BY contractor_name ORDER BY month), 2) AS diff
FROM m
ORDER BY contractor_name, month;


-- Q5 · Б5 · Приборы в зоне метрологического внимания.
-- Одно условие отбирает и просроченные, и истекающие за 30 дней.
-- CTE bad считается один раз по GIN-индексу (MATERIALIZED запрещает
-- планировщику встроить его в соединение), дальше LEFT JOIN размечает рейсы.
WITH bad AS MATERIALIZED (
    SELECT r.run_id
    FROM gis.logging_run r
    WHERE r.qc_note IS NOT NULL
      AND to_tsvector('russian', r.qc_note) @@ to_tsquery('russian', 'прихват | отказ')
)
SELECT t.tool_model, t.serial_no, t.calibration_due_date,
       DATE '2026-12-15' - t.calibration_due_date AS days_overdue,
       count(*)                                  AS runs_total,
       count(*) FILTER (WHERE r.started_at::date > t.calibration_due_date) AS runs_after_due,
       coalesce(sum(ta.depth_to_m - ta.depth_from_m)
                FILTER (WHERE r.started_at::date > t.calibration_due_date), 0) AS meters_after_due,
       count(b.run_id)                           AS stuck_or_fail_runs
FROM gis.logging_tool t
JOIN gis.tool_assignment ta ON ta.tool_id = t.tool_id
JOIN gis.logging_run r      ON r.run_id  = ta.run_id
LEFT JOIN bad b             ON b.run_id  = r.run_id
WHERE t.calibration_due_date <= DATE '2026-12-15' + 30
GROUP BY t.tool_id, t.tool_model, t.serial_no, t.calibration_due_date
ORDER BY days_overdue DESC, stuck_or_fail_runs DESC;