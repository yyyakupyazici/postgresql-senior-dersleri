# 10 — Replikasyon ve yüksek erişilebilirlik

**Architect sorusu:** RPO ve RTO rakamını **iş birimi** verdi mi? "Sıfır veri kaybı" isteyen, bedelini de (gecikme ve replika düşünce duran yazma) onaylamalı.

## Ölçüm

| `synchronous_commit` (8 istemci, replika aynı makinede) | tps | Ne garanti eder |
|---|---|---|
| `off` | 44.251 | Hiçbir şey; son anlar kaybolabilir |
| `local` | 14.752 | Primary diskinde |
| `remote_write` | 9.941 | Replika aldı, diske basmamış olabilir |
| `on` (senkron replika varken) | 9.142 | Replikanın diskinde |
| `remote_apply` | 8.278 | Replikada **okunabilir** |

Burada ağ gecikmesi yok. Başka bölgedeki replikada her commit'e gidiş-dönüş süresi eklenir.

- **Senkron replika düşünce yazma durdu.** Tek senkron replika erişilebilirliği artırmaz, azaltır. En az iki aday: `synchronous_standby_names = 'ANY 1 (r1, r2)'`.
- **Asenkron failover:** replika kopukken "başarılı" denen 50 ödeme, yükseltme sonrası **kayboldu**. `promote` 104 ms sürdü; gerçek RTO'yu algılama, karar ve bağlantıların yönlendirilmesi belirler.
- **Yazdığını okuyamama:** replika gerideyken yeni satır görünmedi. LSN karşılaştırması bunu yakaladı.
- **Replikadaki uzun sorgu** VACUUM yüzünden iptal edildi (`conflict with recovery`).
- Eski primary `pg_rewind` ile dönebiliyor, ama ayrışma noktasındaki WAL hâlâ duruyorsa. İlk denememde WAL silinmişti ve `pg_rewind` başarısız oldu; `wal_keep_size` ile düzeldi.

## Karar

| İhtiyaç | Topoloji |
|---|---|
| Birkaç dakika kesinti kabul | Tek node + PITR (modül 14) |
| RTO < 1 dk, RPO saniyeler | Asenkron replika + Patroni / yönetilen servis |
| RPO = 0 | 3 node, `ANY 1` senkron |
| Bölge felaketi | Ayrı bölgede asenkron replika + WAL arşivi |

Failover'ı elle script'leme: split-brain'i önleyen fencing ve konsensüs işi Patroni gibi bir araca aittir. **Replika yedek değildir**: hatalı `UPDATE` de replike olur.

## Spring tarafı
- `AbstractRoutingDataSource` + `@Transactional(readOnly = true)` yönlendirmesi tek başına yazdığını okuma garantisi vermez. LSN'li çözüm: [`OkumaYonlendirici`](../../kod/src/main/java/dev/yakup/architect/OkumaYonlendirici.java). `LazyConnectionDataSourceProxy` olmadan yönlendirme yanlış zamanda yapılır.
- JDBC: `jdbc:postgresql://h1,h2/db?targetServerType=primary`, kısa `connectTimeout` ve `socketTimeout`.

**Düşün:** Replika düşünce bütün okuma primary'ye dönecek. Primary bunu kaldırır mı, kaldırmazsa hangi özelliği kapatırsın?
