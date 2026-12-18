#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
ozet() { awk -v ad="$1" '/latency average/{l=$4} /^tps/{t=$3} END{printf "%-34s tps=%8.0f   ortalama=%8.2f ms\n", ad, t, l}'; }
q -c "CREATE INDEX IF NOT EXISTS orders_customer ON orders (customer_id, created_at DESC)"
cat > $G/oku.sql <<'S'
\set c random(1, 100000)
BEGIN;
SELECT * FROM customer WHERE id = :c;
SELECT id, total, status FROM orders WHERE customer_id = :c ORDER BY created_at DESC LIMIT 10;
COMMIT;
S
pgbench -n -c 8 -j 2 -T 5 -f $G/oku.sql >/dev/null 2>&1
echo "== 1. Daha çok bağlantı = daha çok iş mi? ($(nproc) çekirdek)"
for c in 1 2 4 8 16 32 64 128 200; do pgbench -n -c $c -j 2 -T 4 -f $G/oku.sql 2>&1 | ozet "$c bağlantı"; done

echo "== 2. Bağlantı açmanın bedeli (8 istemci)"
pgbench -n -c 8 -j 2 -T 4 -f $G/oku.sql 2>&1 | ozet "kalıcı bağlantı"
pgbench -n -C -c 8 -j 2 -T 4 -f $G/oku.sql 2>&1 | ozet "her transaction'da yeni bağlantı"

echo "== 3. Transaction içinde dış servis çağrısı (50 ms), 64 istek, 10 bağlantılık havuz"
command -v pgbouncer >/dev/null || { echo "pgbouncer yok, atlandı"; exit 0; }
cat > $G/b.ini <<S
[databases]
platform = host=127.0.0.1 port=$PGPORT dbname=platform pool_size=10
tekli    = host=127.0.0.1 port=$PGPORT dbname=platform pool_size=1
[pgbouncer]
listen_addr = 127.0.0.1
listen_port = $((PGPORT + 2))
auth_type = any
pool_mode = transaction
max_client_conn = 1000
logfile = $G/b.log
pidfile = $G/b.pid
unix_socket_dir =
ignore_startup_parameters = extra_float_digits
S
sed -i 's/^\(platform\|tekli\)\(.*\)$/\1\2 user=postgres/' $G/b.ini
pgbouncer -d -q $G/b.ini; sleep 1
printf '\\set c random(1, 100000)\nBEGIN;\nSELECT * FROM customer WHERE id = :c;\n\\sleep 50 ms\nSELECT count(*) FROM orders WHERE customer_id = :c;\nCOMMIT;\n' > $G/ic.sql
printf '\\set c random(1, 100000)\nBEGIN;\nSELECT * FROM customer WHERE id = :c;\nCOMMIT;\n\\sleep 50 ms\nBEGIN;\nSELECT count(*) FROM orders WHERE customer_id = :c;\nCOMMIT;\n' > $G/dis.sql
P=$((PGPORT + 2))
PGPORT=$P pgbench -n -c 64 -j 2 -T 4 -f $G/ic.sql 2>&1 | ozet "çağrı transaction İÇİNDE"
PGPORT=$P pgbench -n -c 64 -j 2 -T 4 -f $G/dis.sql 2>&1 | ozet "çağrı transaction DIŞINDA"

echo "== 4. 200 istemci: doğrudan ve PgBouncer (10 sunucu bağlantısı)"
pgbench -n -c 200 -j 2 -T 4 -f $G/oku.sql 2>&1 | ozet "doğrudan, 200 bağlantı"
PGPORT=$P pgbench -n -c 200 -j 2 -T 4 -f $G/oku.sql 2>&1 | ozet "PgBouncer, 10 bağlantı"

echo "== 5. Transaction modunda session ayarı başkasına sızar"
B="psql -X -q -At -h 127.0.0.1 -p $P -d tekli"
$B -c "SET app.tenant_id = '1'" 
echo "başka istemcinin gördüğü tenant (SET):       '$($B -c "SELECT current_setting('app.tenant_id', true)")'"
$B -c "RESET app.tenant_id"
$B -c "BEGIN; SELECT set_config('app.tenant_id', '1', true); COMMIT" >/dev/null
echo "başka istemcinin gördüğü tenant (SET LOCAL): '$($B -c "SELECT current_setting('app.tenant_id', true)")'"
kill "$(cat $G/b.pid)"
