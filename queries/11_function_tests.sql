-- =====================================================================
-- queries/11_function_tests.sql
-- 9 тестов: нормальные значения, пустая выборка, деление на ноль,
-- малая выборка, три исключения, применение ко всем подрядчикам.
-- Исключения перехватываются в DO-блоках, чтобы скрипт доработал до конца.
-- Сообщения RAISE NOTICE видны в панели Output / Server output в DBeaver.
-- =====================================================================

SELECT 'T1 · подрядчик 1, весь период — полная карточка' AS test;
SELECT * FROM gis.f_contractor_quality(1, DATE '2024-01-01', DATE '2026-12-31');


SELECT 'T2 · подрядчик 4, весь период — худшее качество' AS test;
SELECT * FROM gis.f_contractor_quality(4, DATE '2024-01-01', DATE '2026-12-31');


SELECT 'T3 · период 2018 года — рейсов нет, метрики NULL' AS test;
SELECT * FROM gis.f_contractor_quality(1, DATE '2018-01-01', DATE '2018-12-31');


SELECT 'T4 · подрядчик 2, две недели — малая выборка' AS test;
SELECT * FROM gis.f_contractor_quality(2, DATE '2025-06-01', DATE '2025-06-15');


SELECT 'T5 · только рейсы «В работе» — деления на ноль не происходит' AS test;
-- Сценарий создаётся во временной транзакции и откатывается.
BEGIN;

INSERT INTO gis.contractor (contractor_name, inn, base_region)
VALUES ('ООО «Тест-Геофизика»', '9900000001', 'Тестовый регион');

INSERT INTO gis.crew (contractor_id, crew_code, chief_name, base_city)
SELECT contractor_id, 'ТЕСТ-01', 'Тестов Т. Т.', 'Тестовый'
FROM gis.contractor WHERE inn = '9900000001';

INSERT INTO gis.work_order (order_no, well_id, crew_id, order_purpose,
                            plan_start_date, plan_end_date, order_status)
SELECT 'НЗ-ТЕСТ-0001', 5, crew_id, 'Первичное исследование',
       DATE '2026-12-01', DATE '2026-12-10', 'В работе'
FROM gis.crew WHERE crew_code = 'ТЕСТ-01';

INSERT INTO gis.logging_run (order_id, run_no, run_type, started_at,
                             depth_from_m, depth_to_m, run_status)
SELECT order_id, 1, 'Основной', timestamptz '2026-12-02 08:00:00+05',
       1000, 1500, 'В работе'
FROM gis.work_order WHERE order_no = 'НЗ-ТЕСТ-0001';

SELECT * FROM gis.f_contractor_quality(
    (SELECT contractor_id FROM gis.contractor WHERE inn = '9900000001'),
    DATE '2026-12-01', DATE '2026-12-31');

ROLLBACK;


SELECT 'T6 · NULL-параметр — ожидаем исключение' AS test;
DO $$
BEGIN
    PERFORM * FROM gis.f_contractor_quality(1, NULL, DATE '2026-12-31');
    RAISE NOTICE 'T6: исключения НЕ было — это ошибка';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'T6 поймано ожидаемое исключение: %', SQLERRM;
END $$;


SELECT 'T7 · инверсия дат — ожидаем исключение' AS test;
DO $$
BEGIN
    PERFORM * FROM gis.f_contractor_quality(1, DATE '2026-12-31', DATE '2024-01-01');
    RAISE NOTICE 'T7: исключения НЕ было — это ошибка';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'T7 поймано ожидаемое исключение: %', SQLERRM;
END $$;


SELECT 'T8 · подрядчик 999 — ожидаем исключение' AS test;
DO $$
BEGIN
    PERFORM * FROM gis.f_contractor_quality(999, DATE '2024-01-01', DATE '2026-12-31');
    RAISE NOTICE 'T8: исключения НЕ было — это ошибка';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'T8 поймано ожидаемое исключение: %', SQLERRM;
END $$;


SELECT 'T9 · применение: карточки всех подрядчиков одним запросом' AS test;
SELECT c.contractor_name, q.*
FROM gis.contractor c
CROSS JOIN LATERAL gis.f_contractor_quality(
        c.contractor_id, DATE '2024-01-01', DATE '2026-12-31') AS q
ORDER BY q.defect_pct;