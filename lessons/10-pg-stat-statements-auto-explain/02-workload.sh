#!/usr/bin/env bash
# "Bir günlük trafik": pgbench ile karışık yük. JDBC gibi prepared statement kullanıyoruz (-M prepared).
# -t istemci başınadır: -c 2 -t 10000 = 20.000 çalıştırma.
# Kullanım: PGHOST=localhost PGUSER=postgres ./02-workload.sh
set -euo pipefail
cd "$(dirname "$0")/pgbench"
DB=${PGDATABASE:-dersler}
run() { pgbench -n -M prepared -c 2 -j 2 "$@" "$DB" 2>&1 | grep -E "^(number of transactions actually|latency average|tps)" ; }
echo "== hot_customer";          run -t 10000 -f hot_customer.sql
echo "== recent_orders";         run -t 1000  -f recent_orders.sql
echo "== pay_order";             run -t 1000  -f pay_order.sql
echo "== customer_orders";       run -t 150   -f customer_orders.sql
echo "== top_customers_report";  run -t 5     -f top_customers_report.sql
