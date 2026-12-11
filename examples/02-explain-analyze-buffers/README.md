# Ders 02 örneği — EXPLAIN ile plan regresyon testleri (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Sınıf | Ne yapar |
|---|---|
| `PlanInspector` | Sorguyu `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` ile **rollback edilen** bir transaction'da çalıştırır, plan ağacını `PlanReport`'a çevirir |
| `PlanReport` / `PlanNode` | Seq Scan var mı, toplam buffer, temp yazma, en kötü cardinality tahmini |
| `OrderQueries` | Planı test edilen gerçek sorgular |
| `PlanRegressionTest` | Kritik sorgu index kullanıyor mu, kaç sayfa okuyor; bayat istatistik tahmin hatasını yakalama; DML'li EXPLAIN ANALYZE'ın geri alındığını doğrulama |
| `PlanInspectorParseTest` | DB'siz birim testi (ders makinesinden alınmış gerçek plan JSON'u ile) |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir, container'ı testler kendisi açıp kapatır)
mvn -q verify

# 2) Projedeki compose.yaml ile kalıcı bir PostgreSQL 17'ye karşı (5433 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5433/ders02_app mvn -q verify
psql -h localhost -p 5433 -U postgres -d ders02_app     # planlara elle bakmak için
docker compose down -v                                  # veriyi de silerek kapat

# 3) Docker yoksa, mevcut bir PostgreSQL'deki boş veritabanına karşı
createdb ders02_app
DERS_PG_URL=jdbc:postgresql://localhost:5432/ders02_app mvn -q verify
```

2\. yöntemde veri testler bittikten sonra da kalır. Böylece `PlanRegressionTest`'in kullandığı sorguları psql'de `EXPLAIN (ANALYZE, BUFFERS)` ile kendin deneyebilirsin.

Testler **süreye değil buffer sayısına ve node tipine** bakar: süre makineye göre değişir, okunan sayfa sayısı değişmez. Bu yüzden CI'da kırılgan olmazlar.
