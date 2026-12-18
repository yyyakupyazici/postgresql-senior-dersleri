# 04 — Yazma performansı

**Architect sorusu:** Saniyede kaç commit, kaç MB WAL? Yazma kapasitesini satır sayısı değil bu ikisi belirler.

## Ölçüm

| 5.000 satır | Süre |
|---|---|
| Her satırda COMMIT | 282 ms |
| Her satırda COMMIT, `synchronous_commit = off` | 90 ms |
| Tek transaction, satır satır | 17 ms |
| Tek `INSERT ... SELECT` | **8 ms** |

Java'dan 50.000 satır ([`TopluYazma`](../../kod/src/main/java/dev/yakup/architect/TopluYazma.java), aynı makine, ağ gecikmesi yok): satır satır 994 ms, batch 298 ms, batch + `reWriteBatchedInserts` 121 ms, `COPY` **105 ms**. Araya 1 ms ağ girerse satır satır yöntem 50 saniye daha yer.

| 200.000 satırda sayaç güncelleme | Süre | WAL | HOT |
|---|---|---|---|
| Sayaç kolonu index'li | 793 ms | 88 MB | %0 |
| Index'siz, `fillfactor = 100` | 615 ms | 76 MB | %0 |
| Index'siz, `fillfactor = 50` | **187 ms** | **46 MB** | **%100** |

| Checkpoint etkisi: 10.000 satır UPDATE | WAL |
|---|---|
| Checkpoint'ten hemen sonra | **81 MB** |
| Hemen ardından | 2,4 MB |
| Checkpoint sonrası + `wal_compression = lz4` | 30 MB |

Upsert'e `WHERE eski IS DISTINCT FROM yeni` eklemek yazılan satırı 100.000'den 55.000'e, WAL'ı 22 MB'tan 12 MB'a indirdi.

## Karar
- Sık güncellenen kolona index koyma. Koymak zorundaysan o kolonu ayrı, dar bir tabloya al.
- Checkpoint'i seyrekleştir: `max_wal_size` yüksek, `checkpoint_timeout` 15–30 dk. Bedeli: çökme sonrası daha uzun toparlanma.
- `synchronous_commit = off` bozulma yaratmaz ama son birkaç yüz ms'lik **başarılı denmiş** commit'i kaybedebilir. Log/metrik için evet, ödeme için hayır. Transaction bazında seçilir.
- `UNLOGGED` sadece yeniden üretilebilir veri için: çökmede boşalır, replikaya gitmez.

## Spring tarafı
- `spring.jpa.properties.hibernate.jdbc.batch_size=50`, `order_inserts=true`, `order_updates=true`, URL'de `reWriteBatchedInserts=true`.
- 10.000+ satırda JPA yerine `JdbcTemplate.batchUpdate` ya da `COPY`.

**Düşün:** Günde 500 milyon sensör ölçümü gelecek. Tek tek mi, Kafka'dan 1 saniyelik partilerle mi yazarsın? Partiyi işlerken pod ölürse ne olur?
