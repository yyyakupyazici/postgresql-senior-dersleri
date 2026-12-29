# Ders 14 örneği — Partitioning II: partition operasyonları (Spring Boot)

Java 21, Spring Boot 3.5, Flyway, düz JDBC (`PartitionOps`), Testcontainers (PostgreSQL 17), JUnit 5.

| Dosya | Ne gösterir |
|---|---|
| `V1__schema.sql` | Sadece parent (`PARTITION BY RANGE (created_at)`) ve index'ler. Partition'ları uygulama açar |
| `PartitionOps` | Spring'siz, düz JDBC. `createMonthViaAttach` (parent'ta SHARE UPDATE EXCLUSIVE), `detachConcurrently` (autocommit, `statement_timeout`, yarıda kalırsa `PENDING`), `finalizePendingDetaches`, `dropMonthsBefore` (retention), `rolloutIndex` (`ON ONLY` + `CONCURRENTLY` + `ATTACH`, idempotent, INVALID artığı temizler), `monthsCovered` / `invalidIndexCount` alarm metrikleri |
| `PartitionMaintenanceJob` | Açılışta ve saatte bir: önce yarıda kalan detach'leri bitir, 3 ay ileriye aç, 12 aydan eskiyi at. **Bilerek `@Transactional` değil** |
| `AttachTest` | Uzun okuma açıkken ATTACH beklemeden geçiyor, `CREATE TABLE ... PARTITION OF` `55P03` (lock_timeout) alıyor. İdempotent, satırlar yeni partition'a gidiyor, `monthsCovered` boşluğu görüyor |
| `DetachTest` | Düz DETACH arkasındaki 1 ms'lik sorguyu kuyrukta bekletiyor (`57014`). CONCURRENTLY beklemiyor. Zaman aşımında `detach pending`: satırlar görünmez, insert `23514`, ikinci DETACH reddedilir, FINALIZE toparlıyor. Transaction içinde `25001`. Retention sadece eski ayları siliyor |
| `IndexRolloutTest` | Düz `CREATE INDEX` 13 tabloda `ShareLock`. Rollout geçerli index üretiyor ve idempotent. Bir partition'da UNIQUE ihlali: parent INVALID kalıyor, veri düzelince tekrar çağrı tamamlıyor. Sonradan açılan partition index'i otomatik alıyor |
| `ApplicationStartupTest` | Spring Boot + Flyway kablolaması: açılışta 2026-12 … 2027-03 açılıyor |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5445 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5445/ders14_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central (403) ve Docker daemon'u erişilemez olduğu için `mvn -q verify` **çalıştırılamadı**.
> Yapılan: Spring'siz 3 test sınıfı (13 test) bu projedeki dosyalarla, Ubuntu paketlerindeki JUnit Jupiter 5.10 + AssertJ 3.14 + pgjdbc 42.7.2
> ile derlenip `DERS_PG_URL` üzerinden PostgreSQL 16.16'ya karşı JUnit console launcher ile **üç kez koşturuldu, üçünde de 13/13 geçti**
> (Testcontainers sınıfı yerine derleme için boş bir stub kullanıldı, çalışma anında hiç örneklenmedi).
> Ana sınıflar Spring annotation stub'larıyla Java 21'de derlendi. `ApplicationStartupTest` (Spring Boot context + Flyway) **hiç koşmadı**.
