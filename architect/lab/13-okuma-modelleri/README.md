# 13 — Okuma modelleri ve JSONB

**Architect sorusu:** Bu ekran ne kadar **bayat** veriyi kaldırır? Cevap belli olmadan cache, matview ya da Elasticsearch konuşma.

## Ölçüm: büyük tenant'ın günlük ciro paneli

| Çözüm | Buffer | Süre | Tazeleme |
|---|---|---|---|
| Ham tablo | 2.160 | 24 ms | – |
| Materialized view | 40 | 0,06 ms | Tamamı: 475 ms; `CONCURRENTLY`: 915 ms |
| Özet tablo | 40 | 0,03 ms | Sadece bugün: **3,7 ms** |

`REFRESH` her seferinde bütün geçmişi hesaplar ve süresi tabloyla büyür. Özet tabloda yalnız değişen gün hesaplanır. Öte yandan 24 ms çoğu panel için zaten yeterli: **önce ham sorguyu ölç**.

| JSONB | Sonuç |
|---|---|
| 300.000 satır boyutu | JSONB 36 MB, kolon 17 MB |
| `stok > 990` | 45 ms ve tahmin 100.000 (gerçek 2.700); kolonda 15 ms, tahmin 2.943 |
| 40 kB'lık belgede tek sayaç güncelleme, 2.000 satır | **164 MB WAL, 2,6 sn**; ayrı kolonda 770 kB, 7 ms |

JSONB güncellemesi alanı değil **belgenin tamamını** yazar.

## Karar
- Merdiven: doğru index → özet tablo → matview → replika → ayrı sistem (arama, OLAP). Her basamak bir tutarlılık borcu ekler.
- JSONB: dış sistemin ham cevabı, gerçekten değişken özellikler. Filtrelediğin, sıraladığın ya da sık güncellediğin her alan **kolon** olsun.
- Ayrı arama/OLAP sistemini CDC ile besle, uygulamadan çift yazma.

**Düşün:** Panel "canlı" olsun deniyor. 1 saniye, 1 dakika ve 1 saat bayatlığın mimarisi ayrı ayrı nasıl olur?
