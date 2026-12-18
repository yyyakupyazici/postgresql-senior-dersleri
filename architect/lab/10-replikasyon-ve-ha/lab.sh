#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
R=$((PGPORT + 1)); r() { psql -X -q -P footer=off -p $R "$@"; }
tps() { awk -v ad="$1" '/latency average/{l=$4} /^tps/{t=$3} END{printf "%-34s tps=%7.0f   ortalama=%6.2f ms\n", ad, t, l}'; }
echo "== 1. Streaming replica kurulumu"
q -c "ALTER SYSTEM SET wal_keep_size = '1GB'" -c "SELECT pg_reload_conf()" >/dev/null   # pg_rewind eski WAL'a ihtiyaç duyar
q -c "SELECT slot_name FROM pg_create_physical_replication_slot('replika1')"
time pg_basebackup -D "$LABDIR/replika" -R -S replika1 -X stream -c fast -d "host=127.0.0.1 port=$PGPORT user=postgres application_name=replika1"
echo "port = $R" >> "$LABDIR/replika/postgresql.conf"; echo "hot_standby_feedback = off" >> "$LABDIR/replika/postgresql.conf"; echo "max_standby_streaming_delay = 1s" >> "$LABDIR/replika/postgresql.conf"
pg_ctl -D "$LABDIR/replika" -l "$LABDIR/replika.log" -w start >/dev/null
q -c "SELECT application_name, state, sync_state, pg_wal_lsn_diff(sent_lsn, replay_lsn) AS geride_byte FROM pg_stat_replication"

echo "== 2. Kendi yazdığını okuyamamak (read-your-writes)"
q -c "CREATE TABLE ryw (id int PRIMARY KEY)"; sleep 0.5
r -c "SELECT pg_wal_replay_pause()" >/dev/null     # gecikmiş replikayı taklit et
LSN=$(psql -XAtq -c "INSERT INTO ryw VALUES (1)" -c "SELECT pg_current_wal_insert_lsn()")
echo "replikada satır sayısı: $(r -At -c 'SELECT count(*) FROM ryw')"
echo "LSN kontrolü (replika yeterince ileride mi): $(r -At -c "SELECT pg_last_wal_replay_lsn() >= '$LSN'")"
r -c "SELECT pg_wal_replay_resume()" >/dev/null; sleep 0.5
echo "yetişince: $(r -At -c "SELECT pg_last_wal_replay_lsn() >= '$LSN'"), satır: $(r -At -c 'SELECT count(*) FROM ryw')"

echo "== 3. synchronous_commit seviyeleri (8 istemci, tek satır INSERT)"
q -c "CREATE TABLE sc (id bigint GENERATED ALWAYS AS IDENTITY, v int)" -c "ALTER SYSTEM SET synchronous_standby_names = 'replika1'" -c "SELECT pg_reload_conf()" >/dev/null; sleep 1
for s in off local remote_write on remote_apply; do
  echo "INSERT INTO sc (v) VALUES (1);" > $G/w.sql
  PGOPTIONS="-c synchronous_commit=$s" pgbench -n -c 8 -j 2 -T 4 -f $G/w.sql 2>&1 | tps "$s"
done
echo "-- Senkron replika düşerse yazma DURUR (2 sn bekleyip iptal ediyoruz)"
pg_ctl -D "$LABDIR/replika" -m fast stop >/dev/null
echo "BEKLENEN uyarı/hata: canceling wait for synchronous replication"
timeout -s INT 2 psql -X -q -c "INSERT INTO sc (v) VALUES (2)"
q -c "ALTER SYSTEM RESET synchronous_standby_names" -c "SELECT pg_reload_conf()" >/dev/null
pg_ctl -D "$LABDIR/replika" -l "$LABDIR/replika.log" -w start >/dev/null; sleep 1

echo "== 4. Replikadaki uzun sorgu vacuum ile çakışır"
q -c "CREATE TABLE cak AS SELECT g id FROM generate_series(1, 100000) g"; sleep 0.5
( echo "BEKLENEN hata: conflict with recovery"; r -c "BEGIN ISOLATION LEVEL REPEATABLE READ" -c "SELECT count(*) FROM cak" -c "SELECT pg_sleep(4)" -c "SELECT count(*) FROM cak" 2>&1 ) & sleep 0.7
q -c "DELETE FROM cak WHERE id % 2 = 0" -c "VACUUM cak"; wait

echo "== 5. Failover: asenkron replikada veri kaybı (RPO) ve geçiş süresi (RTO)"
q -c "CREATE TABLE odeme (id int PRIMARY KEY)" -c "INSERT INTO odeme SELECT generate_series(1, 100)"; sleep 1
pg_ctl -D "$LABDIR/replika" -m fast stop >/dev/null                       # replika ağdan koptu
q -c "INSERT INTO odeme SELECT generate_series(101, 150)"                 # müşteriye 'başarılı' denildi
KOPYA="$LABDIR/eski"; pg_ctl -D "$LABDIR/ana" -m immediate stop >/dev/null   # ana sunucu çöktü
pg_ctl -D "$LABDIR/replika" -l "$LABDIR/replika.log" -w start >/dev/null
t0=$(date +%s%N); pg_ctl -D "$LABDIR/replika" -w promote >/dev/null; t1=$(date +%s%N)
echo "promote: $(( (t1 - t0) / 1000000 )) ms"
r -c "SELECT count(*) AS yeni_anadaki_odeme, 150 - count(*) AS kaybolan FROM odeme"
r -c "INSERT INTO odeme VALUES (1000)" -c "CHECKPOINT" && echo "yeni ana yazmaya açık, timeline: $(r -At -c 'SELECT timeline_id FROM pg_control_checkpoint()')"
echo "-- Eski ana artık ayrı bir tarih yaşıyor; pg_rewind ile yeni ananın replikası yapılır (kontrol aşaması)"
pg_ctl -D "$LABDIR/ana" -l "$LABDIR/ana.log" -w start >/dev/null; pg_ctl -D "$LABDIR/ana" -m fast stop >/dev/null
pg_rewind --dry-run --target-pgdata="$LABDIR/ana" --source-server="host=127.0.0.1 port=$R user=postgres dbname=postgres" 2>&1 | tail -3
# Laboratuvarı eski hâline getir
pg_ctl -D "$LABDIR/replika" -m immediate stop >/dev/null; rm -rf -- "${LABDIR:?}/replika"
pg_ctl -D "$LABDIR/ana" -l "$LABDIR/ana.log" -w start >/dev/null
q -c "SELECT pg_drop_replication_slot('replika1')" >/dev/null; q -c "DROP TABLE ryw, sc, cak, odeme" -c "ALTER SYSTEM RESET wal_keep_size"
