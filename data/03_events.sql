-- =====================================================================
-- data/03_events.sql
-- Событийный контур: наряды -> программа -> рейсы -> аппаратура -> кривые
-- Окно событий: 2024-01-01 .. 2026-11-30. Всё детерминировано (без random()).
-- Псевдослучайность — арифметическая: (rn * 37) % 100, где 37 взаимно просто
-- со 100, поэтому значения рассеяны, а доли выдерживаются точно.
-- =====================================================================

SET max_parallel_workers_per_gather = 0;

-- ---------------------------------------------------------------------
-- 1. Наряд-заказы: по 10 на скважину (кроме бурящихся и ликвидированных).
--    k — сквозной детерминированный номер, задаёт дату, бригаду, цель.
-- ---------------------------------------------------------------------
INSERT INTO gis.work_order (order_no, well_id, crew_id, order_purpose,
                            plan_start_date, plan_end_date, order_status, created_at)
SELECT
    'НЗ-' || to_char(p.ps, 'YYYY') || '-' || lpad(p.k::text, 5, '0'),
    p.well_id,
    1 + ((p.k - 1) % 8),
    (ARRAY['Первичное исследование','Оценка насыщения',
           'Контроль разработки','Техническое состояние'])[1 + (p.k % 4)],
    p.ps,
    p.ps + CASE WHEN p.k % 5 = 0 THEN 5 ELSE 10 + (p.k % 6) END,   -- 20 % — жёсткий срок
    CASE WHEN p.k % 40 = 0 THEN 'Отменён' ELSE 'В работе' END,
    ((p.ps - 3)::timestamp + interval '9 hours') AT TIME ZONE 'Asia/Yekaterinburg'
FROM (
    SELECT w.well_id,
           (w.well_id - 1) * 10 + s AS k,
           DATE '2024-01-01'
             + (((w.well_id - 1) * 10 + s - 1) * 1064 / 2500)       -- разворот по 1064 дням
             + (((w.well_id - 1) * 10 + s) % 5) AS ps               -- сдвиг 0..4 дня
    FROM gis.well w
    CROSS JOIN generate_series(1, 10) AS s
    WHERE w.well_status NOT IN ('В бурении', 'Ликвидирована')
) p;

-- ---------------------------------------------------------------------
-- 2. Программа работ: ГК обязателен всегда + 1..4 метода со сдвигом.
--    Единый заказанный интервал на наряд: от (забой-50-400..800) до (забой-50).
-- ---------------------------------------------------------------------
WITH o AS (
    SELECT wo.order_id,
           w.md_bottom_m - 50                                AS p_to,
           w.md_bottom_m - 50 - (400 + (wo.order_id % 5) * 100) AS p_from
    FROM gis.work_order wo
    JOIN gis.well w ON w.well_id = wo.well_id
)
INSERT INTO gis.ordered_method (order_id, method_id, planned_from_m, planned_to_m, is_mandatory)
SELECT o.order_id, 1, o.p_from, o.p_to, true FROM o
UNION ALL
SELECT o.order_id,
       2 + ((o.order_id + g.s - 1) % 7),      -- методы 2..8, без повторов внутри наряда
       o.p_from, o.p_to,
       g.s <= 2                               -- первые два доп. метода — обязательные
FROM o
CROSS JOIN LATERAL generate_series(1, 1 + (o.order_id % 4)) AS g(s);

-- ---------------------------------------------------------------------
-- 3. Рейсы, проход A: основной рейс каждого наряда (кроме отменённых).
--    Порог брака зависит от подрядчика (3/5/8/12 %) + 2 % в зимние месяцы.
--    Наряды с плановым началом >= 2026-11-20 остаются «В работе».
-- ---------------------------------------------------------------------
WITH b AS (
    SELECT
        wo.order_id, wo.order_no, wo.plan_start_date,
        w.well_no, f.field_code, c.contractor_id,
        w.md_bottom_m - 470 - (wo.order_id % 5) * 100 AS d_from,
        w.md_bottom_m - 20                            AS d_to,
        ((wo.plan_start_date + (wo.order_id % 4))::timestamp + interval '8 hours') AS st_local,
        6 + (wo.order_id % 10)                        AS dur_h,
        (row_number() OVER (PARTITION BY c.contractor_id ORDER BY wo.order_id) * 37) % 100 AS u,
        CASE c.contractor_id WHEN 1 THEN 3 WHEN 2 THEN 5 WHEN 3 THEN 8 ELSE 12 END
          + CASE WHEN EXTRACT(MONTH FROM wo.plan_start_date + (wo.order_id % 4)) IN (12,1,2)
                 THEN 2 ELSE 0 END                    AS thr
    FROM gis.work_order wo
    JOIN gis.well  w ON w.well_id  = wo.well_id
    JOIN gis.field f ON f.field_id = w.field_id
    JOIN gis.crew  c ON c.crew_id  = wo.crew_id
    WHERE wo.order_status <> 'Отменён'
),
s AS (
    SELECT b.*,
           CASE WHEN b.plan_start_date >= DATE '2026-11-20' THEN 'В работе'
                WHEN b.u < b.thr      THEN 'Брак'
                WHEN b.u < b.thr + 5  THEN 'Принят частично'
                ELSE 'Принят' END AS run_status,
           (ARRAY['Прихват прибора','Отказ аппаратуры','Помехи записи',
                  'Нарушение методики','Некачественная привязка'])[1 + b.u % 5] AS reason
    FROM b
)
INSERT INTO gis.logging_run (order_id, run_no, run_type, started_at, finished_at,
                             depth_from_m, depth_to_m, npt_hours, run_status,
                             defect_reason, qc_note, cost_rub, accepted_at, las_file_path)
SELECT
    order_id, 1, 'Основной',
    st_local AT TIME ZONE 'Asia/Yekaterinburg',
    CASE WHEN run_status = 'В работе' THEN NULL
         ELSE (st_local + dur_h * interval '1 hour') AT TIME ZONE 'Asia/Yekaterinburg' END,
    d_from, d_to,
    CASE run_status
         WHEN 'Брак'            THEN 2 + (order_id % 3)
         WHEN 'Принят частично' THEN 1 + (order_id % 2) * 0.5
         WHEN 'Принят'          THEN CASE WHEN order_id % 7 = 0 THEN 0.5 ELSE 0 END
         ELSE 0 END,
    run_status,
    CASE WHEN run_status IN ('Брак','Принят частично') THEN reason ELSE NULL END,
    CASE WHEN run_status = 'Брак'
              THEN 'Материал забракован: ' || reason || '. Требуется повторный рейс.'
         WHEN run_status = 'Принят частично'
              THEN 'Принято частично: ' || reason || '. Часть интервала подлежит перезаписи.'
         WHEN run_status = 'Принят' AND order_id % 5 = 0
              THEN 'Материал принят без замечаний, качество записи соответствует ТЗ.'
         ELSE NULL END,
    CASE WHEN run_status IN ('Принят','Принят частично')
         THEN round((d_to - d_from)
                    * (150 + contractor_id * 10 + (EXTRACT(YEAR FROM st_local)::int - 2024) * 8)
                    * (0.9 + (order_id % 21) * 0.01)
                    * CASE WHEN run_status = 'Принят частично' THEN 0.6 ELSE 1 END, 2)
         ELSE NULL END,
    CASE WHEN run_status IN ('Принят','Принят частично')
         THEN (st_local + dur_h * interval '1 hour')::date + 1 + (order_id % 4)
         ELSE NULL END,
    CASE WHEN run_status <> 'В работе'
         THEN '/las/' || field_code || '/' || well_no || '/' || order_no || '_1.las'
         ELSE NULL END
FROM s;

-- ---------------------------------------------------------------------
-- 4. Рейсы, проход B: повторный рейс после брака/частичной приёмки,
--    каждый 4-й такой наряд получает ещё и контрольный рейс.
--    Каждый 9-й повторный снова бракуется — наряд остаётся незакрытым.
-- ---------------------------------------------------------------------
WITH r1 AS (
    SELECT r.order_id, r.depth_from_m, r.depth_to_m,
           wo.order_no, w.well_no, f.field_code, c.contractor_id,
           date_trunc('day', r.finished_at AT TIME ZONE 'Asia/Yekaterinburg') AS d0
    FROM gis.logging_run r
    JOIN gis.work_order wo ON wo.order_id = r.order_id
    JOIN gis.well  w ON w.well_id  = wo.well_id
    JOIN gis.field f ON f.field_id = w.field_id
    JOIN gis.crew  c ON c.crew_id  = wo.crew_id
    WHERE r.run_no = 1 AND r.run_status IN ('Брак','Принят частично')
),
x AS (
    SELECT r1.*, g.s AS run_no,
           r1.d0 + (g.s - 1) * interval '1 day' + interval '9 hours' AS st_local,
           6 + (r1.order_id % 10) AS dur_h,
           CASE WHEN g.s = 2 AND r1.order_id % 9 = 0 THEN 'Брак' ELSE 'Принят' END AS run_status
    FROM r1
    CROSS JOIN LATERAL generate_series(2, CASE WHEN r1.order_id % 4 = 0 THEN 3 ELSE 2 END) AS g(s)
)
INSERT INTO gis.logging_run (order_id, run_no, run_type, started_at, finished_at,
                             depth_from_m, depth_to_m, npt_hours, run_status,
                             defect_reason, qc_note, cost_rub, accepted_at, las_file_path)
SELECT
    order_id, run_no,
    CASE WHEN run_no = 2 THEN 'Повторный' ELSE 'Контрольный' END,
    st_local AT TIME ZONE 'Asia/Yekaterinburg',
    (st_local + dur_h * interval '1 hour') AT TIME ZONE 'Asia/Yekaterinburg',
    depth_from_m, depth_to_m,
    CASE WHEN run_status = 'Брак' THEN 3 ELSE 0 END,
    run_status,
    CASE WHEN run_status = 'Брак' THEN 'Отказ аппаратуры' ELSE NULL END,
    CASE WHEN run_status = 'Брак'
         THEN 'Повторный рейс забракован: отказ аппаратуры, наряд не закрыт.'
         ELSE 'Повторная запись выполнена, материал принят без замечаний.' END,
    CASE WHEN run_status = 'Принят'
         THEN round((depth_to_m - depth_from_m)
                    * (150 + contractor_id * 10 + (EXTRACT(YEAR FROM st_local)::int - 2024) * 8)
                    * (0.9 + (order_id % 21) * 0.01), 2)
         ELSE NULL END,
    CASE WHEN run_status = 'Принят'
         THEN (st_local + dur_h * interval '1 hour')::date + 1 + (order_id % 4)
         ELSE NULL END,
    '/las/' || field_code || '/' || well_no || '/' || order_no || '_' || run_no || '.las'
FROM x;

-- ---------------------------------------------------------------------
-- 5. Компоновка: 1..3 прибора на рейс, интервалы вложены в интервал рейса.
--    Прибор может быть ныне списан — исторические рейсы это не нарушает.
-- ---------------------------------------------------------------------
INSERT INTO gis.tool_assignment (run_id, tool_id, depth_from_m, depth_to_m)
SELECT r.run_id,
       1 + ((r.run_id * 3 + g.s) % 24),
       r.depth_from_m + (g.s - 1) * 50,
       r.depth_to_m
FROM gis.logging_run r
CROSS JOIN LATERAL generate_series(1, 1 + (r.run_id % 3)) AS g(s);

-- ---------------------------------------------------------------------
-- 6. Кривые: по одной на каждый заказанный метод наряда.
--    Мнемоника, единица и шаг берутся из справочника методов на этапе
--    генерации; внешнего ключа run_curve -> logging_method в схеме НЕТ.
--    Рейсы «В работе» кривых не имеют.
-- ---------------------------------------------------------------------
WITH spec(method_code, mnemonic) AS (
    VALUES ('ГК','GR'), ('НГК','NGR'), ('ННК-Т','NNK'), ('АК','DT'),
           ('БК','LLD'), ('КС','RS'), ('ТЕРМ','TEMP'), ('МБК','MLR')
)
INSERT INTO gis.run_curve (run_id, curve_mnemonic, measure_unit, depth_from_m, depth_to_m,
                           sample_step_m, point_count, curve_quality)
SELECT r.run_id, sp.mnemonic, lm.measured_unit,
       r.depth_from_m, r.depth_to_m, lm.standard_step_m,
       ((r.depth_to_m - r.depth_from_m) / lm.standard_step_m)::int + 1,
       CASE WHEN r.run_status = 'Брак'                                  THEN 'Не годен'
            WHEN r.run_status = 'Принят частично' AND NOT om.is_mandatory THEN 'Не годен'
            WHEN r.order_id % 11 = 0              AND NOT om.is_mandatory THEN 'Условно годен'
            ELSE 'Годен' END
FROM gis.logging_run r
JOIN gis.ordered_method om ON om.order_id  = r.order_id
JOIN gis.logging_method lm ON lm.method_id = om.method_id
JOIN spec sp               ON sp.method_code = lm.method_code
WHERE r.run_status <> 'В работе';

-- ---------------------------------------------------------------------
-- 7. Статус наряда приводим в соответствие с фактом приёмки.
-- ---------------------------------------------------------------------
UPDATE gis.work_order o
SET order_status = CASE
    WHEN EXISTS (SELECT 1 FROM gis.logging_run r
                  WHERE r.order_id = o.order_id AND r.run_status = 'Принят') THEN 'Закрыт'
    WHEN EXISTS (SELECT 1 FROM gis.logging_run r
                  WHERE r.order_id = o.order_id)                             THEN 'В работе'
    ELSE o.order_status END;          -- отменённые остаются «Отменён»

ANALYZE;