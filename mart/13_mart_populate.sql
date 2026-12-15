-- =====================================================================
-- mart/13_mart_populate.sql
-- Загрузка витрины из gis. Скрипт идемпотентен: TRUNCATE + INSERT.
-- =====================================================================

TRUNCATE mart.fact_logging_run, mart.dim_well, mart.dim_contractor, mart.dim_date
    RESTART IDENTITY CASCADE;

-- 1. Календарь: 2024-01-01 .. 2026-12-31
INSERT INTO mart.dim_date (date_sk, full_date, year_no, quarter_no, month_no,
                           month_name, day_no, iso_dow, is_weekend)
SELECT to_char(d, 'YYYYMMDD')::int,
       d::date,
       EXTRACT(YEAR    FROM d)::smallint,
       EXTRACT(QUARTER FROM d)::smallint,
       EXTRACT(MONTH   FROM d)::smallint,
       (ARRAY['январь','февраль','март','апрель','май','июнь',
              'июль','август','сентябрь','октябрь','ноябрь','декабрь'])[EXTRACT(MONTH FROM d)::int],
       EXTRACT(DAY    FROM d)::smallint,
       EXTRACT(ISODOW FROM d)::smallint,
       EXTRACT(ISODOW FROM d) >= 6
FROM generate_series(DATE '2024-01-01', DATE '2026-12-31', interval '1 day') AS d;

-- 2. Подрядчики, SCD-1: одна строка на подрядчика
INSERT INTO mart.dim_contractor (contractor_id, contractor_name, inn, base_region, is_active)
SELECT contractor_id, contractor_name, inn, base_region, is_active
FROM gis.contractor
ORDER BY contractor_id;

-- 3. Скважины, SCD-2: версия «В бурении» + версия текущего статуса
INSERT INTO mart.dim_well (well_id, well_no, field_name, cdng_no, well_purpose,
                           well_status, effective_from, effective_to, is_current)
SELECT w.well_id, w.well_no, f.field_name, w.cdng_no, w.well_purpose,
       'В бурении' AS well_status,
       w.spud_date AS effective_from,
       COALESCE(w.commission_date - 1, DATE '9999-12-31') AS effective_to,
       (w.commission_date IS NULL) AS is_current
FROM gis.well w
JOIN gis.field f ON f.field_id = w.field_id
UNION ALL
SELECT w.well_id, w.well_no, f.field_name, w.cdng_no, w.well_purpose,
       w.well_status,
       w.commission_date,
       DATE '9999-12-31',
       true
FROM gis.well w
JOIN gis.field f ON f.field_id = w.field_id
WHERE w.commission_date IS NOT NULL
ORDER BY well_id, effective_from;

-- 4. Факт. Версия скважины выбирается temporal join по дате начала рейса.
INSERT INTO mart.fact_logging_run (run_id, date_sk, well_sk, contractor_sk, order_no,
                                   recorded_m, npt_hours, duration_hours, cost_rub, curves_count,
                                   is_defect, is_partial, is_wip, is_repeat)
SELECT r.run_id,
       to_char(r.started_at::date, 'YYYYMMDD')::int,
       dw.well_sk,
       dc.contractor_sk,
       o.order_no,
       r.recorded_m,
       r.npt_hours,
       round(EXTRACT(EPOCH FROM (r.finished_at - r.started_at)) / 3600, 2),
       r.cost_rub,
       (SELECT count(*) FROM gis.run_curve rc WHERE rc.run_id = r.run_id)::int,
       (r.run_status = 'Брак'),
       (r.run_status = 'Принят частично'),
       (r.run_status = 'В работе'),
       (r.run_type   = 'Повторный')
FROM gis.logging_run r
JOIN gis.work_order o       ON o.order_id = r.order_id
JOIN gis.crew cr            ON cr.crew_id = o.crew_id
JOIN mart.dim_contractor dc ON dc.contractor_id = cr.contractor_id
JOIN mart.dim_well dw       ON dw.well_id = o.well_id
                           AND r.started_at::date BETWEEN dw.effective_from AND dw.effective_to
ORDER BY r.run_id;

ANALYZE mart.dim_date;
ANALYZE mart.dim_well;
ANALYZE mart.dim_contractor;
ANALYZE mart.fact_logging_run;