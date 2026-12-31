# Ders 16 örneği — Locking: sıralı kilit, SKIP LOCKED kuyruk, lock_timeout, advisory lock (Spring Boot)

Java 21, Spring Boot 3.5, Flyway, JdbcTemplate + düz JDBC, Testcontainers (PostgreSQL 17), JUnit 5.

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `accounts`, `customers` ← `orders` (FK), `jobs` + claim/reaper partial index'leri |
| `application.yml` | Hikari `options: -c lock_timeout=5s -c idle_in_transaction_session_timeout=60s`, Flyway `init-sqls: SET lock_timeout = '3s'` |
| `PgErrors` | SQLState yardımcıları: `40P01`, `40001`, `55P03`, `57014` (cause zincirinde arar) |
| `TransferDao` | Naive (from → to) ve sıralı (`ORDER BY id FOR NO KEY UPDATE`) transfer |
| `JobQueueDao` | Lease'li kuyruk: `claim` (SKIP LOCKED, kısa tx), `complete` (sadece sahibi), `reap` (üstel backoff, `dead`) |
| `SchedulerLock` | `pg_try_advisory_xact_lock(hashtextextended(name, 0))` ile "N pod'dan sadece biri çalışsın" |
| `TransferService` | `@Transactional` + `SET LOCAL lock_timeout` + sıralı kilit |
| `JobWorker` | Claim'i `TransactionTemplate` ile commit eder, işi transaction dışında yapar, sonra `complete` |
| `DeadlockTest` | Ters sırada iki transaction → tam olarak biri `40P01`, toplam bakiye korunur. 8 thread × 40 transfer: naive deadlock üretir, sıralı üretmez |
| `SkipLockedQueueTest` | İki worker farklı işleri alır, `NOWAIT` → `55P03` < 500 ms, 8 worker 2.000 işi her biri **tam bir kez** işler, reaper + zombi worker, 3 denemede `dead` |
| `LockTimeoutTest` | `SET LOCAL lock_timeout` 200 ms'de `55P03` ve tx sonunda sıfırlanır. FK: key olmayan update beklemez, email değişimi ve `FOR UPDATE` bekler, `FOR NO KEY UPDATE` beklemez. ALTER kuyruğu: lock_timeout'lu ALTER arkasındaki SELECT'i en fazla ~lock_timeout kadar bekletir. `statement_timeout` → `57014` |
| `SchedulerLockTest` | 5 eşzamanlı "pod"dan sadece biri çalışır, başka isimli job engellenmez, kilit tx sonunda bırakılır |
| `ApplicationStartupTest` | Spring Boot + Flyway + Hikari options (`SHOW lock_timeout` = `5s`) + `TransferService` + `JobWorker` 25 işi tekrarsız işler |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5447 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5447/ders16_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central (403) ve Docker daemon'u erişilemez olduğu için `mvn -q verify` **çalıştırılamadı**.
> Yapılan: Spring'siz 4 test sınıfı (13 test) bu projedeki dosyalarla, Ubuntu paketlerindeki JUnit Jupiter 5.10 + AssertJ 3.14 + pgjdbc 42.7.2
> ile Java 21'de derlenip `DERS_PG_URL` üzerinden PostgreSQL 16.16'ya karşı JUnit console launcher ile **üç kez koşturuldu, üçünde de 13/13 geçti**
> (Testcontainers sınıfı yerine derleme için boş bir stub kullanıldı, çalışma anında hiç örneklenmedi).
> `TransferService`/`JobWorker`/`Ders16Application` Spring API stub'larıyla Java 21'de derlendi. `ApplicationStartupTest` (Spring Boot context + Flyway + Hikari) **hiç koşmadı**.
> `naiveKilitSirasiYukAltindaDeadlockUretir` zamanlamaya bağlı bir testtir (8 thread, 4 sıcak hesap, 50 ms deadlock_timeout); burada 3/3 deadlock üretti, çok yavaş bir CI makinesinde nadiren 0 görebilirsin.
