-- 11 таблиц в схеме
SELECT count(*) FROM information_schema.tables
 WHERE table_schema = 'gis';                                  -- 11

-- 10 внешних ключей
SELECT count(*) FROM information_schema.table_constraints
 WHERE table_schema = 'gis' AND constraint_type = 'FOREIGN KEY'; -- 10

-- комментарии присутствуют на каждом столбце
SELECT count(*)
FROM   information_schema.columns c
JOIN   pg_catalog.pg_statio_all_tables st
       ON st.schemaname = c.table_schema AND st.relname = c.table_name
LEFT JOIN pg_catalog.pg_description d
       ON d.objoid = st.relid AND d.objsubid = c.ordinal_position
WHERE  c.table_schema = 'gis' AND d.description IS NULL;      -- 0