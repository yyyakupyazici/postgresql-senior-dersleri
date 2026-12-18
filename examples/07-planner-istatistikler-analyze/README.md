# Ders 07 örneği — Planner ve istatistikler (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `ReconciliationService` | Toplu yükleme ve `ANALYZE` aynı transaction'da |
| `TableStatistics` | Yetkisiz `ANALYZE`'ın WARNING'ini hataya çevirme, bayat tablo raporu |
| `PlanEstimates` | Plan düğümü başına tahmin/gerçek oranı (q-error) |
| `V1__schema.sql` | Tablo bazlı `autovacuum_analyze_*` ayarı |
| `V2__orders_geo_statistics.sql` | `CREATE STATISTICS` + hedef + `ANALYZE` |
| `StatisticsTest` | "Yükleme sonrası tahmin doğru mu?" CI bekçisi |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5438 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5438/ders07_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Ana sınıflar başka kütüphane sürümleriyle derlenip PostgreSQL 16'ya karşı denendi; ayrıntı dersin 6.5 bölümünde.
