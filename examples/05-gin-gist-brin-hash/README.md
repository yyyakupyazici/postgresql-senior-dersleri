# Ders 05 örneği — GIN, GiST, BRIN (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `btree_gist` + `EXCLUDE` ile çakışmayan rezervasyon kuralı |
| `V2__indexes.sql` (+ `.sql.conf`) | `jsonb_path_ops` GIN, trigram GIN, BRIN; hepsi `CONCURRENTLY` |
| `ProductSearch` | `@>` ile JSONB araması, `%` ve `_` kaçışı, 3 karakter alt sınırı |
| `Bookings` | `23P01` → iş hatası, `40P01` (deadlock) → tekrar deneme |
| `EventStats` | BRIN'in eleyebileceği ham kolon aralığı |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5436 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5436/ders05_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Neyin doğrulandığı dersin 6.4 bölümünde.
