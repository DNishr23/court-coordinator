#!/usr/bin/env bash
# Rebuild a scratch database for each test file and run it.
# Usage: PGHOST=/tmp PGPORT=5433 PGUSER=postgres tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
DB=${TEST_DB:-cc_test}
python3 tests/check_where.py
for test in tests/*_test.sql; do
  echo "=== $test"
  psql -q -v ON_ERROR_STOP=1 -d postgres -c "drop database if exists $DB" -c "create database $DB"
  psql -q -v ON_ERROR_STOP=1 -d "$DB" -f tests/supabase_shim.sql
  for f in supabase/migrations/*.sql; do psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"; done
  psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$test" 2>&1 | sed 's/^psql:[^ ]* NOTICE:  //'
done
