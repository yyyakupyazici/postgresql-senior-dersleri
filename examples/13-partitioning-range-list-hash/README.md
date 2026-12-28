# Ders 13 örneği — Partitioning I: aylık RANGE partition (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `events` parent'ı: `PARTITION BY RANGE (created_at)`, PK `(id, created_at)`, parent'ta index'ler, DEFAULT partition **yok** |
| `PartitionMaintenance` | Açılışta ve her gece (UTC) 3 ay ileriye idempotent partition açar. `SET LOCAL lock_timeout = '2s'` + `pg_advisory_xact_lock`. Lock alamazsa vazgeçer ve sonra tekrar dener. `monthsCovered()` alarm metriği |
| `MonthlyPartitions` | Ad ve sınır hesabı, tek kaynak: UTC, yarı açık aralık |
| `EventRepository` | Her sorgu partition key'ini `OffsetDateTime` ile taşır. `findByKey(id, createdAt)` vs anti-pattern `findByIdOnly(id)` |
| `Event` | Kimlik `(id, createdAt)` ikilisi: `Event.Key` |
| `*Test` | Partition açma/idempotency/lock_timeout, sınır davranışı, partition yoksa insert hatası, planda pruning (`Append` yok, `Subplans Removed`, 15 vs 1 partition), `LocalDateTime` saat dilimi tuzağı |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5444 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5444/ders13_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central'a erişim olmadığı ve Docker Hub'tan imaj çekilemediği için `mvn verify` **çalıştırılamadı**.
> Ana sınıflar Spring JDBC/TX 4.3 + pgjdbc 42.7.2 ile Java 21'de derlendi. Migration PostgreSQL 16.16'ya uygulandı. Testlerdeki senaryolar (3 sınıf, 31 kontrol) Spring Boot'suz bir deneme programında üç kez koşturuldu, hepsi geçti. Ayrıntı dersin 7.4 bölümünde.
