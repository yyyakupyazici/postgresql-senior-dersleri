# Ders 15 örneği — Transaction izolasyonu, anomaliler ve retry (Spring Boot)

Java 21, Spring Boot 3.5, Flyway, düz JDBC (`TxRetry`, `OnCallRepository`), Testcontainers (PostgreSQL 17), JUnit 5.

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `accounts`, `counters`, `on_call` (PK `(shift_id, doctor)`: SERIALIZABLE'da dar SIRead lock) |
| `TxRetry` | Spring'siz: verilen izolasyonda transaction açar, `40001`/`40P01` (cause zincirinde SQLState) gelirse rollback + jitter'lı backoff + baştan dener. Commit anındaki hatayı da kapsar |
| `OnCallRepository` | "Vardiyada en az 1 nöbetçi" kuralı: say + kontrol + UPDATE. Bağlantının izolasyonu çağıranın sorumluluğu |
| `OnCallService` | İç katman, **tek deneme**: `@Transactional(isolation = SERIALIZABLE)` |
| `OnCallFacade` | Dış katman, **transaction yok, sadece retry** (`ConcurrencyFailureException` ya da SQLState). Ayrı bean: self-invocation tuzağı yok |
| `IsolationAnomaliesTest` | İki JDBC bağlantısıyla deterministik: RC non-repeatable read, RR snapshot + phantom yok, RC lost update (1100 ≠ 1200), RR `40001` + ardından `25P02`, RC koşullu UPDATE'in yeniden değerlendirilmesi (`UPDATE 0`, bakiye 50), RR write skew (0 nöbetçi), SERIALIZABLE commit'te `40001`, farklı vardiyalarda false positive yok |
| `TxRetryTest` | 8 thread × 100: RC oku-yaz artış kaybediyor, RR + retry tam 800. 200 vardiyada eşzamanlı SERIALIZABLE nöbet istekleri: hiçbir vardiya boş kalmıyor, tam 200 istek reddediliyor. Retry'a uygun olmayan hata (`23514`) tekrar denenmiyor |
| `ApplicationStartupTest` | Spring Boot + Flyway + `@Transactional` proxy + facade retry: iki eşzamanlı istekten biri `OFF_DUTY`, diğeri `REJECTED_LAST_ON_DUTY` |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5446 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5446/ders15_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central (403) ve Docker daemon'u erişilemez olduğu için `mvn -q verify` **çalıştırılamadı**.
> Yapılan: Spring'siz 2 test sınıfı (12 test) bu projedeki dosyalarla, Ubuntu paketlerindeki JUnit Jupiter + AssertJ 3.14 + pgjdbc 42.7.2
> ile derlenip `DERS_PG_URL` üzerinden PostgreSQL 16.16'ya karşı JUnit console launcher ile **üç kez koşturuldu, üçünde de 12/12 geçti**
> (Testcontainers sınıfı yerine derleme için boş bir stub kullanıldı, çalışma anında hiç örneklenmedi).
> `OnCallService`/`OnCallFacade` Spring annotation stub'larıyla Java 21'de derlendi. `ApplicationStartupTest` (Spring Boot context + Flyway) **hiç koşmadı**.
