# 06 — Partitioning

**Architect sorusu:** Bu tabloyu neden bölüyorsun? Doğru cevap çoğunlukla "sorgu hızlansın" değil, **"eski veriyi ucuza atayım ve bakım küçülsün"**.

## Ölçüm: 3M olay, aylık partition

| Sorgu | Düz tablo | Partition |
|---|---|---|
| 1 aylık toplam | 5.137 buffer, 48 ms | 3.827 buffer, 42 ms |
| `id = ?` | **4 buffer** | 37 buffer (12 index'e birden bakar) |
| `id = ? AND ts = ?` | – | 4 buffer |

İyi index'li düz tabloya karşı hız kazancı mütevazı, partition key'i olmayan sorguda **kayıp** var. Asıl kazanç:

| Ocak ayını silmek (268.000 satır) | Süre | WAL | Disk geri geldi mi? |
|---|---|---|---|
| `DELETE` | 181 ms | 48 MB | Hayır, sonrasında VACUUM gerekir |
| `DETACH CONCURRENTLY` + `DROP` | **3 ms** | **30 kB** | Evet, hemen |

1.000 günlük partition'da pruning yapamayan tek bir `count(*)` **1.001 kilit** tuttu. `max_locks_per_transaction` (varsayılan 64) buna göre ayarlanmalı.

## Karar
- Aday: 100 GB'ı geçecek **ve** saklama süresi olan tablo (olay, log, outbox, audit).
- Key: saklama kriterin neyse o (neredeyse hep zaman). PK ve `UNIQUE` bu kolonu içermek zorunda; global tekillik kaybolur.
- Toplam partition sayısını yüzlerde tut. Geleceği önceden aç (`pg_partman`), `DEFAULT` partition'a düşen satıra alarm koy.

## Mevcut tabloyu kesintisiz taşıma (laboratuvarda 2,7M satır)
1. `CHECK (aralık) NOT VALID` → 1 ms
2. `VALIDATE CONSTRAINT` → 233 ms, yazma sürer
3. Tek transaction: rename + partitioned tablo + `ATTACH` → **toplam ~3 ms kilit**

Eski tablo tek büyük partition olur, yeni aylar ayrı açılır.

## Spring tarafı
- `@IdClass`/`@EmbeddedId` ile `(id, ts)` ya da sadece `id`'yi `@Id` yap; ikinci durumda `findById` bütün partition'lara bakar. Sorguya zaman aralığı ekle.

**Düşün:** Siparişler `tenant_id`'ye göre mi, aya göre mi bölünmeli? Tek tenant'ın %40 olduğu bu veride hash partition ne kazandırır?
