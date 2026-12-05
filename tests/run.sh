#!/usr/bin/env bash
# Rebuild a scratch database and run the access-rule tests.
# Usage: PGHOST=/tmp PGPORT=5433 PGUSER=postgres tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
DB=${TEST_DB:-cc_test}
psql -q -v ON_ERROR_STOP=1 -d postgres -c "drop database if exists $DB" -c "create database $DB"
psql -q -v ON_ERROR_STOP=1 -d "$DB" -f tests/supabase_shim.sql
for f in supabase/migrations/*.sql; do psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"; done
psql -q -v ON_ERROR_STOP=1 -d "$DB" -f tests/access_rules_test.sql 2>&1 | sed 's/^psql:[^ ]* NOTICE:  //'
