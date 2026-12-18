#!/usr/bin/env bash
# Geçici primary + replica kaldırır, testleri çalıştırır, hepsini siler.
#   ./test.sh            → Maven ile (mvn gerekir)
#   JARS=/usr/share/java ./test.sh → Maven'sız: javac + JUnit console (Debian: libpostgresql-jdbc-java junit5)
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] && { echo "root ile çalışmaz"; exit 1; }
PGBIN=${PGBIN:-$(ls -d /usr/lib/postgresql/*/bin /opt/homebrew/opt/postgresql@*/bin 2>/dev/null | sort -V | tail -1 || true)}
export PATH="$PGBIN:$PATH" LC_ALL=C.UTF-8
D=$(mktemp -d "${TMPDIR:-/tmp}/pgkod.XXXXXX"); P=${PGPORT:-6532}; R=$((P + 1))
temizle() { pg_ctl -D "$D/r" -m immediate stop >/dev/null 2>&1 || true; pg_ctl -D "$D/p" -m immediate stop >/dev/null 2>&1 || true; rm -rf -- "${D:?}"; }
trap temizle EXIT
initdb -D "$D/p" -U postgres --auth=trust >/dev/null
printf "port=%s\nlisten_addresses='127.0.0.1'\nunix_socket_directories='%s'\n" "$P" "$D" >> "$D/p/postgresql.conf"
pg_ctl -D "$D/p" -l "$D/p.log" -w start >/dev/null
pg_basebackup -h 127.0.0.1 -p "$P" -U postgres -D "$D/r" -R -X stream -c fast
echo "port=$R" >> "$D/r/postgresql.conf"
pg_ctl -D "$D/r" -l "$D/r.log" -w start >/dev/null
export PRIMARY_URL="jdbc:postgresql://127.0.0.1:$P/postgres" REPLICA_URL="jdbc:postgresql://127.0.0.1:$R/postgres"
if [ -n "${JARS:-}" ]; then
  CP="$JARS/postgresql.jar:$(ls "$JARS"/junit-jupiter*.jar "$JARS"/junit-platform-*.jar "$JARS"/opentest4j*.jar "$JARS"/apiguardian*.jar "$JARS"/picocli.jar "$JARS"/univocity*.jar 2>/dev/null | grep -v standalone | paste -sd: || true)"
  javac -encoding UTF-8 -Xlint:all,-processing,-classfile,-path -d "$D/sinif" -cp "$CP" $(find src -name '*.java')
  java -cp "$D/sinif:$CP" org.junit.platform.console.ConsoleLauncher --scan-classpath "$D/sinif" --disable-banner --details=tree
else
  mvn -q verify
fi
