# Ders 17 örneği: VACUUM dostu Spring Boot (horizon izleme, parça parça purge, HOT dostu update)

Java 21, Spring Boot 3.5, Flyway, Actuator, düz JDBC, Testcontainers (PostgreSQL 17), JUnit 5.

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | `sessions`: `fillfactor = 90` + per-table autovacuum eşiği (`0.02` / `1000`), sık güncellenen `last_seen` **index'siz**. `audit_log`: append-only, `autovacuum_vacuum_insert_*` ayarları |
| `application.yml` | Hikari `options: -c idle_in_transaction_session_timeout=60s -c statement_timeout=30s`, `open-in-view: false`, purge ve alarm eşikleri |
| `VacuumHealthDao` | xmin horizon'ı tutan her şey (backend / replication slot / prepared xact), reloptions dahil autovacuum eşiği, veritabanı XID yaşı |
| `ChunkedPurger` | Eski satırları `DELETE ... WHERE id IN (SELECT ... LIMIT n)` ile parça parça siler, **her parça ayrı transaction** |
| `SessionDao.touch` | `last_seen`'i en fazla dakikada bir yazar: gereksiz dead tuple üretmez, index'siz kolon olduğu için HOT |
| `PurgeJob` | `@Scheduled` gece purge'ü. Bilerek `@Transactional` **yok** (olsaydı tüm parçalar tek transaction'a girerdi) |
| `VacuumHealthIndicator` | `/actuator/health` altında `vacuum` bileşeni. Hep `UP` döner, sorunu `warning` detayıyla bildirir (pod'ları düşürmesin diye) |
| `XminHorizonTest` | Açık REPEATABLE READ transaction'ı varken `VACUUM` 10.000 dead tuple'ın hiçbirini silemez. DAO suçluyu `pid` ile bulur, commit sonrası 0. `idle_in_transaction_session_timeout` oturumu öldürür (`25P03`) |
| `ChunkedPurgerTest` | 12.345 satır, 1.000'lik parçalar: 13 transaction, yeni satırlar korunur. Purge sonrası VACUUM her şeyi temizler |
| `AutovacuumThresholdTest` | Eşik reloptions'dan okunur (3.000), RESET sonrası varsayılan 20.050. `deadTuples / threshold` oranı |
| `HotAndFreezeTest` | Index'siz kolon güncellemesi ≥ %90 HOT, index'li kolon %0 HOT. `touch` dakika dolmadan yazmaz. `VACUUM (FREEZE)` `relfrozenxid`'i ilerletir, bütün page'ler `all_frozen` |
| `ApplicationStartupTest` | Spring Boot + Flyway + Hikari options (`1min`, `30s`) + reloptions + `ChunkedPurger` bean'i (5.000'lik parça, 3 transaction) + health `UP` / `warning=false` |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5448 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5448/ders17_app mvn -q verify
docker compose down -v
```

Testler `pgstattuple` ve `pg_visibility` eklentilerini `public` şemasına kurar (superuser gerekir; Testcontainers ve compose kullanıcısı superuser).

> **Dürüst not:** Ders hazırlanırken Maven Central (HTTP 403) ve Docker daemon'u erişilemez olduğu için `mvn -q verify` **çalıştırılamadı**.
> Yapılan: Spring'siz 5 test sınıfı (11 test), Ubuntu paketlerindeki JUnit Jupiter 5.10 + AssertJ 3.14 + pgjdbc 42.7.2 ile Java 21'de derlendi ve
> `DERS_PG_URL` üzerinden PostgreSQL 16.16'ya karşı JUnit console launcher ile **üç kez koşturuldu, üçünde de 11/11 geçti**
> (Testcontainers sınıfı yerine derleme için boş bir stub kullanıldı, çalışma anında hiç örneklenmedi).
> Spring'e bağlı sınıflar (`Ders17Application`, `VacuumConfig`, `VacuumHealthIndicator`, `PurgeJob`, `Ders17Properties`) Spring/Actuator/SLF4J API stub'larıyla Java 21'de derlendi.
> `ApplicationStartupTest` (Spring Boot context + Flyway + Hikari + Actuator) **hiç koşmadı**.
