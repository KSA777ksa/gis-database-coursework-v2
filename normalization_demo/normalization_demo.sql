-- =====================================================================
-- normalization_demo/normalization_demo.sql
-- Демонстрация 0НФ -> 1НФ -> 2НФ -> 3НФ и трёх аномалий.
-- Рабочую схему gis НЕ трогаем. Скрипт перезапускаемый.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS demo;

DROP TABLE IF EXISTS demo.j3_order_method, demo.j3_order, demo.j3_method,
                     demo.j3_crew, demo.j3_well, demo.j3_field,
                     demo.j2_order_method, demo.j2_order, demo.j2_method,
                     demo.journal_1nf, demo.raw_journal CASCADE;


-- =====================================================================
-- ЭТАП 0. Денормализованная таблица «как из Excel».
-- Нарушение 1НФ: методы и обязательность — списки через ';' в одной ячейке.
-- =====================================================================
CREATE TABLE demo.raw_journal (
    order_no        text NOT NULL,
    well_no         text NOT NULL,
    field_name      text NOT NULL,
    license_holder  text NOT NULL,
    crew_code       text NOT NULL,
    chief_name      text NOT NULL,
    plan_start      date NOT NULL,
    method_codes    text NOT NULL,   -- повторяющаяся группа
    mandatory_flags text NOT NULL,   -- повторяющаяся группа
    CONSTRAINT ck_raw_lists_equal
        CHECK (cardinality(string_to_array(method_codes, ';'))
             = cardinality(string_to_array(mandatory_flags, ';')))
);

INSERT INTO demo.raw_journal VALUES
('НЗ-001','3001','Приобское','ООО «Газпромнефть-Хантос»','ТНГ-01','Иванов',  '2025-03-01','ГК;НГК',          'да;да'),
('НЗ-002','3002','Приобское','ООО «Газпромнефть-Хантос»','ТНГ-01','Иванов',  '2025-03-05','ГК;АК;ТЕРМ',      'да;нет;нет'),
('НЗ-003','3105','Мамонтовское','ООО «РН-Юганскнефтегаз»','БНГ-01','Петров', '2025-03-10','ГК;БК',           'да;нет'),
('НЗ-004','3106','Мамонтовское','ООО «РН-Юганскнефтегаз»','БНГ-01','Петров', '2025-03-12','ННК-Т',           'да'),
('НЗ-005','3003','Приобское','ООО «Газпромнефть-Хантос»','ТВГ-01','Сидоров', '2025-03-15','ГК',              'да');


-- =====================================================================
-- ЭТАП 1. Первая нормальная форма.
-- Разворачиваем списки: одна строка = один метод в наряде.
-- Ключ: (order_no, method_code).
-- =====================================================================
CREATE TABLE demo.journal_1nf AS
SELECT r.order_no,
       mc.code            AS method_code,
       (mf.flag = 'да')    AS is_mandatory,
       r.well_no, r.field_name, r.license_holder,
       r.crew_code, r.chief_name, r.plan_start
FROM demo.raw_journal r
CROSS JOIN LATERAL unnest(string_to_array(r.method_codes, ';'))
        WITH ORDINALITY AS mc(code, idx)
CROSS JOIN LATERAL unnest(string_to_array(r.mandatory_flags, ';'))
        WITH ORDINALITY AS mf(flag, fidx)
WHERE mf.fidx = mc.idx;          -- сопоставляем параллельные списки по позиции

ALTER TABLE demo.journal_1nf
    ADD PRIMARY KEY (order_no, method_code);


-- =====================================================================
-- ЭТАП 2. Вторая нормальная форма.
-- Ключ составной (order_no, method_code). Атрибуты, зависящие только
-- от части ключа, выносим: данные наряда -> j2_order, данные метода -> j2_method.
-- =====================================================================

-- всё, что зависит только от order_no
CREATE TABLE demo.j2_order AS
SELECT DISTINCT order_no, well_no, field_name, license_holder,
                crew_code, chief_name, plan_start
FROM demo.journal_1nf;

ALTER TABLE demo.j2_order
    ADD PRIMARY KEY (order_no);

-- справочник методов (зависит только от method_code)
CREATE TABLE demo.j2_method (
    method_code   text PRIMARY KEY,
    method_name   text NOT NULL,
    measured_unit text NOT NULL
);

INSERT INTO demo.j2_method VALUES
('ГК',    'Гамма-каротаж',                              'мкР/ч'),
('НГК',   'Нейтронный гамма-каротаж',                   'у.е.'),
('ННК-Т', 'Нейтрон-нейтронный каротаж (тепловые нейтроны)', 'у.е.'),
('АК',    'Акустический каротаж',                       'мкс/м'),
('БК',    'Боковой каротаж',                            'Ом·м'),
('ТЕРМ',  'Термометрия',                                '°C');

-- связь «наряд × метод»: только полный ключ + обязательность
CREATE TABLE demo.j2_order_method AS
SELECT order_no, method_code, is_mandatory
FROM demo.journal_1nf;

ALTER TABLE demo.j2_order_method
    ADD PRIMARY KEY (order_no, method_code),
    ADD CONSTRAINT fk_j2om_order  FOREIGN KEY (order_no)    REFERENCES demo.j2_order (order_no),
    ADD CONSTRAINT fk_j2om_method FOREIGN KEY (method_code) REFERENCES demo.j2_method (method_code);


-- =====================================================================
-- ЭТАП 3. Третья нормальная форма.
-- Убираем транзитивные зависимости из j2_order:
--   well_no -> field_name -> license_holder,   crew_code -> chief_name.
-- Результат повторяет структуру боевой схемы gis.
-- =====================================================================

CREATE TABLE demo.j3_field (
    field_name     text PRIMARY KEY,
    license_holder text NOT NULL
);

INSERT INTO demo.j3_field
SELECT DISTINCT field_name, license_holder FROM demo.j2_order;

CREATE TABLE demo.j3_well (
    well_no    text PRIMARY KEY,
    field_name text NOT NULL REFERENCES demo.j3_field (field_name)
);

INSERT INTO demo.j3_well
SELECT DISTINCT well_no, field_name FROM demo.j2_order;

CREATE TABLE demo.j3_crew (
    crew_code  text PRIMARY KEY,
    chief_name text NOT NULL
);

INSERT INTO demo.j3_crew
SELECT DISTINCT crew_code, chief_name FROM demo.j2_order;

CREATE TABLE demo.j3_method (
    method_code   text PRIMARY KEY,
    method_name   text NOT NULL,
    measured_unit text NOT NULL
);

INSERT INTO demo.j3_method SELECT * FROM demo.j2_method;

CREATE TABLE demo.j3_order (
    order_no   text PRIMARY KEY,
    well_no    text NOT NULL REFERENCES demo.j3_well (well_no),
    crew_code  text NOT NULL REFERENCES demo.j3_crew (crew_code),
    plan_start date NOT NULL
);

INSERT INTO demo.j3_order
SELECT order_no, well_no, crew_code, plan_start FROM demo.j2_order;

CREATE TABLE demo.j3_order_method (
    order_no     text        NOT NULL REFERENCES demo.j3_order (order_no),
    method_code  text        NOT NULL REFERENCES demo.j3_method (method_code),
    is_mandatory boolean     NOT NULL,
    PRIMARY KEY (order_no, method_code)
);

INSERT INTO demo.j3_order_method
SELECT order_no, method_code, is_mandatory FROM demo.j2_order_method;


-- =====================================================================
-- АНОМАЛИИ «ДО» (на денормализованной таблице) и «ПОСЛЕ» (на 3НФ).
-- Каждый блок — отдельная транзакция с ROLLBACK: данные не портятся,
-- скрипт можно прогонять сколько угодно раз.
-- =====================================================================

-- ---- А1. АНОМАЛИЯ ОБНОВЛЕНИЯ ----------------------------------------
-- ДО: недропользователь Приобского продублирован в трёх строках.
SELECT 'А1-ДО: сколько раз повторяется недропользователь' AS demo;

SELECT order_no, field_name, license_holder
FROM demo.raw_journal WHERE field_name = 'Приобское';

-- Меняем название только в одной строке -> противоречие в данных.
BEGIN;
UPDATE demo.raw_journal
   SET license_holder = 'ООО «Газпромнефть-Хантос» (переименовано)'
 WHERE order_no = 'НЗ-001';

SELECT 'А1-ДО: после правки одной строки у Приобского ДВА значения' AS demo;
SELECT field_name, license_holder, count(*) AS rows_cnt
FROM demo.raw_journal WHERE field_name = 'Приобское'
GROUP BY field_name, license_holder;
ROLLBACK;

-- ПОСЛЕ (3НФ): недропользователь хранится один раз, правка — одна строка.
BEGIN;
UPDATE demo.j3_field
   SET license_holder = 'ООО «Газпромнефть-Хантос» (переименовано)'
 WHERE field_name = 'Приобское';

SELECT 'А1-ПОСЛЕ: в 3НФ значение одно, правка одна' AS demo;
SELECT * FROM demo.j3_field WHERE field_name = 'Приобское';
ROLLBACK;


-- ---- А2. АНОМАЛИЯ ВСТАВКИ --------------------------------------------
-- ДО: новое месторождение нельзя добавить, пока нет наряда
-- (в журнале нет отдельной сущности месторождения).
SELECT 'А2-ДО: в raw_journal нет места для месторождения без наряда' AS demo;

DO $$
BEGIN
    INSERT INTO demo.raw_journal (
        order_no, well_no, field_name, license_holder,
        crew_code, chief_name, plan_start, method_codes, mandatory_flags
    ) VALUES (
        NULL, NULL, 'Восточно-Сургутское', 'ООО «Сургутнефтегаз»',
        NULL, NULL, NULL, NULL, NULL
    );
    RAISE NOTICE 'А2-ДО: вставка прошла — аномалии не было';
EXCEPTION WHEN not_null_violation THEN
    RAISE NOTICE 'А2-ДО: вставка невозможна (not_null_violation) — месторождение нельзя добавить без наряда';
END $$;

-- ПОСЛЕ (3НФ): месторождение добавляется независимо от нарядов.
BEGIN;
INSERT INTO demo.j3_field (field_name, license_holder)
VALUES ('Восточно-Сургутское', 'ООО «Сургутнефтегаз»');

SELECT 'А2-ПОСЛЕ: новое месторождение добавлено без единого наряда' AS demo;
SELECT * FROM demo.j3_field ORDER BY field_name;
ROLLBACK;


-- ---- А3. АНОМАЛИЯ УДАЛЕНИЯ -------------------------------------------
-- ДО: удаляем все наряды Мамонтовского -> вместе с ними из журнала
-- исчезают само месторождение, скважины 3105/3106 и бригада БНГ-01.
BEGIN;
DELETE FROM demo.raw_journal WHERE field_name = 'Мамонтовское';

SELECT 'А3-ДО: после удаления нарядов Мамонтовское, скважины и БНГ-01 исчезли' AS demo;
SELECT DISTINCT field_name FROM demo.raw_journal;
SELECT DISTINCT well_no    FROM demo.raw_journal;
SELECT DISTINCT crew_code  FROM demo.raw_journal;
ROLLBACK;

-- ПОСЛЕ (3НФ): удаляем наряды, а месторождение и бригада остаются.
BEGIN;
DELETE FROM demo.j3_order_method
 WHERE order_no IN (
     SELECT o.order_no
     FROM demo.j3_order o
     JOIN demo.j3_well  w ON w.well_no = o.well_no
     WHERE w.field_name = 'Мамонтовское'
 );

DELETE FROM demo.j3_order
 WHERE order_no IN (
     SELECT o.order_no
     FROM demo.j3_order o
     JOIN demo.j3_well  w ON w.well_no = o.well_no
     WHERE w.field_name = 'Мамонтовское'
 );

SELECT 'А3-ПОСЛЕ: наряды удалены, но месторождение, скважины и бригада на месте' AS demo;
SELECT * FROM demo.j3_field ORDER BY field_name;
SELECT * FROM demo.j3_well ORDER BY well_no;
SELECT * FROM demo.j3_crew  ORDER BY crew_code;
ROLLBACK;


-- =====================================================================
-- ИТОГОВАЯ СВЕРКА: структура 3НФ совпадает с боевой схемой gis.
-- =====================================================================
SELECT 'Итог: число строк таблиц 3НФ' AS demo;

SELECT 'j3_field'        AS table_name, count(*) FROM demo.j3_field
UNION ALL SELECT 'j3_well',         count(*) FROM demo.j3_well
UNION ALL SELECT 'j3_crew',         count(*) FROM demo.j3_crew
UNION ALL SELECT 'j3_method',       count(*) FROM demo.j3_method
UNION ALL SELECT 'j3_order',        count(*) FROM demo.j3_order
UNION ALL SELECT 'j3_order_method', count(*) FROM demo.j3_order_method;