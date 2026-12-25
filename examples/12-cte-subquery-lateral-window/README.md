# Ders 12 örneği — CTE, subquery, LATERAL, window function (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `orders (customer_id, created_at DESC, id DESC)` index'i (LATERAL top-N + NOT EXISTS için), `categories.parent_id` index'i (recursive CTE için), bilerek NULL'lanabilir `blocked_customers` |
| `LatestOrdersRepository` | "Her müşterinin son N siparişi": `unnest(?::bigint[])` + `CROSS JOIN LATERAL ... LIMIT ?`; liste boyundan bağımsız tek SQL |
| `CustomerPanelRepository` | Dersteki alıştırmanın çözümü: tek LATERAL aggregate + `NOT EXISTS` |
| `CategoryTreeRepository` | Recursive CTE + `CYCLE ... SET is_cycle USING path` + derinlik limiti |
| `CustomerQueries` | `NOT EXISTS` ile pasif müşteriler; `GROUP BY` sonrası `rank() OVER (PARTITION BY region ...)` ile bölge başına top-N |
| `*Test` | Sonuç eşitliği (LATERAL = window, hızlı panel = yavaş panel), NOT IN NULL tuzağı, döngülü ağaç, planda `Limit`/`Anti Join`/`CTE Scan`/`Run Condition` kontrolleri |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5443 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5443/ders12_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central'a erişim olmadığı ve Docker bulunmadığı için `mvn verify` **çalıştırılamadı**.
> Repository sınıfları Spring JDBC/TX 4.3 + pgjdbc 42.7.2 ile Java 21'de derlendi. Migration PostgreSQL 16.16'ya uygulandı ve testlerdeki senaryolar (5 sınıf, 36 kontrol) Spring Boot'suz bir deneme programında üç kez koşturuldu, hepsi geçti. Ayrıntı dersin 7.3 bölümünde.
