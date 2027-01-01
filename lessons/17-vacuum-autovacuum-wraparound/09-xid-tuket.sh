#!/usr/bin/env bash
# Ders 17 — Bölüm 7b: autovacuum_enabled=false olsa bile wraparound koruması devreye girer.
# Tabloya düşük bir autovacuum_freeze_max_age (100.000, izin verilen minimum) veriyoruz ve pgbench ile XID tüketiyoruz.
# Kullanım: PSQL_CONN="-h localhost -U postgres" ./09-xid-tuket.sh
set -euo pipefail
CONN=${PSQL_CONN:-"-h localhost -U postgres"}
DB=${DB:-dersler}
TMP=$(mktemp -d)

psql $CONN -d $DB -q <<'SQL'
SET search_path = ders17;
DROP TABLE IF EXISTS wrap_demo;
CREATE TABLE wrap_demo (id int PRIMARY KEY, v text)
  WITH (autovacuum_enabled = false, autovacuum_freeze_max_age = 100000);
INSERT INTO wrap_demo SELECT g, md5(g::text) FROM generate_series(1, 100000) g;
SQL
psql $CONN -d $DB -c "SELECT age(relfrozenxid) AS yas, reloptions FROM pg_class WHERE oid = 'ders17.wrap_demo'::regclass"

# Her transaction bir XID harcar (txid_current() XID atanmasını zorlar)
echo 'SELECT txid_current();' > $TMP/xid.sql
echo "== ~150.000 XID tüketiliyor"
pgbench $CONN -n -c 8 -j 4 -t 19000 -f $TMP/xid.sql $DB 2>/dev/null | grep -E "^tps|actually processed"

psql $CONN -d $DB -c "SELECT age(relfrozenxid) AS yas FROM pg_class WHERE oid = 'ders17.wrap_demo'::regclass"
STAT="SELECT s.relname, s.last_autovacuum, s.autovacuum_count, age(c.relfrozenxid) AS yas
  FROM pg_stat_user_tables s JOIN pg_class c ON c.oid = s.relid WHERE s.relname = 'wrap_demo'"
wait_av() {  # autovacuum_count $1'i geçene kadar bekle
  for i in $(seq 1 60); do
    n=$(psql $CONN -d $DB -Atc "SELECT autovacuum_count FROM pg_stat_user_tables WHERE relid = 'ders17.wrap_demo'::regclass")
    [ "$n" -gt "$1" ] && return 0
    sleep 1
  done
}
echo "== autovacuum'un gelmesini bekliyoruz (naptime)"
wait_av 0; psql $CONN -d $DB -c "$STAT"
echo "== 12 sn sonra: yaş düşmedi, worker her turda tekrar geliyor"
sleep 12; psql $CONN -d $DB -c "$STAT"

# Neden? (1) Tuple'lar vacuum_freeze_min_age'den (50M) genç, freeze edilmiyor.
#        (2) Tablo yaşı vacuum_freeze_table_age'den (150M) küçük, VACUUM aggressive değil: all-visible page'leri atlıyor.
# Sonuç: relfrozenxid ilerlemiyor, worker her naptime'da tekrar geliyor. Tabloya iki ayarı da verelim:
psql $CONN -d $DB -c "ALTER TABLE ders17.wrap_demo SET (autovacuum_freeze_min_age = 0, autovacuum_freeze_table_age = 0)"
n=$(psql $CONN -d $DB -Atc "SELECT autovacuum_count FROM pg_stat_user_tables WHERE relid = 'ders17.wrap_demo'::regclass")
wait_av "$n"; sleep 1; psql $CONN -d $DB -c "$STAT"
psql $CONN -d $DB -c "SELECT * FROM pg_visibility_map_summary('ders17.wrap_demo')"
# Temizlik: tablo her turda tekrar vacuum edilmesin
psql $CONN -d $DB -qc "DROP TABLE ders17.wrap_demo"
rm -rf $TMP
