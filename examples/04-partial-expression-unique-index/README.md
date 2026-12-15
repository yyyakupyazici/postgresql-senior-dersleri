# Ders 04 örneği — Partial, expression ve unique index (Spring Boot)

Java 21, Spring Boot 3.5, Spring Data JPA (Hibernate 6), JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V2__indexes.sql` (+ `.sql.conf`) | Partial / expression / unique index'ler `CONCURRENTLY` ile |
| `AppUser` | `@SQLRestriction("deleted_at is null")`: partial index predicate'iyle birebir eşleşen soft delete |
| `AppUserRepository` | `findByEmailIgnoreCase` (`upper` üretir, index'i kaçırır) ve `lower` yazan `@Query` |
| `PendingOrders` | Predicate'in SQL'de sabit yazıldığı kuyruk sorgusu |
| `Subscriptions` | Partial unique index'e `ON CONFLICT ... WHERE status = 'ACTIVE'` ile upsert |
| `UserRegistration` | Unique ihlalini index adına bakarak iş hatasına çevirme |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5435 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5435/ders04_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Migration'lar ve testlerdeki SQL'ler PostgreSQL 16.15'te doğrulandı; ayrıntı dersin 6.5 bölümünde.
