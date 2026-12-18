#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
tps() { grep -E "^tps|failed|latency average" | sed 's/ (without.*//' | paste -sd'|' ; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT

echo "== 1. Stok düşme: 16 istemci x 100 satış, stok 1000 (talep 1600)"
q -c "CREATE TABLE stok (id int PRIMARY KEY, adet int NOT NULL); CREATE TABLE satis (id bigint GENERATED ALWAYS AS IDENTITY, yontem text)"
hazir() { q -c "TRUNCATE satis" -c "DELETE FROM stok" -c "INSERT INTO stok VALUES (1, 1000)"; }
rapor() { q -c "SELECT '$1' AS yontem, (SELECT adet FROM stok) AS kalan_stok, (SELECT count(*) FROM satis) AS satilan, (SELECT count(*) FROM satis) + (SELECT adet FROM stok) = 1000 AS tutarli"; }
cat > $G/naif.sql <<'S'
BEGIN;
SELECT adet FROM stok WHERE id = 1 \gset
\if :adet > 0
UPDATE stok SET adet = :adet - 1 WHERE id = 1;
INSERT INTO satis (yontem) VALUES ('x');
\endif
COMMIT;
S
sed 's/WHERE id = 1 \\gset/WHERE id = 1 FOR UPDATE \\gset/' $G/naif.sql > $G/forupdate.sql
sed 's/^BEGIN;/BEGIN ISOLATION LEVEL SERIALIZABLE;/' $G/naif.sql > $G/serial.sql
cat > $G/atomik.sql <<'S'
WITH d AS (UPDATE stok SET adet = adet - 1 WHERE id = 1 AND adet > 0 RETURNING 1) INSERT INTO satis (yontem) SELECT 'x' FROM d;
S
for y in naif forupdate serial atomik; do
  hazir; ek=""; [ $y = serial ] && ek="--max-tries=1000"
  # \if için :adet > 0 ifadesini pgbench hesaplasın
  sed -i 's/^\\if :adet > 0/\\if :adet > 0/' $G/$y.sql
  pgbench -n -c 16 -j 2 -t 100 $ek -f $G/$y.sql 2>&1 | tps
  rapor $y
done

echo "== 2. Write skew: nöbette en az 1 kişi kalmalı, ikisi aynı anda çıkıyor"
for iso in "REPEATABLE READ" "SERIALIZABLE"; do
  q -c "DROP TABLE IF EXISTS nobet" -c "CREATE TABLE nobet (kim text PRIMARY KEY, aktif bool)" -c "INSERT INTO nobet VALUES ('ali', true), ('veli', true)"
  [ "$iso" = SERIALIZABLE ] && echo "BEKLENEN hata: could not serialize (biri geri çevrilmeli)"
  for k in ali veli; do
    q -c "BEGIN ISOLATION LEVEL $iso" -c "SELECT count(*) FROM nobet WHERE aktif" -c "SELECT pg_sleep(0.7)" \
      -c "UPDATE nobet SET aktif = false WHERE kim = '$k' AND (SELECT count(*) FROM nobet WHERE aktif) > 1" -c "COMMIT" 2>&1 | grep -E "ERROR" &
  done; wait
  q -c "SELECT '$iso' AS izolasyon, count(*) AS nobette_kalan FROM nobet WHERE aktif"
done

echo "== 3. İş kuyruğu: 8 worker, iş başına 2 ms"
q -c "CREATE TABLE is_kuyrugu (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, durum text NOT NULL DEFAULT 'READY')" \
  -c "CREATE INDEX is_hazir ON is_kuyrugu (id) WHERE durum = 'READY'"
for k in "FOR UPDATE" "FOR UPDATE SKIP LOCKED"; do
  q -c "TRUNCATE is_kuyrugu" -c "INSERT INTO is_kuyrugu (durum) SELECT 'READY' FROM generate_series(1, 50000)" -c "VACUUM ANALYZE is_kuyrugu"
  cat > $G/is.sql <<S
BEGIN;
SELECT coalesce((SELECT id FROM is_kuyrugu WHERE durum = 'READY' ORDER BY id LIMIT 1 $k), 0) AS iid \gset
SELECT pg_sleep(0.002);
UPDATE is_kuyrugu SET durum = 'DONE' WHERE id = :iid;
COMMIT;
S
  echo "-- $k"; pgbench -n -c 8 -j 2 -T 5 -f $G/is.sql 2>&1 | tps
done

echo "== 4. Sıcak satır: tek sayaç, 16 parçalı sayaç, sadece ekleme (16 istemci)"
q -c "CREATE TABLE sayac (k int, parca int, n bigint NOT NULL DEFAULT 0, PRIMARY KEY (k, parca)) WITH (fillfactor = 50)" \
  -c "INSERT INTO sayac SELECT 1, g FROM generate_series(0, 15) g" -c "CREATE TABLE sayac_olay (k int, n int)"
echo 'BEGIN; UPDATE sayac SET n = n + 1 WHERE k = 1 AND parca = 0; SELECT pg_sleep(0.001); COMMIT;' | sed 's/; /;\n/g' > $G/tek.sql
printf '\\set p random(0, 15)\nBEGIN;\nUPDATE sayac SET n = n + 1 WHERE k = 1 AND parca = :p;\nSELECT pg_sleep(0.001);\nCOMMIT;\n' > $G/parca.sql
printf 'BEGIN;\nINSERT INTO sayac_olay VALUES (1, 1);\nSELECT pg_sleep(0.001);\nCOMMIT;\n' > $G/ekle.sql
for y in tek parca ekle; do echo "-- $y"; pgbench -n -c 16 -j 2 -T 5 -f $G/$y.sql 2>&1 | tps; done

echo "== 5. Deadlock: iki hesabı rastgele sırada ve küçük id önce kilitlemek"
q -c "CREATE TABLE hesap (id int PRIMARY KEY, bakiye int NOT NULL)" -c "INSERT INTO hesap SELECT g, 1000 FROM generate_series(1, 10) g" -c "ALTER DATABASE platform SET deadlock_timeout = '100ms'"
govde='BEGIN;\nUPDATE hesap SET bakiye = bakiye - 1 WHERE id = :x;\nUPDATE hesap SET bakiye = bakiye + 1 WHERE id = :y;\nCOMMIT;\n'
printf '\\set x random(1, 10)\n\\set y random(1, 10)\n'"$govde" > $G/rastgele.sql
printf '\\set a random(1, 10)\n\\set b random(1, 10)\n\\set x least(:a, :b)\n\\set y greatest(:a, :b)\n'"$govde" > $G/sirali.sql
for y in rastgele sirali; do
  once=$(psql -XAtc "SELECT deadlocks FROM pg_stat_database WHERE datname = 'platform'")
  echo "-- $y"; pgbench -n -c 16 -j 2 -T 5 --max-tries=10 -f $G/$y.sql 2>&1 | tps; sleep 1
  echo "deadlock: $(( $(psql -XAtc "SELECT deadlocks FROM pg_stat_database WHERE datname = 'platform'") - once ))"
done
q -c "ALTER DATABASE platform RESET deadlock_timeout" -c "DROP TABLE stok, satis, nobet, is_kuyrugu, sayac, sayac_olay, hesap"
