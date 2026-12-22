# Ders 09 örneği — SQL performans anti-patternleri (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate / NamedParameterJdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `OrderListing` | Keyset sayfalama (`(created_at, id) < (?, ?)`, `LIMIT size+1`), karşılaştırma için OFFSET, gün aralığı sorgusu |
| `OrderCursor` | Opak, mikrosaniye hassasiyetli keyset imleci (Base64) |
| `DayRange` | Gün sınırını uygulamada, yarı açık aralık olarak hesaplama |
| `OrderSearch` | Opsiyonel filtreler: dinamik SQL ve karşılaştırma için `(:x IS NULL OR ...)` |
| `CustomerOrders` | N+1 ve `= ANY(?)` ile tek sorgu |
| `StatementCounter` | Testte N+1 bekçisi: açılan statement'ları sayan DataSource sarmalayıcı |
| `Plans` | Testte plan kontrolü; generic planı JDBC üzerinden görme |
| `AntiPatternTest` | Bunların testleri |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5440 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5440/ders09_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Ana sınıflar başka kütüphane sürümleriyle derlenip PostgreSQL 16'ya karşı denendi; ayrıntı dersin 5.4 bölümünde.
