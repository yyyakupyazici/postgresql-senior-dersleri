# Ders 11 örneği — View ve materialized view (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `LEFT JOIN`'li view (join removal), `mv_daily_sales` + CONCURRENTLY için unique index, `matview_refresh_log` |
| `MatviewRefresher` | İsmi `pg_matviews`'ta doğrulayıp quote eder; `pg_try_advisory_xact_lock` ile tekil çalışma; `SET LOCAL lock_timeout/statement_timeout`; refresh + log aynı transaction'da |
| `MatviewFreshness` | Son başarılı refresh zamanı ve `isStale(maxAge)`: health check / metrik için |
| `DailySalesRepository` | Dashboard okuması matview'dan |
| `DailySalesRefreshJob` | `@Scheduled(fixedDelay)` (fixedRate değil); her pod'da çalışır, sadece biri gerçekten tazeler |
| `MatviewTest` | View inlining + join removal, bayatlık ve refresh, CONCURRENTLY okumayı bloklamaz, normal refresh bloklar, ikinci refresh atlanır, uzun okuma varken refresh lock_timeout ile vazgeçer |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5442 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5442/ders11_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central'a erişim olmadığı ve Docker bulunmadığı için `mvn verify` **çalıştırılamadı**.
> Ana sınıflar Spring JDBC/TX 4.3 + pgjdbc 42.7.2 ile derlendi; migration PostgreSQL 16.16'ya uygulandı ve testlerdeki 6 senaryo (12 kontrol) Spring Boot'suz bir deneme programında üç kez koşturuldu, hepsi geçti. Ayrıntı dersin 7.3 bölümünde.
