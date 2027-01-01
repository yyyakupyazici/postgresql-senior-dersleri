-- Ders 17 — Alıştırma: "sessions tablosu şişiyor, autovacuum yetişmiyor"
-- 1) Bu dosyayı çalıştır (kurulum + yük).
-- 2) İKİNCİ bir terminalde unutulmuş admin oturumunu başlat ve AÇIK BIRAK:
--      psql -h localhost -U postgres -d dersler
--      dersler=# SET application_name = 'admin_ide';
--      dersler=# BEGIN ISOLATION LEVEL REPEATABLE READ;
--      dersler=*# SELECT count(*) FROM ders17.sessions;
-- 3) Sonra "yük" bloğunu (aşağıda) çalıştır ve görevleri çöz. Çözüm: 12-alistirma-cozum.sql
SET search_path = ders17, public;
DROP TABLE IF EXISTS sessions;
CREATE TABLE sessions (
    id         bigint PRIMARY KEY,
    user_id    int         NOT NULL,
    token      text        NOT NULL,
    created_at timestamptz NOT NULL,
    last_seen  timestamptz NOT NULL,
    hits       int         NOT NULL DEFAULT 0
);
INSERT INTO sessions
SELECT g, (random() * 100000)::int, md5(g::text), now() - random() * interval '60 days', now(), 0
FROM generate_series(1, 300000) g;
CREATE INDEX sessions_user_idx      ON sessions (user_id);
CREATE INDEX sessions_last_seen_idx ON sessions (last_seen);   -- "belki lazım olur" diye eklenmiş
VACUUM ANALYZE sessions;

-- ===== YÜK (2. adımdan SONRA çalıştır) =====
-- Her istek last_seen ve hits güncelliyor (3 tur × 100.000 satır)
UPDATE ders17.sessions SET last_seen = now(), hits = hits + 1 WHERE id % 3 = 0;
UPDATE ders17.sessions SET last_seen = now(), hits = hits + 1 WHERE id % 3 = 1;
UPDATE ders17.sessions SET last_seen = now(), hits = hits + 1 WHERE id % 3 = 2;

-- GÖREVLER
-- G1. VACUUM (VERBOSE) sessions çalıştır. Neden hiç dead tuple temizlenmiyor? Suçluyu tek sorguyla bul ve sonlandır.
-- G2. public.autovacuum_durumu view'ı ile sessions'ın eşiğini gör. Tablo 30M satıra çıkacak: autovacuum'u
--     "dead tuple sayısı 1000 + %2" olunca tetiklenecek şekilde ayarla.
-- G3. Bu UPDATE'ler neden hiç HOT değil? (n_tup_hot_upd) İki değişiklikle HOT oranını %90'ın üstüne çıkar ve ölç.
-- G4. 30 günden eski oturumları tek bir dev DELETE yerine 10.000'lik parçalarla sil (her parça ayrı transaction).
--     Neden tek DELETE kötü? (İpucu: xmin horizon, WAL, replikasyon/CDC, kilit süresi.)
