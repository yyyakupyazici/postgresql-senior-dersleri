#!/usr/bin/env bash
# Laboratuvarları kendi geçici PostgreSQL'inde çalıştırır; mevcut veritabanlarına dokunmaz.
#   ./calistir.sh            → hepsi
#   ./calistir.sh 02 05      → sadece bu modüller
# Gereken: PostgreSQL 16+ binary'leri (initdb, pg_ctl, pgbench); 07 için ayrıca pgbouncer. root ile çalışmaz.
set -uo pipefail
KOK=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] && { echo "initdb root ile çalışmaz: postgres kullanıcısıyla ya da Docker ile çalıştır (README)"; exit 1; }
if [ -z "${PGBIN:-}" ]; then
  PGBIN=$(ls -d /usr/lib/postgresql/*/bin /opt/homebrew/opt/postgresql@*/bin 2>/dev/null | sort -V | tail -1)
  [ -n "$PGBIN" ] || PGBIN=$(dirname "$(command -v initdb)")
fi
export PGBIN KOK PATH="$PGBIN:$PATH" LC_ALL=C.UTF-8
export LABDIR=$(mktemp -d "${TMPDIR:-/tmp}/pgarch.XXXXXX")
export PGHOST=127.0.0.1 PGPORT=${PGPORT:-6432} PGUSER=postgres PGDATABASE=platform PSQLRC=/dev/null PGTZ=Europe/Istanbul
export CIKTI=${CIKTI:-$KOK/ciktilar}; mkdir -p "$CIKTI"

temizle() {
  for d in "$LABDIR"/*/; do [ -f "$d/postmaster.pid" ] && pg_ctl -D "$d" -m immediate stop >/dev/null 2>&1; done
  [ -n "${SAKLA:-}" ] && echo "Veri dizini saklandı: $LABDIR" || rm -rf -- "${LABDIR:?}"
}
trap temizle EXIT

initdb -D "$LABDIR/ana" -U postgres --auth=trust --locale=C.UTF-8 --data-checksums >/dev/null
cat >> "$LABDIR/ana/postgresql.conf" <<CONF
port = $PGPORT
listen_addresses = '127.0.0.1'
unix_socket_directories = '$LABDIR'
shared_buffers = 256MB
effective_cache_size = 2GB
maintenance_work_mem = 256MB
max_wal_size = 2GB
max_connections = 250
wal_level = logical
max_wal_senders = 10
max_replication_slots = 10
shared_preload_libraries = 'pg_stat_statements'
track_io_timing = on
random_page_cost = 1.1
timezone = 'Europe/Istanbul'
archive_mode = on
archive_command = 'true'
CONF
pg_ctl -D "$LABDIR/ana" -l "$LABDIR/ana.log" -w start >/dev/null || { cat "$LABDIR/ana.log"; exit 1; }
createdb -h 127.0.0.1 -p "$PGPORT" -U postgres platform
echo "$(postgres --version), $(nproc 2>/dev/null || sysctl -n hw.ncpu) çekirdek"
psql -q -v ON_ERROR_STOP=1 -f "$KOK/ortak/00-arac.sql" -f "$KOK/ortak/01-platform.sql" || exit 1

[ $# -gt 0 ] || set -- $(ls "$KOK/lab" | cut -c1-2)
HATA=0
for no in "$@"; do
  for dizin in "$KOK"/lab/"$no"-*/; do
    ad=$(basename "$dizin"); bas=$(date +%s); echo "── $ad"
    ( cd "$dizin"
      for f in lab*.sql lab*.sh; do
        [ -e "$f" ] || continue
        case $f in *.sql) psql -X -q -f "$f";; *.sh) bash "$f";; esac
      done ) > "$CIKTI/$ad.txt" 2>&1
    # Bilerek üretilen hatalar "BEKLENEN" satırından sonra gelir; diğer ERROR'lar gerçek sorundur.
    if awk '/BEKLENEN/{n=NR} /ERROR:/ && !(n && NR-n<=8){print; k=1} END{exit !k}' "$CIKTI/$ad.txt"; then HATA=1; echo "   ^ beklenmeyen hata"; fi
    echo "   $(( $(date +%s) - bas )) sn → $CIKTI/$ad.txt"
  done
done
exit $HATA
