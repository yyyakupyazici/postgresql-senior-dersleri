# Ders 06 örneği — Index bakımı (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `V2__*.sql` (+ `.sql.conf`) | Yarıda kalırsa tekrar çalıştırılabilen `CREATE INDEX CONCURRENTLY` |
| `V3__*.sql` (+ `.sql.conf`) | Gereksiz index'i kilitlemeden silmek |
| `IndexHealth` | INVALID, kullanılmayan (aday) ve gereksiz index raporu |
| `IndexMaintenance` | Süre sınırlı `REINDEX CONCURRENTLY`, tek pod kilidi, `_ccnew` temizliği |
| `IndexHealthTest` | "Migration'lar temiz index bırakıyor" CI bekçisi |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5437 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5437/ders06_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Neyin doğrulandığı dersin 6.4 bölümünde.
