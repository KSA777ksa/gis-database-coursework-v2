-- =====================================================================
-- data/04_checks.sql — протокол контроля: объёмы, распределения, инварианты
-- =====================================================================

-- 1. Объёмы по таблицам
SELECT 'field' AS t, count(*) FROM gis.field
UNION ALL SELECT 'contractor',      count(*) FROM gis.contractor
UNION ALL SELECT 'crew',            count(*) FROM gis.crew
UNION ALL SELECT 'logging_method',  count(*) FROM gis.logging_method
UNION ALL SELECT 'logging_tool',    count(*) FROM gis.logging_tool
UNION ALL SELECT 'well',            count(*) FROM gis.well
UNION ALL SELECT 'work_order',      count(*) FROM gis.work_order
UNION ALL SELECT 'ordered_method',  count(*) FROM gis.ordered_method
UNION ALL SELECT 'logging_run',     count(*) FROM gis.logging_run
UNION ALL SELECT 'tool_assignment', count(*) FROM gis.tool_assignment
UNION ALL SELECT 'run_curve',       count(*) FROM gis.run_curve;

-- 2. Распределение статусов рейсов (ожидаем ≈ 87 / 7 / 5 / 1 %)
SELECT run_status, count(*) AS runs,
       round(100.0 * count(*) / sum(count(*)) OVER (), 2) AS pct
FROM gis.logging_run GROUP BY run_status ORDER BY runs DESC;

-- 3. Качество по подрядчикам (для Б2 должен быть устойчивый рейтинг)
SELECT c.contractor_name,
       count(*) FILTER (WHERE r.run_status <> 'В работе') AS finished,
       round(100.0 * count(*) FILTER (WHERE r.run_status = 'Брак')
             / nullif(count(*) FILTER (WHERE r.run_status <> 'В работе'), 0), 2) AS defect_pct,
       round(100.0 * count(*) FILTER (WHERE r.run_type = 'Повторный')
             / nullif(count(*), 0), 2) AS repeat_pct
FROM gis.logging_run r
JOIN gis.work_order wo ON wo.order_id = r.order_id
JOIN gis.crew cr       ON cr.crew_id  = wo.crew_id
JOIN gis.contractor c  ON c.contractor_id = cr.contractor_id
GROUP BY c.contractor_name ORDER BY defect_pct;

-- 4. Помесячная равномерность: min/avg >= 0.5
WITH m AS (SELECT date_trunc('month', started_at) AS mon, count(*) AS n
           FROM gis.logging_run GROUP BY 1)
SELECT min(n) AS min_month, round(avg(n), 1) AS avg_month,
       round(min(n) / avg(n), 2) AS ratio FROM m;

-- 5. Инварианты, не выражаемые FK и CHECK (ожидаем 0 в каждой строке)
WITH chk(name, violations) AS (
    SELECT 'Кривая вне интервала рейса', count(*)
    FROM gis.run_curve rc JOIN gis.logging_run r ON r.run_id = rc.run_id
    WHERE rc.depth_from_m < r.depth_from_m OR rc.depth_to_m > r.depth_to_m
    UNION ALL
    SELECT 'Аппаратура вне интервала рейса', count(*)
    FROM gis.tool_assignment ta JOIN gis.logging_run r ON r.run_id = ta.run_id
    WHERE ta.depth_from_m < r.depth_from_m OR ta.depth_to_m > r.depth_to_m
    UNION ALL
    SELECT 'Забой рейса глубже забоя скважины', count(*)
    FROM gis.logging_run r JOIN gis.work_order wo ON wo.order_id = r.order_id
                           JOIN gis.well w ON w.well_id = wo.well_id
    WHERE r.depth_to_m > w.md_bottom_m
    UNION ALL
    SELECT 'Заказанный интервал глубже забоя', count(*)
    FROM gis.ordered_method om JOIN gis.work_order wo ON wo.order_id = om.order_id
                               JOIN gis.well w ON w.well_id = wo.well_id
    WHERE om.planned_to_m > w.md_bottom_m
    UNION ALL
    SELECT 'Наряд без заказанных методов', count(*)
    FROM gis.work_order wo
    WHERE NOT EXISTS (SELECT 1 FROM gis.ordered_method om WHERE om.order_id = wo.order_id)
    UNION ALL
    SELECT 'Завершённый рейс без аппаратуры', count(*)
    FROM gis.logging_run r
    WHERE r.run_status <> 'В работе'
      AND NOT EXISTS (SELECT 1 FROM gis.tool_assignment ta WHERE ta.run_id = r.run_id)
    UNION ALL
    SELECT 'Число точек не согласовано с шагом', count(*)
    FROM gis.run_curve
    WHERE abs(point_count - ((depth_to_m - depth_from_m) / sample_step_m + 1)) > 1
    UNION ALL
    SELECT 'Приёмка раньше окончания рейса', count(*)
    FROM gis.logging_run
    WHERE accepted_at IS NOT NULL AND accepted_at < finished_at::date
)
SELECT name, violations, CASE WHEN violations = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM chk;

-- 6. Задел для Б5: просроченная поверка на отчётную дату 2026-12-15
SELECT t.tool_model, t.serial_no, t.calibration_due_date,
       DATE '2026-12-15' - t.calibration_due_date AS days_overdue,
       count(r.run_id) FILTER (WHERE r.started_at::date > t.calibration_due_date) AS runs_after_due
FROM gis.logging_tool t
LEFT JOIN gis.tool_assignment ta ON ta.tool_id = t.tool_id
LEFT JOIN gis.logging_run r      ON r.run_id  = ta.run_id
WHERE t.calibration_due_date < DATE '2026-12-15'
GROUP BY t.tool_id, t.tool_model, t.serial_no, t.calibration_due_date
ORDER BY days_overdue DESC;