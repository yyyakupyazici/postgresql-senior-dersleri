# Ders 10 örneği — pg_stat_statements ve auto_explain (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17, `pg_stat_statements` preload edilmiş).

| Dosya | Ne gösterir |
|---|---|
| `QueryStatsRepository` | Bu veritabanının pg_stat_statements kayıtlarını `queryid` başına toplayıp okur: `topByTotalTime`, `snapshot` |
| `QueryStat` | Sayaçlar + `meanExecMs`, `blksPerCall`, `rowsPerCall`, iki snapshot farkı (`minus`) |
| `QueryStatsDelta` | İki snapshot arasındaki fark: reset atmadan "bu aralıkta ne oldu?" |
| `AutoExplainCapture` | Tek bağlantıda `LOAD 'auto_explain'` + `log_level=notice`; planı JDBC `SQLWarning` zincirinden toplar, ayarları geri alır |
| `CustomerQueries` | N+1 vs `= ANY(?)`, `IN (?, ?, ...)` vs `= ANY(?)`, index'i eksik "son siparişler" sorgusu |
| `QueryStatsTest` | N+1'in `calls` olarak görünmesi, IN listesi patlaması, eksik index'i bulup düzeltmeyi kanıtlama, auto_explain planı ve parametresi |

`application.yml` içinde Hikari üzerinden `ApplicationName` ayarı var: `pg_stat_activity` ve log'daki `%a` için.

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5441 portu, pg_stat_statements preload'lu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5441/ders10_app mvn -q verify
docker compose down -v
```

`AutoExplainCapture` `LOAD` kullandığı için superuser ister (Testcontainers kullanıcısı superuser). Bu sınıf test/teşhis aracıdır; prod'da auto_explain `shared_preload_libraries` ile yüklenir ve sunucu log'una yazar.

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Ana sınıflar Spring JDBC 4.3 + pgjdbc 42.7.2 ile derlenip testlerdeki senaryolarla PostgreSQL 16.16'ya karşı denendi; ayrıntı dersin 5.5 bölümünde.
