ALTER DATABASE gis_db SET timezone    = 'Asia/Yekaterinburg';
ALTER DATABASE gis_db SET search_path = gis, mart, demo, public;

CREATE SCHEMA IF NOT EXISTS gis;
CREATE SCHEMA IF NOT EXISTS mart;
CREATE SCHEMA IF NOT EXISTS demo;

COMMENT ON SCHEMA gis  IS 'Проведение ГИС по месторождениям';
COMMENT ON SCHEMA mart IS 'Витрина Кимбалла';
COMMENT ON SCHEMA demo IS 'Демонстрация нормализации';