#!/bin/bash
# ============================================================================
# GIS DATABASE INITIALIZATION
# Runs automatically ONCE on the first container start (when the volume is empty).
# ============================================================================
set -e

export PGTZ="Asia/Yekaterinburg"

run_sql() {
    echo ""
    echo "============================================================"
    echo ">>> Executing: $1"
    echo "============================================================"
    psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f "$1"
}

run_sql /init/ddl/00_database_settings.sql
run_sql /init/ddl/01_schema_tables.sql
run_sql /init/data/02_reference.sql
run_sql /init/data/03_events.sql
run_sql /init/data/04_checks.sql
run_sql /init/ddl/05_indexes.sql
run_sql /init/ddl/10_function.sql
run_sql /init/mart/12_mart_ddl.sql
run_sql /init/mart/13_mart_populate.sql

echo ""
echo "============================================================"
echo "=== GIS DATABASE INITIALIZATION COMPLETED SUCCESSFULLY ==="
echo "============================================================"
