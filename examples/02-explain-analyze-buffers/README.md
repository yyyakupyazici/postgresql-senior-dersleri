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
mvn -q verify                       # Docker varsa: Testcontainers postgres:17 kaldırır

# Docker yoksa, boş bir veritabanına karşı:
createdb ders02_app
DERS_PG_URL=jdbc:postgresql://localhost:5432/ders02_app mvn -q verify
```

Testler **süreye değil buffer sayısına ve node tipine** bakar: süre makineye göre değişir, okunan sayfa sayısı değişmez. Bu yüzden CI'da kırılgan olmazlar.
