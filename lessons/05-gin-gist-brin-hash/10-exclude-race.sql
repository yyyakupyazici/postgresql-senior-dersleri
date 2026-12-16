-- Ders 05 - EXCLUDE eşzamanlılık denemesi. Kurulum bir kez:
--   psql ... -c "CREATE TABLE ders05.b2 (room_id int NOT NULL, during tstzrange NOT NULL, EXCLUDE USING gist (room_id WITH =, during WITH &&))"
-- Sonra aynı anda 16 oturum (hatalar beklenir):
--   for i in $(seq 16); do psql ... -q -f 10-exclude-race.sql 2>>race.log & done; wait
--   grep -oE 'ERROR: .*' race.log | sort | uniq -c
SELECT format('INSERT INTO ders05.b2 VALUES (%s, tstzrange(timestamptz ''2026-01-01'' + %s * interval ''1 hour'', timestamptz ''2026-01-01'' + %s * interval ''1 hour''))',
              g % 20, h, h + 3)
FROM (SELECT g, (g / 20) * 3 AS h FROM generate_series(0, 9999) g) s \gexec
