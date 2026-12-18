#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
echo "== 1. Kilit kuyruğu: 1 ms'lik ALTER bütün okumayı nasıl durdurur?"
PGAPPNAME=rapor psql -X -q -c "BEGIN" -c "SELECT count(*) FROM orders" -c "SELECT pg_sleep(4)" -c "COMMIT" >/dev/null & sleep 1
PGAPPNAME=migration psql -X -q -c "ALTER TABLE orders ADD COLUMN kanal text" & sleep 0.5
PGAPPNAME=api psql -X -q -c "SELECT total FROM orders WHERE id = 1" >/dev/null & sleep 0.5
q -c "SELECT a.application_name AS bekleyen, array_agg(b.application_name) AS bekleten, (now() - a.query_start)::interval(1) AS sure FROM pg_stat_activity a, LATERAL unnest(pg_blocking_pids(a.pid)) p JOIN pg_stat_activity b ON b.pid = p GROUP BY a.pid, 1, a.query_start ORDER BY a.query_start"
wait
echo "-- lock_timeout ile: migration vazgeçer, API beklemez"
PGAPPNAME=rapor psql -X -q -c "BEGIN" -c "SELECT count(*) FROM orders" -c "SELECT pg_sleep(3)" -c "COMMIT" >/dev/null & sleep 1
echo "BEKLENEN hata: lock timeout (migration tekrar denenmeli)"
psql -X -q -c "SET lock_timeout = '300ms'" -c "ALTER TABLE orders ADD COLUMN kanal2 text"
q -c "\timing on" -c "SELECT total FROM orders WHERE id = 1"
wait

echo "== 2. Hangi ALTER tabloyu baştan yazar? (1M satır)"
q <<'S'
CREATE TABLE m AS SELECT * FROM orders;
CREATE FUNCTION dene(ad text, komut text, OUT islem text, OUT ms numeric, OUT tablo_yeniden_yazildi bool) LANGUAGE plpgsql AS $$
DECLARE f oid := pg_relation_filenode('m'); t timestamptz := clock_timestamp();
BEGIN EXECUTE komut; islem := ad; ms := round(extract(epoch FROM clock_timestamp() - t) * 1000, 1); tablo_yeniden_yazildi := f <> pg_relation_filenode('m'); END $$;
SELECT * FROM dene('ADD COLUMN ... DEFAULT sabit',       'ALTER TABLE m ADD COLUMN a int NOT NULL DEFAULT 5');
SELECT * FROM dene('ADD COLUMN ... DEFAULT random()',    'ALTER TABLE m ADD COLUMN b float DEFAULT random()');
ALTER TABLE m ADD COLUMN c varchar(50);
SELECT * FROM dene('varchar(50) → varchar(100)',         'ALTER TABLE m ALTER c TYPE varchar(100)');
SELECT * FROM dene('int → bigint',                       'ALTER TABLE m ALTER a TYPE bigint');
SELECT * FROM dene('SET NOT NULL (tarama, kilitli)',     'ALTER TABLE m ALTER status SET NOT NULL');
SELECT * FROM dene('CHECK NOT VALID',                    'ALTER TABLE m ADD CONSTRAINT m_tot CHECK (total IS NOT NULL) NOT VALID');
SELECT * FROM dene('VALIDATE (yazmayı durdurmaz)',       'ALTER TABLE m VALIDATE CONSTRAINT m_tot');
SELECT * FROM dene('SET NOT NULL (CHECK varken)',        'ALTER TABLE m ALTER total SET NOT NULL');
SELECT * FROM dene('FK NOT VALID',                       'ALTER TABLE m ADD CONSTRAINT m_fk FOREIGN KEY (customer_id) REFERENCES customer NOT VALID');
SELECT * FROM dene('FK VALIDATE',                        'ALTER TABLE m VALIDATE CONSTRAINT m_fk');
SELECT * FROM dene('DROP COLUMN',                        'ALTER TABLE m DROP COLUMN b');
S

echo "== 3. int → bigint kesintisiz: genişlet, doldur, geçiş yap, daralt (yazma trafiği sürerken)"
q <<'S'
CREATE TABLE sayim (id int PRIMARY KEY, v int);
INSERT INTO sayim SELECT g, g FROM generate_series(1, 300000) g;
CREATE SEQUENCE sayim_seq START 300001;
ALTER TABLE sayim ALTER id SET DEFAULT nextval('sayim_seq');
S
echo 'INSERT INTO sayim (v) VALUES (1);' > $G/w.sql
pgbench -n -c 4 -j 2 -T 12 -R 800 -l --log-prefix=$G/log -f $G/w.sql > $G/pb.txt 2>&1 & sleep 1
q <<'S'
SET lock_timeout = '2s';
-- 1 genişlet
ALTER TABLE sayim ADD COLUMN id_yeni bigint;
CREATE FUNCTION sayim_kopya() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.id_yeni := NEW.id; RETURN NEW; END $$;
CREATE TRIGGER sayim_kopya BEFORE INSERT OR UPDATE ON sayim FOR EACH ROW EXECUTE FUNCTION sayim_kopya();
-- 2 doldur, partiler hâlinde. Üst sınır TRIGGER'DAN SONRAKİ max(id): trigger'dan önce giren satırlar da doldurulmalı
CREATE PROCEDURE doldur(son int, boy int) LANGUAGE plpgsql AS $$ BEGIN
  FOR b IN 1..son BY boy LOOP UPDATE sayim SET id_yeni = id WHERE id BETWEEN b AND b + boy - 1 AND id_yeni IS NULL; COMMIT; END LOOP; END $$;
SELECT max(id) AS son FROM sayim \gset
CALL doldur(:son, 10000);
-- 3 hazırlık, hepsi yazmaya açık
ALTER TABLE sayim ADD CONSTRAINT yeni_dolu CHECK (id_yeni IS NOT NULL) NOT VALID;
ALTER TABLE sayim VALIDATE CONSTRAINT yeni_dolu;
CREATE UNIQUE INDEX CONCURRENTLY sayim_yeni_pk ON sayim (id_yeni);
-- 4 geçiş: tek kısa transaction
BEGIN;
ALTER TABLE sayim DROP CONSTRAINT sayim_pkey;
DROP TRIGGER sayim_kopya ON sayim;
ALTER TABLE sayim ALTER id DROP DEFAULT, ALTER id DROP NOT NULL;
ALTER TABLE sayim RENAME id TO id_eski;
ALTER TABLE sayim RENAME id_yeni TO id;
ALTER TABLE sayim ALTER id SET DEFAULT nextval('sayim_seq'), ADD CONSTRAINT sayim_pkey PRIMARY KEY USING INDEX sayim_yeni_pk;
COMMIT;
S
wait
q -c "SELECT pg_typeof(id) AS yeni_tip, count(*) AS satir, count(*) - count(DISTINCT id) AS tekrar, count(*) FILTER (WHERE id IS NULL) AS bos FROM sayim GROUP BY 1"
grep -E "failed|actually processed" $G/pb.txt
sort -n -k3 $G/log* | awk '{a[NR]=$3} END{printf "yazma gecikmesi: p50=%.1f ms  p99=%.1f ms  en uzun=%.1f ms\n", a[int(NR*.5)]/1000, a[int(NR*.99)]/1000, a[NR]/1000}'
q -c "DROP TABLE m, sayim" -c "DROP FUNCTION dene, sayim_kopya" -c "DROP PROCEDURE doldur" -c "ALTER TABLE orders DROP COLUMN kanal"
