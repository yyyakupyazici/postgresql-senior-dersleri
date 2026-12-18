# 03 — Planner, join'ler ve bellek

**Architect sorusu:** Sorgu dün 5 ms'ydi, bugün 5 saniye; kod değişmedi. Ne değişti? Neredeyse her zaman **satır tahmini**.

## Ölçüm

| Bağımlı kolonlar: `city = ? AND region = ?` | Tahmin | Gerçek |
|---|---|---|
| Varsayılan istatistik | 162 | 1.250 |
| `CREATE STATISTICS (dependencies, ndistinct, mcv)` | **1.223** | 1.250 |

Planner kolonları bağımsız sayıp olasılıkları çarpar. Tek tabloda zararsız olan 8 kat hata, üst üste 3 join'de yanlış algoritma seçtirir.

| Join | Plan | Buffer | Süre |
|---|---|---|---|
| 10 müşteri | Nested Loop | 34 | 0,05 ms |
| 50.000 müşteri | Hash Join | 15.518 | 332 ms |
| 50.000, zorla Nested Loop | Nested Loop | **651.540** | 503 ms |

Her şey RAM'deyken fark 1,5 kat. Sayfalar diskten gelseydi 651.540 okuma çok daha pahalı olurdu: süreye değil **buffer'a** bak.

**`work_mem`, dürüst sonuç:** 4 MB'ta sıralama 6.130, hash 19.220 geçici sayfa yazdı; 128 MB'ta sıfır. Ama süre **iyileşmedi** (743 → 868 ms, 1.479 → 1.644 ms), çünkü geçici dosyalar burada işletim sistemi cache'inde kaldı. Diskin meşgul olduğu prod'da tablo değişir. Ders: ezbere `work_mem` artırma, ölç.

## Karar
- `work_mem` **işlem başınadır**: 200 bağlantı x 3 sort x 128 MB = 75 GB. Globalde düşük (4–16 MB), rapor rolünde yüksek tut: `ALTER ROLE rapor SET work_mem = '128MB'`.
- Çarpık veri (tenant 1 siparişlerin %40'ı): generic plan ortalama tenant'a göre seçilir. Bu laboratuvarda fark küçüktü (88 → 101 ms). Büyük tenant yavaşlarsa `plan_cache_mode = force_custom_plan`'ı o rol için dene.
- Toplu yüklemeden sonra elle `ANALYZE`.

## Spring tarafı
- pgjdbc aynı sorguyu 5 kez çalıştırınca server-side prepared statement'a geçer (`prepareThreshold`). "İlk istekler hızlı, sonra yavaş" belirtisinde generic plandan şüphelen.

**Düşün:** Planner hint'i olmaması PostgreSQL'in eksiği mi, bilinçli bir tercih mi? Hint eklenmiş sorgu veri 10 katına çıkınca ne olur?
