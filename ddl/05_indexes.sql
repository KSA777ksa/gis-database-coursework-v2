-- =====================================================================
-- ddl/05_indexes.sql
-- 5 индексов: B-tree по FK, составной, частичный, GIN, BRIN.
-- Выполнять после data/04_checks.sql.
-- ВАЖНО: в DBeaver должен быть режим Auto-commit (из-за VACUUM).
-- =====================================================================

DROP INDEX IF EXISTS gis.ix_work_order_well;
DROP INDEX IF EXISTS gis.ix_assignment_tool_run;
DROP INDEX IF EXISTS gis.ix_run_defect_started;
DROP INDEX IF EXISTS gis.ix_run_qc_note_gin;
DROP INDEX IF EXISTS gis.ix_run_started_brin;


-- 1. B-tree по внешнему ключу: наряд-заказы скважины (Б1, Б3).
--    PostgreSQL не индексирует FK сам; заодно ускоряет проверку RESTRICT.
CREATE INDEX ix_work_order_well
    ON gis.work_order (well_id);

COMMENT ON INDEX gis.ix_work_order_well IS
    'B-tree по FK well_id: история наряд-заказов скважины (Б1, Б3)';


-- 2. Составной B-tree: обратный доступ «прибор -> рейсы» (Б5).
--    PK = (run_id, tool_id), левый префикс покрывает рейс, но не прибор.
--    Оба поля запроса есть в индексе -> Index Only Scan, таблица не читается.
CREATE INDEX ix_assignment_tool_run
    ON gis.tool_assignment (tool_id, run_id);

COMMENT ON INDEX gis.ix_assignment_tool_run IS
    'Составной B-tree (tool_id, run_id): рейсы прибора, Index Only Scan (Б5)';


-- 3. Частичный B-tree: индексируем только проблемные рейсы (Б2).
--    Предикат индекса и предикат запроса сформулированы одинаково.
CREATE INDEX ix_run_defect_started
    ON gis.logging_run (started_at)
    WHERE run_status IN ('Брак', 'Принят частично');

COMMENT ON INDEX gis.ix_run_defect_started IS
    'Частичный B-tree по started_at: только брак и частичная приёмка (Б2)';


-- 4. GIN по выражению: полнотекстовый поиск по заключениям ОТК (Б5).
--    Хранит готовый tsvector -> экономит CPU, а не страницы.
CREATE INDEX ix_run_qc_note_gin
    ON gis.logging_run USING gin (to_tsvector('russian', qc_note))
    WHERE qc_note IS NOT NULL;

COMMENT ON INDEX gis.ix_run_qc_note_gin IS
    'GIN по to_tsvector(russian, qc_note), частичный: поиск прихват/отказ (Б5)';


/*-- 5. BRIN по времени: диапазонные выборки без фильтра по статусу.
--    32 страницы в диапазоне; на нашем объёме проверяем применимость.
CREATE INDEX ix_run_started_brin
    ON gis.logging_run USING brin (started_at)
    WITH (pages_per_range = 32);

COMMENT ON INDEX gis.ix_run_started_brin IS
    'BRIN по started_at (pages_per_range=32): диапазоны времени, опытная оценка';*/


-- Карта видимости для Index Only Scan + актуальная статистика.
VACUUM (ANALYZE) gis.work_order;
VACUUM (ANALYZE) gis.tool_assignment;
VACUUM (ANALYZE) gis.logging_run;

-- Обнуляем счётчики, чтобы idx_scan показал только прогоны бенчмарка. Только для замеров!
-- SELECT pg_stat_reset();