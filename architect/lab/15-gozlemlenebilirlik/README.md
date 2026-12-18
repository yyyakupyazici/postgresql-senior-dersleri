# 15 — Gözlemlenebilirlik

**Architect sorusu:** Gece 03:00'te "sistem yavaş" denince ilk 5 dakikada hangi 4 sorguyu çalıştırırsın?

## Olay anı sırası

| Soru | Nereden | Laboratuvarda |
|---|---|---|
| 1. Ne bekliyor? | `pg_stat_activity` wait event örnekleme | %81 CPU, %11 Lock |
| 2. Kim kilitliyor? | `pg_blocking_pids` zincirinin **kökü** | `unutulan` oturumu 12 isteği bekletiyor |
| 3. Süreyi kim yiyor? | `pg_stat_statements`, **toplam** süre | `lower(city)` sorgusu: çağrıların %4'ü, sürenin %68'i |
| 4. Bakım borcu var mı? | ölü satır, yaşlı transaction, slot, INVALID index | sağlık raporu |

Hepsi [`ortak/saglik-raporu.sql`](../../ortak/saglik-raporu.sql) içinde ve salt okunur. `wait_event` boşsa oturum CPU'da (ya da CPU sırasında) kabul edilir.

## Karar: alarm eşikleri (başlangıç noktası, kendi sistemine göre ayarla)

| Gösterge | Uyarı | Kritik |
|---|---|---|
| p99 sorgu süresi (SLO) | 2x normal | SLO ihlali |
| Bağlantı / `max_connections` | %70 | %85 |
| En yaşlı transaction | 5 dk | 30 dk |
| Replikasyon gecikmesi | 10 sn | 60 sn |
| Slot'un tuttuğu WAL | 5 GB | boş diskin %50'si |
| `age(datfrozenxid)` | 500M | 1 milyar |
| Boş disk | %25 | %10 |
| INVALID index, arşiv hatası | > 0 | – |

Alarmı **belirtiye** kur (gecikme, hata oranı), sebep metriklerini panoya koy.

**Kur:** `pg_stat_statements`, `auto_explain` (`log_min_duration = 1s`, `log_analyze`'ı bedelini ölçmeden açma), `log_lock_waits = on`, `log_autovacuum_min_duration = 1s`, `track_io_timing = on`, `postgres_exporter`.

## Spring tarafı
- JDBC URL'ine `ApplicationName=siparis-api` ekle: raporda "bekleten"in adını ancak böyle görürsün.
- Micrometer `hikaricp.connections.pending` > 0 uzun sürüyorsa havuz ya da transaction süresi sorunludur.

**Düşün:** Ortalama 3 ms, p99 900 ms. Bu desen hangi sebepleri düşündürür?
