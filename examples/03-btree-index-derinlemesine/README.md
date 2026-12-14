# Ders 03 örneği — Composite/covering index, keyset pagination, JPA projection (Spring Boot)

Java 21, Spring Boot 3.5, Spring Data JPA (Hibernate 6), JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V2__orders_indexes.sql` (+ `.sql.conf`) | Index'ler Flyway ile **CONCURRENTLY** eklenir, transaction dışında çalışır |
| `FlywayConfig` | Flyway'in transaction seviyesindeki advisory lock'unu kapatır (yoksa `CREATE INDEX CONCURRENTLY` asılı kalabilir) |
| `TenantFeed` | `(tenant_id, created_at, id)` index'ine oturan keyset pagination (`(created_at, id) < (?, ?)`) |
| `OrderRepository` | Aynı sorgunun entity dönen ve DTO (record) projection dönen iki hali |
| `SqlCapture` | Hibernate `StatementInspector`: üretilen SQL'i yakalar, testte planı kontrol edilir |
| `PlanInspector` | Sorguyu `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` ile rollback edilen bir transaction'da çalıştırır |

Testler:

- `IndexMigrationTest`: CONCURRENTLY index'ler `indisvalid = true` mi, INCLUDE yapısı doğru mu
- `TenantFeedTest`: ilk/sonraki sayfa `Index Scan` ile, **Sort olmadan**, 40 buffer'ın altında; eşit `created_at`'lerde satır atlanmıyor/tekrarlanmıyor
- `CoveringIndexProjectionTest`: DTO projection → `Index Only Scan`, `Heap Fetches = 0`; entity → heap'e gidiyor; UPDATE sonrası heap fetch patlıyor, VACUUM sonrası sıfırlanıyor

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5434 portu, veri testlerden sonra kalır)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5434/ders03_app mvn -q verify
docker compose down -v

# 3) Mevcut bir PostgreSQL'deki BOŞ bir veritabanına karşı
createdb ders03_app
DERS_PG_URL=jdbc:postgresql://localhost:5432/ders03_app mvn -q verify
```
