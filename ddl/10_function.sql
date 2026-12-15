-- =====================================================================
-- ddl/10_function.sql
-- Карточка качества подрядчика за период. Продолжение бизнес-вопроса Б2.
-- =====================================================================

CREATE OR REPLACE FUNCTION gis.f_contractor_quality(
    p_contractor_id int,
    p_date_from     date,
    p_date_to       date
)
RETURNS TABLE (
    runs_total    int,      -- всего рейсов в периоде
    runs_finished int,      -- завершённых (не «В работе»)
    defect_pct    numeric,  -- доля брака, %
    repeat_pct    numeric,  -- доля повторных, %
    npt_per_1000m numeric,  -- НПВ, ч на 1000 м
    verdict       text      -- вердикт по доле брака
)
LANGUAGE plpgsql
STABLE                      -- только читает данные, не меняет их
AS $$
DECLARE
    v_name     text;
    v_total    int;
    v_finished int;
    v_defect   int;
    v_repeat   int;
    v_npt      numeric;
    v_meters   numeric;
BEGIN
    -- 1. Все параметры обязательны
    IF p_contractor_id IS NULL OR p_date_from IS NULL OR p_date_to IS NULL THEN
        RAISE EXCEPTION 'Все три параметра обязательны (получен NULL)';
    END IF;

    -- 2. Период не перевёрнут
    IF p_date_from > p_date_to THEN
        RAISE EXCEPTION 'Некорректный период: % позже %', p_date_from, p_date_to;
    END IF;

    -- 3. Подрядчик существует
    SELECT c.contractor_name INTO v_name
    FROM gis.contractor c
    WHERE c.contractor_id = p_contractor_id;

    IF v_name IS NULL THEN
        RAISE EXCEPTION 'Подрядчик с contractor_id=% не найден', p_contractor_id;
    END IF;

    -- 4. Один агрегат по рейсам подрядчика. Правая граница открытая:
    --    p_date_to + 1, чтобы включить весь последний день целиком.
    SELECT count(*),
           count(*) FILTER (WHERE r.run_status <> 'В работе'),
           count(*) FILTER (WHERE r.run_status = 'Брак'),
           count(*) FILTER (WHERE r.run_type = 'Повторный'
                              AND r.run_status <> 'В работе'),
           coalesce(sum(r.npt_hours)  FILTER (WHERE r.run_status <> 'В работе'), 0),
           coalesce(sum(r.recorded_m) FILTER (WHERE r.run_status <> 'В работе'), 0)
      INTO v_total, v_finished, v_defect, v_repeat, v_npt, v_meters
    FROM gis.logging_run r
    JOIN gis.work_order o ON o.order_id = r.order_id
    JOIN gis.crew      cr ON cr.crew_id = o.crew_id
    WHERE cr.contractor_id = p_contractor_id
      AND r.started_at >= p_date_from::timestamptz
      AND r.started_at <  (p_date_to + 1)::timestamptz;

    -- 5. В периоде вообще нет рейсов
    IF v_total = 0 THEN
        RETURN QUERY SELECT 0, 0, NULL::numeric, NULL::numeric, NULL::numeric,
                            'Нет рейсов в периоде'::text;
        RETURN;
    END IF;

    -- 6. Защита от деления на ноль: завершённых рейсов нет
    IF v_finished = 0 THEN
        RETURN QUERY SELECT v_total, 0, NULL::numeric, NULL::numeric, NULL::numeric,
                            'Все рейсы в работе'::text;
        RETURN;
    END IF;

    -- 7. Обычный расчёт. Пороги вердикта — условные нормативы заказчика.
    RETURN QUERY
    SELECT v_total,
           v_finished,
           round(100.0 * v_defect / v_finished, 1),
           round(100.0 * v_repeat / v_finished, 1),
           round(v_npt * 1000 / nullif(v_meters, 0), 2),
           CASE
               WHEN v_finished < 30
                   THEN 'Малая выборка (' || v_finished || ' завершённых рейсов)'
               WHEN 100.0 * v_defect / v_finished < 5  THEN 'Отличное качество'
               WHEN 100.0 * v_defect / v_finished < 10 THEN 'Нормальное качество'
               ELSE 'Требует контроля'
           END;
END;
$$;

COMMENT ON FUNCTION gis.f_contractor_quality(int, date, date) IS
    'Карточка качества подрядчика за период: доля брака, повторных, НПВ на 1000 м, вердикт';