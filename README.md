# Курсовая работа: Проектирование БД проведения ГИС по месторождениям

**СУБД:** PostgreSQL 15 · **Схемы:** `gis` (OLTP), `mart` (витрина), `demo` (нормализация)
**Объём данных:** 2 512 рейсов · 8 606 кривых · 2 240 наряд-заказов · 250 скважин · 5 месторождений
**Запуск:** `docker compose up` — полностью воспроизводимый, детерминированный (без `random()`, `now()`)

---

## 1. Описание предметной области

### 1.1 Контекст

Геофизические исследования скважин (ГИС) — измерения физических свойств горных пород приборами, спускаемыми на кабеле. Заказчик (недропользователь, хранится в `field.license_holder`) оформляет **наряд-заказ** с программой работ (перечень методов ГИС, интервалы, обязательность). Исполнитель — **подрядчик**, закрепляющий за нарядом **бригаду**. Бригада выполняет **рейсы** (спуско-подъём компоновки приборов). Результат рейса — **кривые** (метаданные; значения — в LAS-файле). Материал проходит приёмку ОТК: принимается, принимается частично или бракуется.

**Зерно модели:** один рейс ГИС = одна строка таблицы фактов `gis.logging_run`.

### 1.2 Пять бизнес-вопросов

| № | Бизнес-вопрос | Конструкция SQL |
|---|---|---|
| **Б1** | Очередь на ГИС: какие скважины действующего фонда требуют исследования (нет принятых рейсов / последний рейс забракован / просрочен норматив 730 дней)? | коррелированный подзапрос |
| **Б2** | Качество подрядчиков: какие подрядчики дают наименьшую долю брака, повторных рейсов и НПВ? Как ранжируются внутри каждого месторождения? | оконные `RANK()` |
| **Б3** | Исполнение наряд-заказов: какая доля закрыта принятым материалом в плановый срок и как исполняемость зависит от сложности программы и месторождения? | CTE + `FILTER` |
| **Б4** | Удельная стоимость: как меняется руб./м по месяцам и подрядчикам? | CTE + `LAG()` |
| **Б5** | Метрологическая готовность: какие приборы имеют просроченную или истекающую за 30 дней поверку? Сколько рейсов и метров выполнено после срока поверки и сколько рейсов приходится на прихват/отказ аппаратуры (поиск по `qc_note`)? | CTE + полнотекстовый поиск |

---

## 2. Сущности и обоснование границ

### 2.1 Одиннадцать сущностей (схема `gis`)

| № | Сущность | Таблица | Роль | Связи |
|---|---|---|---|---|
| 1 | Месторождение | `field` | Верхний уровень иерархии; хранит недропользователя | 1 → M Скважина |
| 2 | Скважина | `well` | Объект исследования | 1 → M Наряд-заказ |
| 3 | Подрядчик | `contractor` | Сервисная организация-исполнитель | 1 → M Бригада |
| 4 | Бригада | `crew` | Подразделение подрядчика | 1 → M Наряд-заказ |
| 5 | **Наряд-заказ** | `work_order` | **Хаб модели:** скважина + бригада + сроки + программа | 1 → M Заказанный метод, 1 → M Рейс |
| 6 | Заказанный метод | `ordered_method` | Ассоциативная сущность: программа работ | M : M Наряд-заказ × Метод |
| 7 | Метод ГИС | `logging_method` | Справочник методов и единиц измерения | 1 → M Заказанный метод |
| 8 | **Рейс ГИС** | `logging_run` | **Таблица фактов:** одно событие спуско-подъёма | 1 → M Кривая, 1 → M Назначение аппаратуры |
| 9 | Каротажная кривая | `run_curve` | Результат рейса: метаданные | M : 1 Рейс |
| 10 | Назначение аппаратуры | `tool_assignment` | Ассоциативная сущность: компоновка приборов | M : M Рейс × Прибор |
| 11 | Скважинный прибор | `logging_tool` | Парк приборов с метрологическими датами | 1 → M Назначение аппаратуры |

Граф модели: **11 вершин, 10 связей, дерево** (цикломатическое число = 0).

### 2.2 Что сознательно не включено

| Не включено | Причина |
|---|---|
| Заказчик как отдельная сущность | Один недропользователь на месторождение → атрибут `field.license_holder` |
| Привязка кривой к справочнику методов | Метод только на стороне заказа; сравнение план/факт по методам вне границ |
| Принадлежность прибора подрядчику | Аналитика качества идёт по цепочке Подрядчик → Бригада → Наряд → Рейс |
| Привязка бригады к рейсу | Бригада закрепляется за нарядом; все рейсы наряда выполняет одна бригада |
| Кустовые площадки и пласты | Скважина напрямую на месторождении; ЦДНГ — атрибут `well.cdng_no` |
| История статусов и поверок прибора | Текущее состояние; историчность — в витрине через SCD-2 |
| Характеристики модели прибора | Зависят от модели, а не экземпляра → потребовали бы справочника моделей |
| Значения кривых по глубине | Хранятся путь к LAS-файлу, интервал, шаг, число точек |
| Договоры, тарифы, счета | Финансовый контур вне границ; стоимость рейса — атрибут факта |

---

## 3. Модели данных (нотация Crow's Foot)

### 3.1 Концептуальная модель данных (КМД)

```mermaid
flowchart LR
    classDef entity fill:#dce6f1,stroke:#333,stroke-width:1px,color:#000;
    classDef hub fill:#fde9d9,stroke:#b45f06,stroke-width:2px,color:#000,font-weight:bold;
    classDef fact fill:#e2efda,stroke:#38761d,stroke-width:2px,color:#000,font-weight:bold;

    FLD["Месторождение"]:::entity
    WELL["Скважина"]:::entity
    CTR["Подрядчик"]:::entity
    CREW["Бригада"]:::entity
    WO["Наряд-заказ"]:::hub
    PM["Заказанный метод"]:::entity
    METH["Метод ГИС"]:::entity
    RUN["Рейс ГИС"]:::fact
    CURVE["Каротажная кривая"]:::entity
    TA["Назначение аппаратуры"]:::entity
    TOOL["Скважинный прибор"]:::entity

    FLD --- WELL
    WELL --- WO
    CTR --- CREW
    CREW --- WO

    WO --- PM
    METH --- PM

    WO --- RUN
    RUN --- CURVE
    RUN --- TA
    TOOL --- TA
```

### 3.2 Логическая модель данных (ЛМД)

```mermaid
erDiagram
    FIELD {
        int field_id PK
        varchar field_name UK
        varchar field_code UK
        varchar region
        varchar license_holder
        smallint discovery_year
        boolean is_active
    }
    WELL {
        int well_id PK
        int field_id FK, UK
        varchar well_no UK
        smallint cdng_no
        varchar well_purpose
        varchar well_status
        date spud_date
        date commission_date
        numeric md_bottom_m
    }
    CONTRACTOR {
        int contractor_id PK
        varchar contractor_name UK
        varchar inn UK
        varchar base_region
        boolean is_active
    }
    CREW {
        int crew_id PK
        int contractor_id FK, UK
        varchar crew_code UK
        varchar chief_name
        varchar base_city
        boolean is_active
    }
    WORK_ORDER {
        int order_id PK
        varchar order_no UK
        int well_id FK
        int crew_id FK
        varchar order_purpose
        date plan_start_date
        date plan_end_date
        varchar order_status
        timestamptz created_at
    }
    ORDERED_METHOD {
        int order_id PK, FK
        int method_id PK, FK
        numeric planned_from_m
        numeric planned_to_m
        boolean is_mandatory
    }
    LOGGING_METHOD {
        int method_id PK
        varchar method_code UK
        varchar method_name
        varchar physical_field
        varchar measured_unit
        numeric standard_step_m
    }
    LOGGING_RUN {
        int run_id PK
        int order_id FK, UK
        smallint run_no UK
        varchar run_type
        timestamptz started_at
        timestamptz finished_at
        numeric depth_from_m
        numeric depth_to_m
        numeric recorded_m
        numeric npt_hours
        varchar run_status
        varchar defect_reason
        text qc_note
        numeric cost_rub
        date accepted_at
        varchar las_file_path
    }
    RUN_CURVE {
        int run_id PK, FK
        varchar curve_mnemonic PK
        varchar measure_unit
        numeric depth_from_m
        numeric depth_to_m
        numeric sample_step_m
        int point_count
        varchar curve_quality
    }
    TOOL_ASSIGNMENT {
        int run_id PK, FK
        int tool_id PK, FK
        numeric depth_from_m
        numeric depth_to_m
    }
    LOGGING_TOOL {
        int tool_id PK
        varchar tool_model UK
        varchar serial_no UK
        date calibration_date
        date calibration_due_date
        varchar tool_status
    }

    FIELD          ||--o{ WELL            : "содержит"
    WELL           ||--o{ WORK_ORDER      : "исследуется по"
    CONTRACTOR     ||--o{ CREW            : "располагает"
    CREW           ||--o{ WORK_ORDER      : "исполняет"
    WORK_ORDER     ||--o{ ORDERED_METHOD  : "заказывает"
    LOGGING_METHOD ||--o{ ORDERED_METHOD  : "заказан как"
    WORK_ORDER     ||--o{ LOGGING_RUN     : "порождает"
    LOGGING_RUN    ||--o{ RUN_CURVE       : "записывает"
    LOGGING_RUN    ||--o{ TOOL_ASSIGNMENT : "оснащён"
    LOGGING_TOOL   ||--o{ TOOL_ASSIGNMENT : "назначен в"
```

**Ключи ЛМД:**

| Таблица | PK | UNIQUE (естественный ключ) |
|---|---|---|
| `field` | `field_id` | `field_name`; `field_code` |
| `well` | `well_id` | `uq_well (field_id, well_no)` |
| `contractor` | `contractor_id` | `contractor_name`; `inn` |
| `crew` | `crew_id` | `uq_crew (contractor_id, crew_code)` |
| `work_order` | `order_id` | `order_no` |
| `ordered_method` | `(order_id, method_id)` | = PK |
| `logging_method` | `method_id` | `method_code` |
| `logging_run` | `run_id` | `uq_run_no (order_id, run_no)` |
| `run_curve` | `(run_id, curve_mnemonic)` | = PK |
| `tool_assignment` | `(run_id, tool_id)` | = PK |
| `logging_tool` | `tool_id` | `uq_tool (tool_model, serial_no)` |

### 3.3 Физическая модель данных (ФМД), PostgreSQL 15

```mermaid
erDiagram
    FIELD {
        int field_id PK "GENERATED BY DEFAULT AS IDENTITY"
        varchar field_name UK "varchar(80) NOT NULL UNIQUE; CHECK btrim"
        varchar field_code UK "varchar(12) NOT NULL UNIQUE; CHECK btrim"
        varchar region "varchar(60) NOT NULL"
        varchar license_holder "varchar(120) NOT NULL"
        smallint discovery_year "NOT NULL CHECK 1930..2030"
        boolean is_active "NOT NULL DEFAULT true"
    }
    WELL {
        int well_id PK "IDENTITY"
        int field_id FK, UK "NOT NULL; uq_well(field_id, well_no); RESTRICT"
        varchar well_no UK "varchar(16) NOT NULL; CHECK btrim"
        smallint cdng_no "NOT NULL CHECK 1..30"
        varchar well_purpose "varchar(20) NOT NULL CHECK IN 4 значения"
        varchar well_status "varchar(20) NOT NULL CHECK IN 5 значений"
        date spud_date "NOT NULL"
        date commission_date "NULL; ck_well_commission: >= spud_date"
        numeric md_bottom_m "numeric(7,2) NOT NULL CHECK > 0 AND <= 12000"
    }
    CONTRACTOR {
        int contractor_id PK "IDENTITY"
        varchar contractor_name UK "varchar(120) NOT NULL UNIQUE; CHECK btrim"
        varchar inn UK "varchar(12) NOT NULL UNIQUE; CHECK regex"
        varchar base_region "varchar(60) NOT NULL"
        boolean is_active "NOT NULL DEFAULT true"
    }
    CREW {
        int crew_id PK "IDENTITY"
        int contractor_id FK, UK "NOT NULL; uq_crew; RESTRICT"
        varchar crew_code UK "varchar(16) NOT NULL; CHECK btrim"
        varchar chief_name "varchar(80) NOT NULL; CHECK btrim"
        varchar base_city "varchar(60) NOT NULL"
        boolean is_active "NOT NULL DEFAULT true"
    }
    WORK_ORDER {
        int order_id PK "IDENTITY"
        varchar order_no UK "varchar(24) NOT NULL UNIQUE; CHECK btrim"
        int well_id FK "NOT NULL; RESTRICT; ix_work_order_well"
        int crew_id FK "NOT NULL; RESTRICT"
        varchar order_purpose "varchar(30) NOT NULL CHECK IN 4 значения"
        date plan_start_date "NOT NULL"
        date plan_end_date "NOT NULL; ck_order_plan_dates"
        varchar order_status "varchar(12) NOT NULL DEFAULT 'Создан'; CHECK IN 4"
        timestamptz created_at "NOT NULL DEFAULT now()"
    }
    ORDERED_METHOD {
        int order_id PK, FK "PK(order_id, method_id); CASCADE"
        int method_id PK, FK "PK(order_id, method_id); RESTRICT"
        numeric planned_from_m "numeric(7,2) NOT NULL CHECK >= 0"
        numeric planned_to_m "numeric(7,2) NOT NULL; ck_ordered_method_depth"
        boolean is_mandatory "NOT NULL DEFAULT true"
    }
    LOGGING_METHOD {
        int method_id PK "IDENTITY"
        varchar method_code UK "varchar(12) NOT NULL UNIQUE; CHECK btrim"
        varchar method_name "varchar(80) NOT NULL"
        varchar physical_field "varchar(20) NOT NULL CHECK IN 5 значений"
        varchar measured_unit "varchar(16) NOT NULL"
        numeric standard_step_m "numeric(5,3) NOT NULL CHECK > 0 AND <= 50"
    }
    LOGGING_RUN {
        int run_id PK "IDENTITY"
        int order_id FK, UK "NOT NULL; uq_run_no(order_id, run_no); RESTRICT"
        smallint run_no UK "NOT NULL CHECK > 0"
        varchar run_type "varchar(14) NOT NULL CHECK IN 3 значения"
        timestamptz started_at "NOT NULL"
        timestamptz finished_at "NULL; ck_run_time; ck_run_finished"
        numeric depth_from_m "numeric(7,2) NOT NULL CHECK >= 0"
        numeric depth_to_m "numeric(7,2) NOT NULL; ck_run_depth"
        numeric recorded_m "numeric(7,2) GENERATED ALWAYS AS depth_to_m - depth_from_m STORED"
        numeric npt_hours "numeric(5,2) NOT NULL DEFAULT 0 CHECK >= 0"
        varchar run_status "varchar(18) NOT NULL DEFAULT 'В работе'; CHECK IN 4; ck_run_finished / ck_run_defect / ck_run_billed / ck_run_accepted"
        varchar defect_reason "varchar(30) NULL CHECK IN 5 значений; ck_run_defect"
        text qc_note "NULL; ix_run_qc_note_gin"
        numeric cost_rub "numeric(12,2) NULL CHECK >= 0; ck_run_billed"
        date accepted_at "NULL; ck_run_accepted"
        varchar las_file_path "varchar(200) NULL"
    }
    RUN_CURVE {
        int run_id PK, FK "PK(run_id, curve_mnemonic); CASCADE"
        varchar curve_mnemonic PK "varchar(12) NOT NULL; CHECK btrim"
        varchar measure_unit "varchar(16) NOT NULL"
        numeric depth_from_m "numeric(7,2) NOT NULL CHECK >= 0"
        numeric depth_to_m "numeric(7,2) NOT NULL; ck_curve_depth"
        numeric sample_step_m "numeric(5,3) NOT NULL CHECK > 0"
        int point_count "NOT NULL CHECK > 0"
        varchar curve_quality "varchar(16) NOT NULL CHECK IN 3 значения"
    }
    TOOL_ASSIGNMENT {
        int run_id PK, FK "PK(run_id, tool_id); CASCADE"
        int tool_id PK, FK "PK(run_id, tool_id); RESTRICT; ix_assignment_tool_run"
        numeric depth_from_m "numeric(7,2) NOT NULL CHECK >= 0"
        numeric depth_to_m "numeric(7,2) NOT NULL; ck_assignment_depth"
    }
    LOGGING_TOOL {
        int tool_id PK "IDENTITY"
        varchar tool_model UK "varchar(40) NOT NULL; CHECK btrim; uq_tool"
        varchar serial_no UK "varchar(16) NOT NULL; CHECK btrim"
        date calibration_date "NOT NULL"
        date calibration_due_date "NOT NULL; ck_tool_calibration"
        varchar tool_status "varchar(12) NOT NULL DEFAULT 'Резерв'; CHECK IN 4 значения"
    }

    FIELD          ||--o{ WELL            : "fk_well_field"
    WELL           ||--o{ WORK_ORDER      : "fk_order_well"
    CONTRACTOR     ||--o{ CREW            : "fk_crew_contractor"
    CREW           ||--o{ WORK_ORDER      : "fk_order_crew"
    WORK_ORDER     ||--o{ ORDERED_METHOD  : "fk_ordered_method_order"
    LOGGING_METHOD ||--o{ ORDERED_METHOD  : "fk_ordered_method_method"
    WORK_ORDER     ||--o{ LOGGING_RUN     : "fk_run_order"
    LOGGING_RUN    ||--o{ RUN_CURVE       : "fk_curve_run"
    LOGGING_RUN    ||--o{ TOOL_ASSIGNMENT : "fk_assignment_run"
    LOGGING_TOOL   ||--o{ TOOL_ASSIGNMENT : "fk_assignment_tool"
```

### 3.4 Словарь данных

**Внешние ключи (10):**

| Ограничение | Дочерняя → родительская | ON DELETE |
|---|---|---|
| `fk_well_field` | `well.field_id` → `field` | RESTRICT |
| `fk_crew_contractor` | `crew.contractor_id` → `contractor` | RESTRICT |
| `fk_order_well` | `work_order.well_id` → `well` | RESTRICT |
| `fk_order_crew` | `work_order.crew_id` → `crew` | RESTRICT |
| `fk_ordered_method_order` | `ordered_method.order_id` → `work_order` | CASCADE |
| `fk_ordered_method_method` | `ordered_method.method_id` → `logging_method` | RESTRICT |
| `fk_run_order` | `logging_run.order_id` → `work_order` | RESTRICT |
| `fk_curve_run` | `run_curve.run_id` → `logging_run` | CASCADE |
| `fk_assignment_run` | `tool_assignment.run_id` → `logging_run` | CASCADE |
| `fk_assignment_tool` | `tool_assignment.tool_id` → `logging_tool` | RESTRICT |

**Именованные межполевые CHECK (12):**

| Ограничение | Таблица | Условие |
|---|---|---|
| `ck_well_commission` | `well` | `commission_date IS NULL OR commission_date >= spud_date` |
| `ck_order_plan_dates` | `work_order` | `plan_end_date >= plan_start_date` |
| `ck_ordered_method_depth` | `ordered_method` | `planned_to_m > planned_from_m AND planned_to_m <= 12000` |
| `ck_tool_calibration` | `logging_tool` | `calibration_due_date > calibration_date` |
| `ck_run_time` | `logging_run` | `finished_at IS NULL OR finished_at > started_at` |
| `ck_run_depth` | `logging_run` | `depth_to_m > depth_from_m AND depth_to_m <= 12000` |
| `ck_run_finished` | `logging_run` | `(run_status <> 'В работе') = (finished_at IS NOT NULL)` |
| `ck_run_defect` | `logging_run` | `(run_status IN ('Брак','Принят частично')) = (defect_reason IS NOT NULL)` |
| `ck_run_billed` | `logging_run` | `(run_status IN ('Принят','Принят частично')) = (cost_rub IS NOT NULL)` |
| `ck_run_accepted` | `logging_run` | `(run_status IN ('Принят','Принят частично')) = (accepted_at IS NOT NULL)` |
| `ck_assignment_depth` | `tool_assignment` | `depth_to_m > depth_from_m AND depth_to_m <= 12000` |
| `ck_curve_depth` | `run_curve` | `depth_to_m > depth_from_m AND depth_to_m <= 12000` |

**Вычисляемые поля и значения по умолчанию:**

| Таблица.поле | Механизм |
|---|---|
| `logging_run.recorded_m` | `GENERATED ALWAYS AS (depth_to_m - depth_from_m) STORED` |
| `work_order.created_at` | `DEFAULT now()` |
| `logging_run.npt_hours` | `DEFAULT 0` |
| `logging_tool.tool_status` | `DEFAULT 'Резерв'` |
| `ordered_method.is_mandatory` | `DEFAULT true` |

---

## 4. Нормализация и демонстрация аномалий

### 4.1 Рабочая схема `gis` в 3НФ

Все таблицы `gis` имеют одноколоночный суррогатный ключ → 2НФ выполняется автоматически. Составные ключи — только в связках (`ordered_method`, `run_curve`, `tool_assignment`); их неключевые поля зависят от полного ключа. Транзитивных зависимостей нет.

### 4.2 Демонстрация: 0НФ → 1НФ → 2НФ → 3НФ

**Файл:** `normalization_demo/normalization_demo.sql` (схема `demo`)

**Этапы:**

| Этап | Результат | Что устранено |
|---|---|---|
| 0НФ | `demo.raw_journal` (5 строк) | Исходный «журнал из Excel»: методы списком через `;` в одной ячейке |
| 1НФ | `demo.journal_1nf` (9 строк) | Повторяющиеся группы развёрнуты через `unnest(string_to_array(...))` |
| 2НФ | `j2_order` + `j2_method` + `j2_order_method` | Частичные зависимости вынесены: данные наряда → `j2_order`, данные метода → `j2_method` |
| 3НФ | `j3_field`, `j3_well`, `j3_crew`, `j3_method`, `j3_order`, `j3_order_method` | Транзитивные зависимости устранены: `well_no → field_name → license_holder`, `crew_code → chief_name` |

**Аномалии продемонстрированы:**

| Аномалия | 0НФ / 1НФ | 3НФ |
|---|---|---|
| Обновления | `license_holder` продублирован в 3 строках → правка одной создаёт противоречие | Одна строка в `j3_field` → одна правка |
| Вставки | Нельзя добавить месторождение без наряда | `INSERT INTO j3_field VALUES (...)` без наряда |
| Удаления | Удаление нарядов Мамонтовского → исчезают месторождение и бригада | Наряды удалены, `j3_field` и `j3_crew` на месте |

Разложение демо-журнала воспроизводит структуру боевой схемы `gis`: `field`, `well`, `crew`, `logging_method`, `work_order`, `ordered_method`.

---

## 5. Структура БД и ограничения целостности

**Файл:** `ddl/01_schema_tables.sql`

| Элемент | Реализация |
|---|---|
| PK | Все 11 таблиц: `GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY` или составные |
| FK | 10 внешних ключей с `ON DELETE RESTRICT / CASCADE` |
| CHECK | 12 именованных межполевых + доменные (`CHECK IN`, `CHECK BETWEEN`, `CHECK btrim`) |
| NOT NULL | Все обязательные атрибуты |
| UNIQUE | 10 ограничений (4 составных: `uq_well`, `uq_crew`, `uq_run_no`, `uq_tool`; 6 одиночных: `uq_field_name`, `uq_field_code`, `uq_contractor_name`, `uq_contractor_inn`, `uq_method_code`, `uq_order_no`) |
| GENERATED | `logging_run.recorded_m = depth_to_m - depth_from_m STORED` |
| Типы | `numeric(7,2)` для глубин, `numeric(12,2)` для стоимостей, `smallint` для годов/номеров, `timestamptz` для моментов времени, `boolean` для флагов, `text` для свободного текста |
| Комментарии | `COMMENT ON TABLE / COLUMN` для всех 11 таблиц и каждого столбца |

**Проверка:** `queries_checks/check_create_tables.sql` → 11 таблиц, 10 FK, комментарии на каждом столбце.

---

## 6. Генерация данных

**Файлы:** `data/02_reference.sql`, `data/03_events.sql`, `data/04_checks.sql`

| Таблица | Строк | Способ |
|---|---|---|
| `field` | 5 | `INSERT VALUES` (реальные названия) |
| `contractor` | 4 | `INSERT VALUES` (реальные компании) |
| `crew` | 8 | `INSERT VALUES` (по 2 на подрядчика) |
| `logging_method` | 8 | `INSERT VALUES` (реальные методы ГИС) |
| `logging_tool` | 24 | 6 моделей × 4 серийных номера; поверка: 4 просрочены, 4 истекают, 16 с запасом |
| `well` | 250 | `generate_series(1, 250)`; по 50 на месторождение; 80 % действующие |
| `work_order` | 2 240 | По 10 на скважину; детерминированные даты, бригады, цели |
| `ordered_method` | 7 840 | ГК всегда + 1–4 метода со сдвигом |
| **`logging_run`** | **2 512** | Основной рейс + повторный при браке + контрольный; **≥ 1000 ✓** |
| `tool_assignment` | 5 024 | 1–3 прибора на рейс |
| `run_curve` | 8 606 | По одной кривой на каждый заказанный метод |

**Детерминированность:** `SET max_parallel_workers_per_gather = 0;` — без `random()`, `setseed()`, `now()`. Все даты — фиксированные литералы. Отчётная дата: **2026-12-15**.

**Реалистичность распределения:**

| Параметр | Значение |
|---|---|
| Статусы рейсов | Принят ~87 %, Брак ~7 %, Принят частично ~5 %, В работе ~1 % |
| Порог брака по подрядчикам | 3 / 5 / 8 / 12 % + 2 % в зимние месяцы |
| Помесячная неравномерность | `min/avg ≥ 0.5` |
| Хронология | Рейсы вставлены в порядке дат |

**Протокол контроля качества** (`data/04_checks.sql`): объёмы, распределения, инварианты (кривая в интервале рейса, забой рейса ≤ забой скважины, заказанный интервал ≤ забой, число точек согласовано с шагом, приёмка не раньше окончания рейса и др.) — все проверки возвращают `PASS`.

---

## 7. Индексы и оптимизация

### 7.1 Пользовательские индексы

**Файл:** `ddl/05_indexes.sql`

| Индекс | Таблица | Вид | Размер | Назначение |
|---|---|---|---|---|
| `ix_work_order_well` | `work_order` | B-tree по FK `(well_id)` | 40 kB | Б1, Б3: наряды скважины |
| `ix_assignment_tool_run` | `tool_assignment` | Составной B-tree `(tool_id, run_id)` | 128 kB | Б5: рейсы прибора; Index Only Scan |
| `ix_run_defect_started` | `logging_run` | Частичный B-tree `(started_at) WHERE run_status IN ('Брак','Принят частично')` | 16 kB | Б2: проблемные рейсы за период |
| `ix_run_qc_note_gin` | `logging_run` | GIN по выражению, частичный: `to_tsvector('russian', qc_note) WHERE qc_note IS NOT NULL` | 32 kB | Б5: полнотекстовый поиск по заключениям ОТК |

**Четыре индекса:** B-tree, составной, частичный, GIN. **BRIN проверен и отклонён:** на ~67 страницах `logging_run` BRIN не даёт выигрыша — планировщик выбирает Seq Scan (подтверждено бенчмарком B5).

**Индексы не нужны на:**
- `logging_run.order_id` — левый префикс `uq_run_no (order_id, run_no)`
- `ordered_method.order_id` — левый префикс PK
- `run_curve.run_id` — левый префикс PK
- `tool_assignment.run_id` — левый префикс PK
- Справочники (5–24 строки) — Seq Scan дешевле индексного доступа

### 7.2 EXPLAIN (ANALYZE, BUFFERS) — до и после

**Файлы бенчмарков:** `queries/06_bench_queries.sql` · **Результаты:** `report_indexes/`

| № | Запрос | План ДО | План ПОСЛЕ | Время ДО | Время ПОСЛЕ | Buffers ДО → ПОСЛЕ |
|---|---|---|---|---|---|---|
| B1 | Наряды скважины 5 | Seq Scan (отброшено 2 230) | Bitmap Index Scan `ix_work_order_well` | 0.157 мс | 0.043 мс | 73 → 12 |
| B2 | Рейсы прибора 1 | Seq Scan (отброшено 4 920) | **Index Only Scan** `ix_assignment_tool_run` (Heap Fetches: 0) | 0.219 мс | 0.040 мс | 32 → 3 |
| B3 | Проблемные рейсы за неделю | Seq Scan (отброшено 2 509) | Index Scan `ix_run_defect_started` | 0.324 мс | 0.023 мс | 67 → 4 |
| B4 | Поиск «прихват» в ОТК | Seq Scan + `to_tsvector` на каждой строке | Bitmap Index Scan `ix_run_qc_note_gin` | 6.731 мс | 0.643 мс | 367 → 371 |

**Что объясняет ускорение:**
- **B1, B2, B3** — сокращение чтения: индекс читает 3–12 страниц вместо 32–73.
- **B4** — сокращение CPU: GIN хранит уже разобранный `tsvector`; `to_tsvector()` не вызывается для каждой строки. Время падает в **10.5×**, buffers почти не меняются (выигрыш в CPU, а не в чтении).

**Подтверждение использования:** `pg_stat_user_indexes.idx_scan = 2` у всех четырёх индексов после бенчмарка.

---

## 8. Сложные бизнес-запросы

**Файл:** `queries/08_business_queries.sql` · **Результаты:** `report_business/results_Q1-Q5.txt`

| Запрос | Бизнес-вопрос | Конструкции | Результат |
|---|---|---|---|
| **Q1** | Б1: Очередь скважин на ГИС | 2 коррелированных подзапроса, CTE, `CASE` | ~71 скважина действующего фонда в очереди |
| **Q2** | Б2: Рейтинг подрядчиков внутри месторождения | CTE, `FILTER`, `RANK() OVER` | 20 строк (5 месторождений × 4 подрядчика) |
| **Q3** | Б3: Исполнение наряд-заказов | 2 CTE, `FILTER`, `EXISTS` | 20 строк (5 месторождений × 4 варианта числа методов) |
| **Q4** | Б4: Удельная стоимость руб./м | CTE, `LAG() OVER` | ~140 строк (35 месяцев × 4 подрядчика) |
| **Q5** | Б5: Метрологическая готовность + прихват/отказ | CTE `MATERIALIZED`, полнотекстовый поиск, `FILTER` | 8 приборов в зоне внимания |

**Проверка индексов:** `queries/09_explain_business.sql` — планы E1 (Q1 → `ix_work_order_well`), E2 (Q5 → `ix_run_qc_note_gin`), E3 (Q2 → Seq Scan + Hash Join, честный контрпример).

---

## 9. PL/pgSQL-функция

**Файл:** `ddl/10_function.sql` · **Тесты:** `queries/11_function_tests.sql` · **Результаты:** `report_function/`

### `gis.f_contractor_quality(p_contractor_id int, p_date_from date, p_date_to date)`

Возвращает карточку качества подрядчика за период: `runs_total`, `runs_finished`, `defect_pct`, `repeat_pct`, `npt_per_1000m`, `verdict`.

### Обработка граничных случаев

| Случай | Реализация | Тест |
|---|---|---|
| `NULL` в любом параметре | `RAISE EXCEPTION` | T6 ✓ |
| Инверсия дат | `RAISE EXCEPTION` | T7 ✓ |
| Подрядчик не найден | `RAISE EXCEPTION` | T8 ✓ |
| Нет рейсов в периоде | `runs_total = 0`, метрики `NULL`, вердикт «Нет рейсов в периоде» | T3 ✓ |
| Все рейсы «В работе» (деление на 0) | `runs_finished = 0`, метрики `NULL`, вердикт «Все рейсы в работе» | T5 ✓ |
| Малая выборка (< 30 завершённых) | Вердикт начинается с «Малая выборка (…)» | T4 ✓ |

### Результаты тестов

| Тест | Подрядчик | Период | `defect_pct` | Вердикт |
|---|---|---|---|---|
| T1 | ТНГ-Групп (1) | 2024–2026 | 4.2 % | Отличное качество |
| T2 | Башнефтегеофизика (4) | 2024–2026 | 11.1 % | Требует контроля |
| T3 | ТНГ-Групп (1) | 2018 | — | Нет рейсов в периоде |
| T4 | Тверьгеофизика (2) | 2 недели | 25.0 % | Малая выборка (4 завершённых рейсов) |
| T5 | Тест-Геофизика (временная) | декабрь 2026 | — | Все рейсы в работе |
| T9 | Все 4 подрядчика | 2024–2026 | 4.2 → 11.1 % | Рейтинг от лучшего к худшему |

---

## 10. Витрина данных Кимбалла

**Файлы:** `mart/12_mart_ddl.sql`, `mart/13_mart_populate.sql`, `mart/14_mart_queries.sql` · **Результаты:** `report_mart/`

### Архитектура

```
mart.fact_logging_run          ← факт: один рейс = одна строка (2 512 строк)
  ├── mart.dim_well            ← SCD-2: версии состояния фонда (487 строк)
  ├── mart.dim_contractor      ← SCD-1: текущее состояние (4 строки)
  └── mart.dim_date            ← календарь 2024–2026 (1 096 строк)
```

**Меры факта:** `recorded_m`, `npt_hours`, `duration_hours`, `cost_rub`, `curves_count`.
**Флаги:** `is_defect`, `is_partial`, `is_wip`, `is_repeat`.
**Вырожденное измерение:** `order_no`.

### SCD-2 в `dim_well`

| Версия | `well_status` | `effective_from` | `effective_to` |
|---|---|---|---|
| 1 | `В бурении` | `spud_date` | `commission_date − 1` |
| 2 | Текущий статус из OLTP | `commission_date` | `9999-12-31` |

- 237 скважин × 2 версии + 13 скважин × 1 версия = **487 строк**
- Защита: `UNIQUE (well_id, effective_from)`, `CHECK (effective_to >= effective_from)`, `CHECK (is_current = (effective_to = DATE '9999-12-31'))`

### Проверки целостности витрины

| Проверка | Результат |
|---|---|
| **М1.** Сверка с OLTP: строки и суммы мер | `PASS` (2 512 строк, метры и стоимость совпадают) |
| **М2.** Версии скважины 5 | 2 версии: «В бурении» → «Действующая» |
| **М3.** Контроль версий: пересечения, разрывы, `is_current` | `overlaps = 0`, `gaps = 0`, `current_versions = wells_total = 250` |
| **М4.** Фонд скважин на две даты (point-in-time) | 2016-06-01: 44 скважины; 2026-12-15: 250 скважин |
| **М5.** Атрибуция фактов: рейс без версии | `runs_without_version = 0` |
| **М6.** Бизнес-агрегат: брак и руб./м по месторождению и году | 7 строк |
| **М7.** Качество подрядчиков (сверка с Q2) | Порядок по браку: ТНГ-Групп (4.2 %) → Тверьгеофизика (5.2 %) → Когалымнефтегеофизика (9.4 %) → Башнефтегеофизика (11.1 %) |

---

## 11. Воспроизводимый запуск (Docker)

### Быстрый старт

```bash
docker compose up -d
```

Контейнер поднимает PostgreSQL 15, автоматически выполняет все скрипты при первом старте (том пуст). Повторный `docker compose up` использует существующий том.

### Подключение к БД

| Параметр | Значение |
|---|---|
| Порт | `5431` (хост) → `5432` (контейнер) |
| Пользователь / пароль | `postgres` / `password` |
| База | `gis_db` |
| `search_path` | `gis, mart, demo, public` |
| Часовой пояс | `Asia/Yekaterinburg` (UTC+5) |

### Порядок скриптов в `init_scripts/init.sh`

```
1. ddl/00_database_settings.sql      ← timezone, search_path, схемы
2. ddl/01_schema_tables.sql          ← 11 таблиц + ограничения + комментарии
3. data/02_reference.sql             ← справочники и фонд (250 скважин)
4. data/03_events.sql                ← событийный контур (~8 606 кривых)
5. data/04_checks.sql                ← протокол контроля качества
6. ddl/05_indexes.sql                ← 4 индекса + VACUUM (ANALYZE)
7. ddl/10_function.sql               ← PL/pgSQL-функция
8. mart/12_mart_ddl.sql              ← витрина: DDL
9. mart/13_mart_populate.sql         ← витрина: загрузка (SCD-2)
```

### Структура репозитория

```
├── ddl/
│   ├── 00_database_settings.sql
│   ├── 01_schema_tables.sql
│   ├── 05_indexes.sql
│   └── 10_function.sql
├── data/
│   ├── 02_reference.sql
│   ├── 03_events.sql
│   └── 04_checks.sql
├── queries/
│   ├── 06_bench_queries.sql
│   ├── 07_index_metrics.sql
│   ├── 08_business_queries.sql
│   ├── 09_explain_business.sql
│   └── 11_function_tests.sql
├── queries_utility/
│   └── 05a_indexes_drop.sql
├── queries_checks/
│   ├── brin_vs_btree.sql          ← опциональный опыт
│   └── check_create_tables.sql
├── mart/
│   ├── 12_mart_ddl.sql
│   ├── 13_mart_populate.sql
│   └── 14_mart_queries.sql
├── normalization_demo/
│   └── normalization_demo.sql
├── report_indexes/
│   ├── indexes_before.txt
│   ├── indexes_after.txt
│   └── indexes_metrics.txt
├── report_business/
│   ├── results_Q1-Q5.txt
│   └── results_E1-E3.txt
├── report_function/
│   └── result_test_function.txt
├── report_mart/
│   └── result_test_mart.txt
├── init_scripts/
│   └── init.sh
├── docker-compose.yml
└── README.md
```

---

## Сводка

| Показатель | Значение |
|---|---|
| Сущностей | 11 |
| Связей / внешних ключей | 10 |
| Цикломатическое число графа | `10 − 11 + 1 = 0` → дерево |
| Атрибутов | 81 |
| Составных PK | 3 (`ordered_method`, `run_curve`, `tool_assignment`) |
| Составных UNIQUE | 4 (`uq_well`, `uq_crew`, `uq_run_no`, `uq_tool`) |
| Именованных межполевых CHECK | 12 (4 симметричных по статусу рейса) |
| Тип ключей | только `int` |
| Индексов | 4 (B-tree, составной, частичный, GIN) |
| Строк в таблице фактов | 2 512 (≥ 1 000 ✓) |
| Бизнес-запросов | 5 |
| Тестов функции | 9 |
| Проверок витрины | 7 |