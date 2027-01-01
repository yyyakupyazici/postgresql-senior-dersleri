# PostgreSQL Senior Dersleri

Java / Spring Boot geliştiricisini PostgreSQL'de **prod seviyesinde senior** yapmak için hazırlanmış, her biri **en fazla 30 dakikalık** uygulamalı dersler.

Her derste: kavram ve "prod'da ne patlar", gerçekten çalıştırılmış SQL demoları ve çıktıları, `EXPLAIN (ANALYZE, BUFFERS)` / sistem view'ları ile ölçüm, Spring Boot tarafında yapılması gerekenler, prod kontrol listesi, mini quiz ve alıştırma var.

## Nasıl çalışılır

```bash
docker compose up -d
psql -h localhost -U postgres -d dersler        # şifre: postgres (sadece lokal)
psql -h localhost -U postgres -d dersler -f lessons/01-postgresql-ic-yapisi-mvcc-wal/01-setup.sql
```

- `lessons/NN-konu/` → ders metni (README.md) ve SQL dosyaları
- `examples/NN-konu/` → Spring Boot örnek projeleri (Java 21, Spring Boot 3.x, Testcontainers)
- Docker ortamı `wal_level=logical` ve `pg_stat_statements` ile açılır; WAL, logical decoding ve Debezium dersleri ek ayar gerektirmez.

## Architect projesi

👉 **[architect/](architect/README.md)**: tek bir sipariş platformu üzerinde 17 çalışan laboratuvar (performans ağırlıklı), test edilmiş Java kodu, mimari karar kayıtları (ADR) ve final sınavı. Dersler "nasıl çalışır"ı, bu proje "hangisini seçerim ve nasıl kanıtlarım"ı anlatır.

## Müfredat

| No | Konu | Durum | Tarih | Link |
|----|------|-------|-------|------|
| 01 | PostgreSQL iç yapısı: page, tuple, MVCC, WAL'a giriş | ✅ Tamamlandı | 2026-12-08 | [Ders](lessons/01-postgresql-ic-yapisi-mvcc-wal/README.md) |
| 02 | EXPLAIN ve EXPLAIN (ANALYZE, BUFFERS) okumak | ✅ Tamamlandı | 2026-12-11 | [Ders](lessons/02-explain-analyze-buffers/README.md) · [Örnek](examples/02-explain-analyze-buffers) |
| 03 | B-tree index derinlemesine: composite, covering (INCLUDE), index-only scan | ✅ Tamamlandı | 2026-12-14 | [Ders](lessons/03-btree-index-derinlemesine/README.md) · [Örnek](examples/03-btree-index-derinlemesine) |
| 04 | Partial, expression ve unique index'ler | ✅ Tamamlandı | 2026-12-15 | [Ders](lessons/04-partial-expression-unique-index/README.md) · [Örnek](examples/04-partial-expression-unique-index) |
| 05 | GIN, GiST, BRIN, hash index: ne zaman hangisi | ✅ Tamamlandı | 2026-12-16 | [Ders](lessons/05-gin-gist-brin-hash/README.md) · [Örnek](examples/05-gin-gist-brin-hash) |
| 06 | Index bakımı: bloat, CONCURRENTLY, kullanılmayan/duplicate index | ✅ Tamamlandı | 2026-12-17 | [Ders](lessons/06-index-bakimi-bloat-concurrently/README.md) · [Örnek](examples/06-index-bakimi-bloat-concurrently) |
| 07 | Planner ve istatistikler: ANALYZE, extended statistics | ✅ Tamamlandı | 2026-12-18 | [Ders](lessons/07-planner-istatistikler-analyze/README.md) · [Örnek](examples/07-planner-istatistikler-analyze) |
| 08 | Join algoritmaları ve work_mem | ✅ Tamamlandı | 2026-12-21 | [Ders](lessons/08-join-algoritmalari-work-mem/README.md) · [Örnek](examples/08-join-algoritmalari-work-mem) |
| 09 | SQL performans anti-patternleri: keyset pagination, N+1 ... | ✅ Tamamlandı | 2026-12-22 | [Ders](lessons/09-sql-performans-anti-patternleri/README.md) · [Örnek](examples/09-sql-performans-anti-patternleri) |
| 10 | pg_stat_statements ve auto_explain ile yavaş sorgu avı | ✅ Tamamlandı | 2026-12-23 | [Ders](lessons/10-pg-stat-statements-auto-explain/README.md) · [Örnek](examples/10-pg-stat-statements-auto-explain) |
| 11 | View ve materialized view performansı | ✅ Tamamlandı | 2026-12-24 | [Ders](lessons/11-view-materialized-view/README.md) · [Örnek](examples/11-view-materialized-view) |
| 12 | CTE, subquery, LATERAL, window function performansı | ✅ Tamamlandı | 2026-12-25 | [Ders](lessons/12-cte-subquery-lateral-window/README.md) · [Örnek](examples/12-cte-subquery-lateral-window) |
| 13 | Partitioning I: range/list/hash, partition pruning | ✅ Tamamlandı | 2026-12-28 | [Ders](lessons/13-partitioning-range-list-hash/README.md) · [Örnek](examples/13-partitioning-range-list-hash) |
| 14 | Partitioning II: operasyon, pg_partman, büyük tabloyu taşıma | ✅ Tamamlandı | 2026-12-29 | [Ders](lessons/14-partitioning-operasyon/README.md) · [Örnek](examples/14-partitioning-operasyon) |
| 15 | Transaction izolasyon seviyeleri ve Spring @Transactional | ✅ Tamamlandı | 2026-12-30 | [Ders](lessons/15-transaction-izolasyon/README.md) · [Örnek](examples/15-transaction-izolasyon) |
| 16 | Locking: deadlock, SKIP LOCKED, lock_timeout | ✅ Tamamlandı | 2026-12-31 | [Ders](lessons/16-locking-deadlock-skip-locked/README.md) · [Örnek](examples/16-locking-deadlock-skip-locked) |
| 17 | VACUUM, autovacuum tuning, XID wraparound | ✅ Tamamlandı | 2027-01-01 | [Ders](lessons/17-vacuum-autovacuum-wraparound/README.md) · [Örnek](examples/17-vacuum-autovacuum-wraparound) |
| 18 | Connection yönetimi: HikariCP, PgBouncer | Bekliyor | | |
| 19 | Spring Data JPA / Hibernate performansı | Bekliyor | | |
| 20 | Zero-downtime şema migration (Flyway) | Bekliyor | | |
| 21 | Sunucu ayarları: shared_buffers, work_mem, checkpoint | Bekliyor | | |
| 22 | WAL derinlemesine: LSN, checkpoint, FPI, WAL hacmini ölçmek | Bekliyor | | |
| 23 | Fiziksel replikasyon, read replica, read/write routing | Bekliyor | | |
| 24 | Logical replication ve logical decoding: slot, publication, REPLICA IDENTITY | Bekliyor | | |
| 25 | Debezium PostgreSQL connector: snapshot, heartbeat, incremental snapshot | Bekliyor | | |
| 26 | Debezium ile Outbox pattern (Spring Boot) | Bekliyor | | |
| 27 | Debezium/CDC prod operasyonları: slot lag, failover, alarm | Bekliyor | | |
| 28 | JSONB performansı ve modelleme | Bekliyor | | |
| 29 | Backup, PITR (WAL arşivleme) ve izleme | Bekliyor | | |
| 30 | Final vaka: yavaş ve CDC lag'i olan sistemi uçtan uca düzeltme | Bekliyor | | |
