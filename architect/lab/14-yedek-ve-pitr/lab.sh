#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
sn() { echo $(( ($(date +%s%N) - $1) / 1000000 )); }
mkdir -p "$LABDIR/arsiv"
q -c "ALTER SYSTEM SET archive_command = 'test ! -f $LABDIR/arsiv/%f && cp %p $LABDIR/arsiv/%f'" -c "SELECT pg_reload_conf()" >/dev/null; sleep 1
echo "== 1. Temel yedek + doğrulama"
t=$(date +%s%N); pg_basebackup -D "$LABDIR/yedek" -X stream -c fast; echo "pg_basebackup: $(sn $t) ms, $(du -sm "$LABDIR/yedek" | cut -f1) MB"
pg_verifybackup "$LABDIR/yedek"
t=$(date +%s%N); pg_dump -Fc -Z1 -f "$G/d.dump" platform; echo "pg_dump: $(sn $t) ms, $(du -m $G/d.dump | cut -f1) MB"
echo "== 2. Felaket: WHERE unutuldu"
q -c "CREATE TABLE siparis_not (id int PRIMARY KEY, n text)" -c "INSERT INTO siparis_not SELECT g, 'iyi veri' FROM generate_series(1, 1000) g"
sleep 1; HEDEF=$(psql -XAtq -c "SELECT clock_timestamp()"); sleep 1
q -c "UPDATE siparis_not SET n = 'bozuk'" -c "SELECT n, count(*) FROM siparis_not GROUP BY 1"
q -c "SELECT pg_switch_wal()" >/dev/null; sleep 2
q -c "SELECT archived_count, failed_count, last_archived_wal FROM pg_stat_archiver"
echo "== 3. Yan tarafta PITR: hedef = felaketten 1 sn önce"
t=$(date +%s%N); cp -r "$LABDIR/yedek" "$LABDIR/geri"; chmod 700 "$LABDIR/geri"
cat >> "$LABDIR/geri/postgresql.auto.conf" <<S
port = $((PGPORT + 1))
archive_mode = off
restore_command = 'cp $LABDIR/arsiv/%f %p'
recovery_target_time = '$HEDEF'
recovery_target_action = 'promote'
S
touch "$LABDIR/geri/recovery.signal"
pg_ctl -D "$LABDIR/geri" -l "$LABDIR/geri.log" -w start >/dev/null
until [ "$(psql -XAtq -p $((PGPORT + 1)) -c 'SELECT pg_is_in_recovery()' 2>/dev/null)" = f ]; do sleep 0.2; done
echo "geri dönüş (RTO): $(sn $t) ms"
grep -E "recovery stopping|last completed" "$LABDIR/geri.log" | sed 's/^.*LOG: */LOG: /'
psql -X -q -P footer=off -p $((PGPORT + 1)) -c "SELECT n, count(*) FROM siparis_not GROUP BY 1"
echo "== 4. Sadece bozulan tabloyu canlıya taşı"
pg_dump -p $((PGPORT + 1)) -t app.siparis_not --data-only platform > $G/t.sql
psql -X -q -1 -c "ALTER TABLE siparis_not RENAME TO siparis_not_bozuk" -c "CREATE TABLE app.siparis_not (LIKE siparis_not_bozuk INCLUDING ALL)" -f $G/t.sql >/dev/null
q -c "SELECT n, count(*) FROM app.siparis_not GROUP BY 1"
pg_ctl -D "$LABDIR/geri" -m immediate stop >/dev/null
q -c "DROP TABLE siparis_not, siparis_not_bozuk" -c "ALTER SYSTEM RESET archive_command" -c "SELECT pg_reload_conf()" >/dev/null
