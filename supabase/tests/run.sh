#!/usr/bin/env bash
# Builds a fresh local database from the migrations and runs every test file. Usage: bash supabase/tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
export PGHOST=${PGHOST:-/tmp/harmony-pg} PGUSER=${PGUSER:-postgres}
# The real project has the pgsql-http extension; locally a stand-in with scripted answers takes its place.
share=$(pg_config --sharedir)/extension
if [ ! -f "$share/http.control" ] || grep -q "LOCAL TEST STAND-IN" "$share/http.control"; then cp supabase/tests/fake_http/http.control supabase/tests/fake_http/http--1.6.sql "$share/"; fi
dropdb --if-exists harmony_test >/dev/null 2>&1 || true
createdb harmony_test
psql -q -v ON_ERROR_STOP=1 -d harmony_test -f supabase/tests/00_stub_supabase.sql >/dev/null
for f in supabase/migrations/*.sql; do psql -q -v ON_ERROR_STOP=1 -d harmony_test -f "$f" >/dev/null; done
fail=0
for t in supabase/tests/[1-9]*.sql; do
  if out=$(psql -q -v ON_ERROR_STOP=1 -d harmony_test -f "$t" 2>&1); then echo "PASS $t"; else echo "FAIL $t"; echo "$out" | tail -5; fail=1; fi
done
for t in supabase/tests/race_*.sh; do
  if out=$(bash "$t" 2>&1); then echo "$out" | tail -1; else echo "FAIL $t"; echo "$out" | tail -5; fail=1; fi
done
exit $fail
