# 02 — Sorgu ve index tasarımı

**Architect sorusu:** Bu ekranın sorgusu hangi index ile, kaç buffer okuyarak çalışacak ve o index'in yazma bedelini kim ödeyecek?

## Ölçüm: "tenant 7'nin ödenmiş son 20 siparişi", 1M satır

| Index | Buffer | Süre | Boyut |
|---|---|---|---|
| Yok | 15.455 | 57,2 ms | – |
| `(created_at)` | 1.112 | 6,8 ms | 21 MB |
| `(tenant_id, created_at)` | 246 | 0,17 ms | 30 MB |
| `(tenant_id, status, created_at DESC)` | 24 | 0,02 ms | 39 MB |
| `+ INCLUDE (id, total)` | **4** | 0,01 ms | **56 MB** |

Son iki adımda süre farkı ölçülemeyecek kadar küçük, boyut ise %40 büyük. **En hızlı index her zaman doğru index değildir**: 24 buffer çoğu ekran için yeter.

| Deneme | Önce | Sonra |
|---|---|---|
| `OFFSET 300000` → keyset | 13.018 buffer, 58 ms | **4 buffer, 0,02 ms** |
| `created_at::date = ...` → aralık | 2.738 buffer, 55 ms | 12 buffer, 0,34 ms |
| `(status, created_at)` → `WHERE status = 'NEW'` partial | 37 MB | **128 kB** |
| `row_number()` → `LATERAL ... LIMIT 1` | 9.876 buffer, 10 ms | 4.005 buffer, 2 ms |
| `count(*)` → "1000+ var mı?" | 72,6 ms | 0,2 ms |

`NOT IN` listesinde tek bir `NULL` varsa sonuç **0 satır** (beklenen 99.999). Hep `NOT EXISTS` yaz.

## Karar
1. Kolon sırası: **eşitlik → sıralama → aralık**.
2. Liste ekranı: keyset. Sayfa numarası şartsa derinliği sınırla (ör. ilk 100 sayfa).
3. Kuyruk benzeri durumlar (`NEW`, `FAILED`): partial index.
4. Toplam sayı: gerçekten gerekli mi? "1000+" çoğu ekranda yeter.

## Spring tarafı
- Spring Data'da `Page` her istekte `count(*)` atar; `Slice` ya da `ScrollPosition.keyset()` kullan.
- N+1'i testte yakala: sorgu sayısını say (datasource-proxy ya da Hibernate statistics).
- Keyset örneği: [`Siparisler.listele`](../../kod/src/main/java/dev/yakup/architect/Siparisler.java).

**Düşün:** Aynı tabloda 6 farklı filtre kombinasyonu isteyen bir backoffice ekranı geldi. 6 composite index mi, az sayıda index + `BitmapAnd` mi, ayrı arama modeli mi?

Detay: [Ders 02](../../../lessons/02-explain-analyze-buffers/README.md), [03](../../../lessons/03-btree-index-derinlemesine/README.md), [04](../../../lessons/04-partial-expression-unique-index/README.md), [05](../../../lessons/05-gin-gist-brin-hash/README.md), [06](../../../lessons/06-index-bakimi-bloat-concurrently/README.md)
