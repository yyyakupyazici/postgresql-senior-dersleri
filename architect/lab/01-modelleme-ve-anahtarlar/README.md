# 01 — Modelleme ve anahtarlar

**Architect sorusu:** Bugün 5 dakikada verdiğin hangi karar, 2 yıl sonra 3 aylık projeye dönüşür? Anahtar tipi, kolon tipi ve veritabanında tutulmayan kurallar.

## Ölçüm

| 1M satır | INSERT süresi | PK index'i | Dolu tabloya +20.000 satırın WAL'ı |
|---|---|---|---|
| `bigint identity` | 1,2 sn | 21 MB | 2,7 MB |
| UUID v4 (rastgele) | **3,1 sn** | 37 MB | **30 MB** |
| UUID v7 (zaman sıralı) | 1,4 sn | 30 MB | 3,1 MB |

v4 her satırı index'in rastgele bir sayfasına yazar. Checkpoint'ten sonra dokunulan her sayfa WAL'a **tam sayfa** olarak girer, yani v4 burada 10 kat WAL demek. O WAL replikaya, arşive ve Debezium slot'una da gider.

| Deneme | Sonuç |
|---|---|
| Parent'tan 50 satır silmek, FK kolonu index'siz | 1.986 ms |
| Aynısı, index'li | **0,8 ms** |
| Karışık kolon sırası / genişten dara sıralı, 1M satır | 73 MB / **57 MB** |

## Karar

| Anahtar | Ne zaman |
|---|---|
| `bigint identity` | Tek veritabanı, ID'yi DB üretiyor. Varsayılan. |
| UUID v7 | ID'yi birden çok servis/istemci üretiyor ya da veriler ileride birleşecek. PG18+'ta yerleşik `uuidv7()`. Oluşturma zamanını sızdırdığını unutma. |
| UUID v4 | Tahmin edilemezlik şart (paylaşım linki). PK değil, ayrı `UNIQUE` kolon yap. |
| Natural key (e-posta, TCKN, SKU) | PK yapma; değişir. `UNIQUE` yap. |
| Composite `(tenant_id, ...)` | Çok kiracılı sistemde index ve ileride shard anahtarı. |

**Kuralı veritabanına koy:** `CHECK`, `UNIQUE` (PG15+ `NULLS NOT DISTINCT`), FK, `EXCLUDE`. Java'daki kontrol iki pod arasında yarışır, constraint yarışmaz.

## Spring tarafı
- Hibernate'te `GenerationType.IDENTITY` JDBC batch insert'i kapatır. Toplu yazan entity'de `SEQUENCE` + `allocationSize` kullan.
- ID'yi uygulamada üretirsen `save()` önce SELECT atar; `Persistable.isNew()` uygula.

## Tuzaklar
- `serial`/`int` PK 2,1 milyarda dolar. Laboratuvarın 5. bölümündeki sorguyu alarma bağla (%70 uyarı).
- İndeks'siz FK avı sorgusu bu platformda üç FK buldu. Hepsi index istemez: parent'tan hiç silinmiyorsa ve o kolonla arama yoksa gerekmez.

**Düşün:** `orders.total` kalemlerin toplamından hesaplanabilir. Saklamak denormalizasyon mu, yoksa "o günkü fiyat" bir iş gerçeği mi?
