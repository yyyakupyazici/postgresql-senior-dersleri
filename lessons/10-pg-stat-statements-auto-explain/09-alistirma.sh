#!/usr/bin/env bash
# Alıştırma yükü. Önce: psql -c "SELECT pg_stat_statements_reset()"
set -euo pipefail
cd "$(dirname "$0")/pgbench"
DB=${PGDATABASE:-dersler}
run() { pgbench -n -M prepared -c 2 -j 2 "$@" "$DB" 2>&1 | grep -E "^(number of transactions actually|latency average)" ; }
echo "== hot_customer";       run -t 10000 -f hot_customer.sql
echo "== order_status_widget"; run -t 200  -f order_status_widget.sql
echo "== login";              run -t 1000  -f login.sql
echo "== customer_orders";    run -t 150   -f customer_orders.sql
