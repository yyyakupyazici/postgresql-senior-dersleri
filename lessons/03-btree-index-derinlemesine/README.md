# Ders 03 — B-tree Index Derinlemesine

> ⏱️ Süre: ~30 dk (15 dk okuma + 15 dk demo)  
> 🎯 Hedef: Bir sorguya bakıp **hangi kolonlar, hangi sırayla, hangileri key hangileri INCLUDE** olacak şekilde index tasarlayabilmek ve index-only scan'in neden bazen "index-only" olmadığını açıklayabilmek.

Mid seviye geliştirici "bu kolonlar WHERE'de geçiyor, hepsine index" der. Senior ise üç soru sorar:

1. **Eşitlik** hangi kolonlarda, **aralık/sıralama** hangisinde? Kolon sırası buna göre belirlenir.
2. Sorgu **hangi kolonları döndürüyor**? Hepsi index'te varsa heap'e hiç gitmeyebiliriz.
3. Bu index **yazmaya ne kadar mal oluyor**? Her INSERT/UPDATE her index'e de yazar ve WAL üretir.

---

## 0. Hazırlık

```bash
docker compose up -d
psql -h localhost -U postgres -d dersler -f lessons/03-btree-index-derinlemesine/01-setup.sql
```

`01-setup.sql`, ayrı bir `ders03` şeması altında **1.000.000 satırlık** çok kiracılı (multi-tenant) bir `orders` tablosu kurar: 1000 kiracı, ~200.000 müşteri, `created_at` 2026 boyunca her 30 saniyede bir sipariş. `pageinspect` ve `pg_visibility` extension'larını da açar.

```
   relname   | relpages | reltuples |  size
-------------+----------+-----------+--------
 orders      |    18182 |   1000000 | 142 MB
 orders_pkey |     2745 |   1000000 | 21 MB
```

> Bu dersteki tüm çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.15, `shared_buffers=128MB`, `track_io_timing=on`, 2 CPU) gerçekten çalıştırılarak alındı. Ortamda Docker yoktu; `initdb` + `pg_ctl` ile kurulu PostgreSQL 16 (`wal_level=logical`) kullanıldı. Senin makinende (Docker'daki PostgreSQL 17) süreler farklı çıkar ama plan şekilleri, satır ve buffer sayıları aynı ya da çok yakın olur. Dosyaları **sırayla** çalıştır: `02` → `05`. Demolarda paralel sorguyu kapattım (`max_parallel_workers_per_gather = 0`, sadece oturum için) ki planlar sade olsun.

---

## 1. B-tree'nin anatomisi (`02-btree-ic-yapi.sql`)

PostgreSQL'in B-tree'si (Lehman & Yao varyantı) 8 KB'lık sayfalardan oluşur:

```
                 [metapage: blok 0]  → root = 412, level = 2
                          │
                   [root  (blok 412)]          level 2 : 10 çocuk
                  /    |    ...     \
          [internal] [internal] ...            level 1 : 10 sayfa
           /  |  \
      [leaf]⇄[leaf]⇄[leaf]⇄ ... ⇄[leaf]        level 0 : 2733 sayfa (çift yönlü bağlı liste)
        │
  (anahtar, heap TID) → heap'teki satır
```

```sql
SELECT root, level FROM bt_metap('orders_pkey');
```
```
 root | level
------+-------
  412 |     2
```

**1 milyon satır için ağacın yüksekliği 3** (root + internal + leaf). Bir `WHERE id = ?` araması 3 index sayfası + 1 heap sayfası = **4 buffer** okur. 100 milyon satırda bile bu genelde 4'tür. B-tree'nin "logaritmik" olması pratikte "derinlik neredeyse hiç artmaz" demek.

Sayfa türlerinin dağılımı:

```
 type | pages |  items
------+-------+---------
 l    |  2733 | 1002732      ← leaf: index'in %99,6'sı
 i    |    10 |    2742      ← internal
 r    |     1 |      10      ← root
```

Bir leaf sayfasının içi:

```sql
SELECT itemoffset, ctid, itemlen, data FROM bt_page_items('orders_pkey', 1) LIMIT 5;
```
```
 itemoffset | ctid  | itemlen |          data
------------+-------+---------+-------------------------
          1 | (6,1) |      16 | 6f 01 00 00 00 00 00 00   ← "high key" (367): bu sayfadaki en büyük anahtar sınırı
          2 | (0,1) |      16 | 01 00 00 00 00 00 00 00   ← id=1  → heap blok 0, satır 1
          3 | (0,2) |      16 | 02 00 00 00 00 00 00 00
```

Okuma notları:

- Her index tuple = **anahtar + heap TID** (`ctid`). 8 byte bigint + 8 byte header = 16 byte. Index satırı **görünürlük bilgisi (xmin/xmax) taşımaz**. Bu yüzden normal Index Scan her eşleşme için heap'e gidip "bu satır benim snapshot'ıma görünür mü?" diye bakmak zorunda. (Bölüm 3'ün anahtarı bu.)
- En sağdaki sayfa hariç her leaf sayfasının ilk item'ı **high key**'dir: o sayfanın üst sınırı. Range scan `btpo_next` ile sağa, `Index Scan Backward` `btpo_prev` ile sola yürür. `ORDER BY ... DESC` için ayrı bir DESC index'e çoğu zaman gerek yok.
- `items` toplamı satır sayısından fazla (1.002.732). Aradaki fark high key'ler.

### Deduplication (PG13+)

Düşük kardinaliteli bir kolonda aynı anahtar binlerce kez tekrarlanır. PG13'ten beri B-tree aynı anahtarı bir kez yazıp TID'leri bir "posting list"te tutar:

```
         index         |  size
-----------------------+---------
 orders_status_dedup   | 6896 kB
 orders_status_nodedup | 29 MB      ← deduplicate_items = off
```

**4,3 kat fark.** PG12'den PG13+'a `pg_upgrade` ile geçtiysen eski index'ler dedup'sız kalır; `REINDEX CONCURRENTLY` sonrası küçülür (Ders 06). Not: Dedup boyutu küçültür ama `status` gibi seçiciliği düşük bir kolonu tek başına iyi bir index yapmaz. Ona partial index lazım (Ders 04).

---

## 2. Composite index'te kolon sırası (`03-composite-sira.sql`)

SaaS uygulamasının en sık sorgusu:

```sql
SELECT id, created_at, amount
FROM orders
WHERE tenant_id = 42                                          -- eşitlik
  AND created_at >= '2026-06-01' AND created_at < '2026-07-01' -- aralık
ORDER BY created_at DESC                                       -- sıralama
LIMIT 20;
```

### A) Yanlış sıra: `(created_at, tenant_id)`

```
 Limit (actual time=0.028..0.723 rows=20 loops=1)
   Buffers: shared hit=38 read=75
   ->  Index Scan Backward using orders_created_tenant on orders (actual time=0.028..0.720 rows=20 loops=1)
         Index Cond: ((created_at >= '2026-06-01 ...') AND (created_at < '2026-07-01 ...') AND (tenant_id = 42))
```

Sayım sorgusunda (LIMIT olmadan tüm Haziran):

```
 Aggregate (actual time=3.316..3.317 rows=1 loops=1)
   Buffers: shared hit=75 read=260                              ← 335 sayfa
   ->  Index Only Scan using orders_created_tenant on orders (actual time=0.101..3.298 rows=85 loops=1)
```

`tenant_id = 42` **Index Cond içinde görünüyor ama bu yanıltıcı.** Index önce `created_at`'e göre sıralı. Haziran'daki **86.400 index girdisinin hepsi** (1000 kiracının tamamı) taranıyor ve `tenant_id` her girdide tek tek kontrol ediliyor. 85 satır için 335 sayfa okundu.

### B) Doğru sıra: `(tenant_id, created_at)`

```
 Limit (actual time=0.019..0.047 rows=20 loops=1)
   Buffers: shared hit=21 read=4                                 ← 113 → 25
   ->  Index Scan Backward using orders_tenant_created on orders (actual time=0.018..0.044 rows=20 loops=1)
         Index Cond: ((tenant_id = 42) AND (created_at >= ...) AND (created_at < ...))
```
```
 Aggregate (actual time=0.047..0.048 rows=1 loops=1)
   Buffers: shared hit=5                                         ← 335 → 5
   ->  Index Only Scan using orders_tenant_created on orders (actual time=0.028..0.037 rows=85 loops=1)
```

Index'te `tenant_id = 42` olan girdiler **yan yana** ve kendi içlerinde `created_at`'e göre sıralı. Ağaçtan bir kez inip (42, 2026-07-01) noktasına gidiyor, sola doğru 85 girdi okuyup duruyor. **335 sayfa → 5 sayfa (67 kat).** Ayrıca sıralama bedava: planda `Sort` node'u yok, `LIMIT 20` 20. satırda taramayı bitiriyor.

> **Altın kural (ESR):** **E**quality (eşitlik) kolonları önce → **S**ort kolonu → **R**ange (aralık) kolonu. Sort ve range aynı kolonsa (burada `created_at`) o kolon sona gelir.
>
> "Seçiciliği yüksek kolon önce" kuralı **yanlış bir genellemedir**. Sıralamayı belirleyen şey eşitlik/aralık ayrımıdır. `tenant_id`'nin yalnızca 1000 farklı değeri var, yine de önde olmalı.

### C) Leftmost prefix: baştaki kolon sorguda yoksa

`(tenant_id, created_at)` index'i varken sadece `created_at` ile sorgu:

```
 Aggregate (actual time=29.048..29.049 rows=1 loops=1)
   Buffers: shared hit=5 read=3830 written=1932                ← index'in TAMAMI (3835 sayfa)
   ->  Index Only Scan using orders_tenant_created on orders (actual time=0.023..28.790 rows=2880 loops=1)
         Index Cond: ((created_at >= ...) AND (created_at < ...))
```

Index Cond'da `created_at` var ama **ağaçtan inmek için kullanılamıyor**. 2880 satır için index'in tamamı baştan sona okundu. (`written=1932`: `shared_buffers` küçük olduğu için okunan sayfalar yer açmak üzere kirli sayfaları diske itti. Prod'da bu, bir sorgunun başka sorguların cache'ini çöpe çevirmesi demek.)

- **PG16/17:** Baştaki kolon sorguda yoksa composite index ya hiç kullanılmaz ya da (burada olduğu gibi) baştan sona taranır.
- **PG18:** B-tree **skip scan** geldi. Baştaki kolonun az sayıda farklı değeri varsa planner her değer için ayrı ayrı ağaçtan iner. Bu bir kurtarma mekanizmasıdır, tasarım aracı değil. Baştaki kolon kardinalitesi yüksekse (ör. `customer_id`) skip scan da yardım etmez.

### D) `IN` listesi sıralamayı bozar

```sql
WHERE tenant_id IN (42, 43, 44) ORDER BY created_at DESC LIMIT 20
```
```
 Limit (actual time=9.648..9.652 rows=20 loops=1)
   Buffers: shared hit=1625 read=1192 written=1182
   ->  Sort (actual time=9.646..9.648 rows=20 loops=1)
         Sort Method: top-N heapsort  Memory: 26kB
         ->  Bitmap Heap Scan on orders (actual time=0.677..9.073 rows=3033 loops=1)
               Heap Blocks: exact=2797
```

Üç kiracının satırları index'te üç ayrı bölgede. Birleşik `created_at` sırası index'te yok. PostgreSQL 3 kiracının **3033 satırını tamamen okuyup** (2797 heap sayfası) sıralıyor, sonra 20'sini veriyor. Tek kiracılı sorgu 25 buffer, bu 2817 buffer. "Admin paneli birden çok kiracıyı birlikte listeliyor" gibi ekranlarda bunu bekle. Çözüm genelde ya `UNION ALL` + her kola `LIMIT` (her kol index sırasıyla gelir) ya da veri modelini değiştirmek (Ders 12'de LATERAL ile göreceğiz).

### E) Karışık sıralama yönü

`ORDER BY tenant_id, created_at DESC` için `(tenant_id, created_at)` index'i ile:

```
 Limit
   ->  Incremental Sort
         Sort Key: tenant_id, created_at DESC
         Presorted Key: tenant_id
         ->  Index Scan using orders_tenant_created on orders
```

Index tamamen geriye okunursa iki kolon **birlikte** ters döner: `tenant_id DESC, created_at DESC`. Karışık yön için index'i o yönle tanımla:

```sql
CREATE INDEX ... ON orders (tenant_id, created_at DESC);
```
```
 Limit
   ->  Index Scan using orders_tenant_created_desc on orders
```

### F) Keyset pagination ve tie-breaker

`created_at` tekil değilse sayfalama için `(created_at, id)` çifti gerekir. Index de buna göre `(tenant_id, created_at, id)` olmalı. Örnek projedeki (`examples/03-...`, 300k satır) ölçüm:

```sql
SELECT id, created_at, amount FROM orders
WHERE tenant_id = $1 AND (created_at, id) < ($2, $3)
ORDER BY created_at DESC, id DESC LIMIT 20;
```
```
 Limit (actual time=0.022..0.097 rows=20 loops=1)
   Buffers: shared hit=19
   ->  Index Scan Backward using orders_tenant_created on orders (actual time=0.021..0.093 rows=20 loops=1)
         Index Cond: ((tenant_id = 42) AND (ROW(created_at, id) < ROW('2026-04-13 02:34:00+03', '294068'::bigint)))
```

Row comparison `(a, b) < (x, y)` **tek bir Index Cond** olarak kullanılıyor. `created_at < x OR (created_at = x AND id < y)` şeklinde yazarsan çoğu zaman index'e bu kadar temiz oturmaz. Index'te `id` olmasaydı planda `Incremental Sort` belirirdi. 1000. sayfa da 1. sayfa kadar ucuz. (OFFSET ile farkı Ders 09'da.)

---

## 3. Covering index, index-only scan ve visibility map (`04-covering-index-only.sql`)

"Müşteri sipariş geçmişi" ekranı `customer_id` ile gelir, sadece `created_at, status, amount` gösterir.

### A) Düz index: `(customer_id)`

```
 Bitmap Heap Scan on orders (actual time=0.039..0.064 rows=7 loops=1)
   Heap Blocks: exact=7                          ← 7 satır, 7 FARKLI heap sayfası
   Buffers: shared hit=5 read=5
   ->  Bitmap Index Scan on orders_customer (actual time=0.026..0.026 rows=7 loops=1)
         Buffers: shared read=3
```

Bir müşterinin siparişleri zamana yayılmış ve her biri farklı heap sayfasında. Sorgu 3 index sayfası + 7 heap sayfası okudu. Soğuk cache'te 7 rastgele I/O demek.

### B) Covering index: `(customer_id) INCLUDE (created_at, status, amount)`

```
 Index Only Scan using orders_customer_cov on orders (actual time=0.025..0.027 rows=7 loops=1)
   Index Cond: (customer_id = 4711)
   Heap Fetches: 0                               ← heap'e hiç gidilmedi
   Buffers: shared hit=1 read=3
```

10 buffer → 4 buffer. Asıl fark toplu okumada görünür. 2000 müşteri (~10.000 satır):

```
 Aggregate (actual time=3.745..3.746 rows=1 loops=1)
   Buffers: shared hit=3 read=70                 ← 10.000 satır için 73 sayfa
   ->  Index Only Scan using orders_customer_cov on orders (actual time=0.017..2.215 rows=9968 loops=1)
         Heap Fetches: 0
```

**`INCLUDE` kolonları** sadece leaf sayfalarda durur ve sıralamaya katılmaz. Görevleri tek: sorgunun döndürdüğü kolonları index'ten verebilmek.

### C) `SELECT *` covering index'i öldürür

```sql
SELECT * FROM orders WHERE customer_id = 4711;
```
```
 Bitmap Heap Scan on orders (actual time=0.018..0.028 rows=7 loops=1)
   Heap Blocks: exact=7
   ->  Bitmap Index Scan on orders_customer_cov ...
```

`note` index'te yok, heap'e gitmek zorunlu. **JPA'da entity dönen her repository metodu `SELECT *` demektir.** Bölüm 5'te bunu testle göstereceğiz.

### D) Visibility map: "index-only" scan'in gizli şartı

Hatırla: index tuple'ı görünürlük bilgisi taşımaz. Index-only scan, heap'e gitmemek için **visibility map**'e (VM) bakar. VM, her heap sayfası için 2 bitlik bir haritadır. `all_visible = 1` ise o sayfadaki her satır herkese görünür, heap'e bakmaya gerek yoktur. Bu bitleri **sadece VACUUM** set eder. Sayfadaki herhangi bir satıra yapılan UPDATE/DELETE/INSERT biti düşürür.

```sql
SELECT * FROM pg_visibility_map_summary('orders');   -- önce: 18182 / 18182 sayfa all_visible
UPDATE orders SET status = 'SHIPPED' WHERE id % 37 = 0;   -- satırların sadece %2,7'si
SELECT * FROM pg_visibility_map_summary('orders');
```
```
 all_visible | all_frozen
-------------+------------
           0 |          0        ← %2,7 satır güncellendi, sayfaların %100'ünün biti düştü
```

Her sayfada ~55 satır var. Her 37. satırı güncellemek **her sayfaya dokunmak** demek. Aynı sorgu:

```
 Aggregate (actual time=55.931..55.933 rows=1 loops=1)
   Buffers: shared hit=4023 read=6276 dirtied=6267 written=6275    ← 73 → 10.299 buffer
   ->  Index Only Scan using orders_customer_cov on orders (actual time=0.019..54.318 rows=9968 loops=1)
         Heap Fetches: 10228                                         ← satır sayısından bile fazla!
```

Planda hâlâ **"Index Only Scan"** yazıyor ama 10.228 heap fetch var. **141 kat daha fazla buffer.**

- `Heap Fetches > rows`: UPDATE `status`'u değiştirdi ve `status` index'in INCLUDE'unda. Bu yüzden update HOT olamadı ve index'e yeni girdi eklendi. Eski (ölü) satırları gösteren index girdileri de heap'e gidip "görünmüyor" diye eleniyor.
- `dirtied=6267`: Okuma sorgusu sayfa kirletti. Bunun sebebi heap'e giden okumanın **hint bit** set etmesi (Ders 01). SELECT de WAL ve disk yazısı üretebilir.

```sql
VACUUM orders;
```
```
 all_visible | all_frozen
-------------+------------
       18648 |          0

 Aggregate (actual time=2.036..2.037 rows=1 loops=1)
   Buffers: shared hit=72 read=1 written=1
   ->  Index Only Scan using orders_customer_cov on orders (actual time=0.011..1.175 rows=9968 loops=1)
         Heap Fetches: 0
```

> **Prod dersi:** Index-only scan'in hızı **autovacuum'un ne kadar sık geçtiğine** bağlıdır. Sık güncellenen tabloda covering index tek başına yetmez. Tablo bazında autovacuum'u agresifleştirmen gerekir (`autovacuum_vacuum_scale_factor`, Ders 17). Sadece INSERT alan tablolarda PG13 öncesi autovacuum hiç tetiklenmiyordu ve VM hiç set edilmiyordu. PG13+'ta `autovacuum_vacuum_insert_threshold` var. Planda `Heap Fetches` değerini her zaman oku.

### E) INCLUDE mı, key kolon mu?

```
        index         | size
----------------------+-------
 orders_customer_cov  | 55 MB     ← (customer_id) INCLUDE (created_at, status, amount)
 orders_customer_keys | 55 MB     ← (customer_id, created_at, status, amount)
```

Boyut aynı. PG12+ **suffix truncation** sayesinde internal sayfalara zaten sadece ayırt edici prefix yazılıyor. Fark yetenekte:

```sql
SELECT created_at, amount FROM orders WHERE customer_id = 4711 ORDER BY created_at DESC LIMIT 3;
```
```
-- key kolonlu index:                       -- INCLUDE'lu index:
 Limit                                       Limit
   ->  Index Only Scan Backward                ->  Sort
         using orders_customer_keys                  Sort Key: created_at DESC
                                                     ->  Index Only Scan using orders_customer_cov
```

| | Key kolon | INCLUDE kolonu |
|---|---|---|
| WHERE'de aralık/eşitlik için ağaçtan inme | ✅ | ❌ (sadece filtre) |
| ORDER BY'ı karşılama | ✅ | ❌ |
| UNIQUE kontrolüne katılır | ✅ | ❌ |
| B-tree operatör sınıfı gerekir mi | Evet | Hayır (ör. `jsonb`, `point` bile olabilir) |
| Internal sayfalara yazılır | Gerekirse (truncation) | Asla |

**Kural:** Filtreleme veya sıralamada kullanılan kolon key olur. Sadece SELECT listesinde olan kolon INCLUDE olur. UNIQUE constraint'e "fazladan" kolon taşımak için de INCLUDE kullanılır:

```sql
CREATE UNIQUE INDEX orders_id_cov ON orders (id) INCLUDE (tenant_id);   -- tekillik sadece id'de
-- SELECT tenant_id FROM orders WHERE id = 123;  →  Index Only Scan using orders_id_cov
```

---

## 4. Anti-patternler, ölçerek (`05-anti-patternler.sql`)

### 4.1 Tip uyumsuzluğu index'i devre dışı bırakır

```sql
SELECT count(*) FROM orders WHERE customer_id = 4711.0;   -- int kolon, numeric sabit
```
```
 Seq Scan on orders (actual time=4.427..150.975 rows=7 loops=1)
   Filter: ((customer_id)::numeric = 4711.0)            ← KOLON cast edildi
   Rows Removed by Filter: 999993
   Buffers: shared hit=9262 read=9386                   ← 18.648 sayfa, 151 ms
```
`= 4711` ile: `Index Only Scan`, **4 buffer, 0,05 ms**. Java tarafında `BigDecimal`/`numeric` parametreyi `int`/`bigint` kolona bağlamak tam olarak budur. (`int` ↔ `bigint` sorun değil, aynı operatör ailesindeler.)

### 4.2 Prefix duplicate index

`(tenant_id)` index'i, `(tenant_id, created_at)` varken gereksizdir. Composite index'in solundaki prefix her şeyi karşılar. Tespit sorgusu:

```
 gereksiz_olabilir |       kapsayan        | bosa_giden
-------------------+-----------------------+------------
 orders_tenant     | orders_tenant_created | 7104 kB
```

Silmeden önce kontrol et: unique mi (constraint taşıyor mu), FK'yi destekleyen tek index mi, `pg_stat_user_indexes.idx_scan` ne diyor? (Detaylı tespit ve güvenli silme Ders 06'da.)

### 4.3 Her index bir yazma maliyetidir

Aynı 100.000 satırı iki tabloya INSERT ettim. Biri sadece PK'lı, diğeri PK + 4 index'li:

```
 wal_1_index | wal_5_index
-------------+-------------
 22 MB       | 57 MB
```

**WAL 2,6 kat arttı.** Daha fazla WAL; replikasyon gecikmesi, backup boyutu, Debezium'un okuyacağı hacim ve checkpoint baskısı demek (Ders 22, 24, 27).

### 4.4 Sık güncellenen kolonu index'e (INCLUDE dahil) koymak HOT'u öldürür

```sql
-- hot_demo: fillfactor=90, index (customer_id) INCLUDE (status)
UPDATE hot_demo SET last_seen = now() WHERE id % 10 = 0;   -- index'te olmayan kolon
UPDATE hot_demo SET status = 'PAID'  WHERE id % 10 = 5;    -- INCLUDE'daki kolon
```
```
 n_tup_upd | n_tup_hot_upd
-----------+---------------
     20000 |         10000      ← index'teki kolonu değiştiren 10.000 update'in hiçbiri HOT değil
```

HOT (Heap-Only Tuple, Ders 01), güncellenen kolonların **hiçbiri hiçbir index'te değilse** çalışır. INCLUDE kolonu da index'tedir. Her non-HOT update **tablodaki her index'e** yeni girdi yazar, index'leri şişirir, VM bitini düşürür. "Status ekranı hızlansın" diye `status`'u INCLUDE'a eklemek, saniyede 500 status update'i olan bir tabloda bütün index'leri şişirebilir.

### 4.5 Diğer sık hatalar

- **Her kolona ayrı tek kolonlu index.** Planner bunları BitmapAnd ile birleştirebilir ama bu, doğru bir composite index'in yanında hep pahalı kalır ve sıralama vermez.
- **ORDER BY ile index sırasının uyuşmaması.** `ORDER BY created_at DESC, id DESC` var ama index'te `id` yok → `Incremental Sort`.
- **`LIKE '%abc'`, `lower(email) = ?`, `created_at::date = ?`** gibi kolona fonksiyon/cast uygulanan sorgular normal B-tree'yi kullanamaz → expression index (Ders 04), ya da sorguyu aralığa çevir: `created_at >= d AND created_at < d + 1`.
- **Index-only scan beklerken `Heap Fetches`'a bakmamak.** Tablo sık güncelleniyorsa "Index Only Scan" yazısı sizi kandırır.
- **Prod'da `CREATE INDEX` (CONCURRENTLY olmadan).** Tabloya `SHARE` lock alır, index bitene kadar tüm INSERT/UPDATE/DELETE bekler. 100 GB'lık tabloda bu dakikalarca kesinti demek.

---

## 5. Spring Boot tarafı (`examples/03-btree-index-derinlemesine`)

### 5.1 Index'leri JPA değil Flyway yönetir, CONCURRENTLY ile

`@Table(indexes = @Index(...))` sadece `ddl-auto` ile çalışır. Kolon sırası, `INCLUDE`, `DESC`, `CONCURRENTLY`, partial index ifade edemez. Prod'da index = Flyway migration:

```sql
-- V2__orders_indexes.sql   (+ V2__orders_indexes.sql.conf: executeInTransaction=false)
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_tenant_created
    ON orders (tenant_id, created_at, id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_customer_cov
    ON orders (customer_id) INCLUDE (created_at, status, amount);
```

Üç tuzak:

1. **CONCURRENTLY transaction içinde çalışmaz.** Flyway PostgreSQL'de bu ifadeyi görünce script'i transaction dışında çalıştırır. `.sql.conf` ile bunu açıkça belirtmek okunurluğu artırır. Aynı dosyaya transactional DDL/DML **koyma**.
2. **Flyway'in advisory lock'u.** Flyway varsayılan olarak *transaction seviyesinde* advisory lock alır. Bu, başka bir bağlantıda açık bir transaction demektir. `CREATE INDEX CONCURRENTLY` ise önce açık transaction'ların bitmesini bekler ve deploy asılı kalabilir. Session seviyesindeki kilide geçmek gerekir:

   ```java
   @Bean
   FlywayConfigurationCustomizer sessionLevelLockForConcurrentIndexes() {
       return c -> c.configuration(Map.of("flyway.postgresql.transactional.lock", "false"));
   }
   ```
3. **Yarıda kalan CONCURRENTLY, `INVALID` bir index bırakır.** Index yazma maliyeti üretir ama okumada kullanılmaz. `IF NOT EXISTS` onu "var" sayar ve tekrar oluşturmaz! Deploy sonrası kontrol et: `SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;` Varsa `DROP INDEX CONCURRENTLY` yapıp yeniden oluştur.

### 5.2 Projection = covering index'in Java tarafı

```java
public interface OrderRepository extends JpaRepository<Order, Long> {
    List<Order> findByCustomerId(Integer customerId);                 // SELECT tüm kolonlar → heap
    List<OrderSummary> findSummariesByCustomerId(Integer customerId); // SELECT created_at, status, amount
}
public record OrderSummary(OffsetDateTime createdAt, String status, BigDecimal amount) {}
```

Hibernate'ın ürettiği SQL'leri (`StatementInspector` ile yakalanmış hâliyle) aynı veride EXPLAIN ettim:

```
-- DTO projection: select o1_0.created_at,o1_0.status,o1_0.amount from orders o1_0 where o1_0.customer_id=$1
 Index Only Scan using orders_customer_cov on orders o1_0 (actual time=0.029..0.031 rows=7 loops=1)
   Heap Fetches: 0
   Buffers: shared hit=4

-- Entity: select o1_0.id,o1_0.amount,...,o1_0.note,... from orders o1_0 where o1_0.customer_id=$1
 Bitmap Heap Scan on orders o1_0 (actual time=0.021..0.049 rows=7 loops=1)
   Heap Blocks: exact=7
   Buffers: shared hit=10
```

**Covering index ile projection birlikte tasarlanır.** INCLUDE listesi = DTO'nun alanları. Biri değişirse diğeri de değişmeli. Bunu unutmamak için örnek projede **plan regresyon testi** var: repository metodunu çağır → Hibernate SQL'ini yakala → `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` → "Index Only Scan ve Heap Fetches = 0" assert et. Biri DTO'ya alan ekleyip index'i unutursa CI kırılır.

### 5.3 Keyset pagination: JdbcTemplate

```java
public static final String NEXT_PAGE_SQL = """
        SELECT id, created_at, amount FROM orders
        WHERE tenant_id = ?
          AND (created_at, id) < (?, ?)
        ORDER BY created_at DESC, id DESC
        LIMIT ?""";
```

Spring Data'nın `Pageable` + `Page<T>`'si OFFSET ve ek bir `count(*)` sorgusu üretir. Akış ekranlarında `Window<T>` / `ScrollPosition.keyset()` (Spring Data 3.1+) ya da yukarıdaki gibi açık SQL kullan. Her iki durumda da index sırası = `ORDER BY` sırası olmalı.

### 5.4 Parametre tipleri

Entity/DTO alan tipi kolon tipiyle aynı olsun: `int` ↔ `Integer`, `bigint` ↔ `Long`, `numeric` ↔ `BigDecimal`. `@Query` ile native sorguda `BigDecimal` bir ID parametresi Bölüm 4.1'deki Seq Scan'i üretir.

### 5.5 Örnek projenin durumu (dürüst not)

> ⚠️ Bu ders hazırlanırken çalışma ortamımda **Maven Central'a erişim kapalıydı** (proxy 403) ve **Docker yoktu**. Bu yüzden `mvn -q verify` **çalıştırılamadı**. Yapabildiklerim:
> (1) Flyway migration'larını (CONCURRENTLY dahil) PostgreSQL 16.15'te çalıştırdım; index'ler `indisvalid = t` çıktı. Testlerin seed verisini (300k satır) yükleyip testlerdeki tüm sorguları (keyset ilk/sonraki sayfa, Hibernate 6 tarzı DTO ve entity SQL'i, UPDATE → VACUUM senaryosu) `EXPLAIN (ANALYZE, BUFFERS)` ile çalıştırdım. Assertion eşikleri tuttu: ilk sayfa 21, sonraki sayfa 19 buffer (< 40); DTO sorgusu Index Only Scan, 0 heap fetch; UPDATE sonrası 10.438 buffer / 10.342 heap fetch, VACUUM sonrası 98 buffer / 0 heap fetch.
> (2) Java kaynakları bağımlılıklar olmadan derlenemediği için sadece sözdizimi kontrolünden geçti.
>
> Kendi makinende `cd examples/03-btree-index-derinlemesine && mvn -q verify` çalıştır. Kırmızı çıkarsa bir sonraki derste birlikte düzeltelim.

---

## 6. Prod kontrol listesi

- [ ] Her kritik sorgu için index tasarımı **eşitlik → sıralama → aralık** sırasıyla mı yapıldı?
- [ ] `ORDER BY ... LIMIT` sorgularının planında `Sort` / `Incremental Sort` yok mu? Keyset tie-breaker (`id`) index'te mi?
- [ ] Covering index'ler gerçekten `Index Only Scan` + `Heap Fetches ≈ 0` veriyor mu? Vermiyorsa tablonun autovacuum ayarları gözden geçirildi mi?
- [ ] INCLUDE'a ya da key'e **sık güncellenen** kolon konmadı mı? `pg_stat_user_tables.n_tup_hot_upd / n_tup_upd` oranı izleniyor mu?
- [ ] Prefix duplicate index'ler temizlendi mi? (`(a)` ve `(a, b)` birlikte gereksiz.)
- [ ] Prod'da index **sadece `CREATE INDEX CONCURRENTLY`** ile ekleniyor mu? Migration ayrı dosyada, transaction dışında mı? Flyway `postgresql.transactional.lock=false` mu?
- [ ] Deploy sonrası `pg_index.indisvalid = false` olan index kalmadı mı?
- [ ] Yeni index'in yazma maliyeti (WAL, replikasyon/CDC hacmi) düşünüldü mü? Yazma ağırlıklı tablolarda index sayısı bilinçli tutuluyor mu?
- [ ] Repository metotları entity yerine projection dönebiliyorsa dönüyor mu? Kritik sorgular için plan regresyon testi var mı?
- [ ] Java parametre tipleri kolon tipleriyle aynı mı (`BigDecimal` → `int` kolon yok)?

---

## 7. Mini quiz

1. `WHERE status = ? AND created_at > ? ORDER BY created_at` sorgusu için `(created_at, status)` mı, `(status, created_at)` mı? Neden? `status`'un sadece 4 farklı değeri olması kararı değiştirir mi?
2. Planda `Index Only Scan ... Heap Fetches: 48210` görüyorsun. Bu ne anlama gelir, kalıcı çözüm nedir?
3. `(customer_id) INCLUDE (created_at)` ile `(customer_id, created_at)` arasındaki iki somut fark nedir? Boyut farkı neden pratikte yoktur?
4. Flyway ile `CREATE INDEX CONCURRENTLY` deploy'u 40 dakikadır bitmiyor ve `pg_stat_activity`'de index oluşturan oturum `wait_event_type = Lock`, `wait_event = virtualxid` gösteriyor. En olası iki sebep nedir?
5. 1 milyon satırlık tabloda PK araması kaç buffer okur? 1 milyar satırda yaklaşık kaç olur?

### Alıştırma

`ders03.orders` üzerinde şu iki sorgu prod'da sık çalışıyor:

```sql
-- (Q1) Kiracının belirli bir statüdeki son 50 siparişi
SELECT id, created_at, amount FROM orders
WHERE tenant_id = $1 AND status = $2
ORDER BY created_at DESC LIMIT 50;

-- (Q2) Kiracının bir gündeki toplam cirosu
SELECT sum(amount) FROM orders
WHERE tenant_id = $1 AND created_at >= $2 AND created_at < $2 + interval '1 day';
```

1. Mevcut `orders_tenant_created (tenant_id, created_at)` index'iyle iki sorgunun planını ve buffer sayısını ölç (`tenant_id = 42, status = 'PENDING'`).
2. İki sorguyu da Sort'suz ve (Q2 için) `Heap Fetches: 0` ile karşılayacak **en az sayıda** index tasarla. Önce/sonra buffer sayılarını yaz.
3. Tasarımının `status` UPDATE'lerine (HOT) etkisini tartış.

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. **`(status, created_at)`**. `status` eşitlik, `created_at` hem aralık hem sıralama kolonu. `(status, created_at)` ile ağaçtan `(status=X, created_at > T)` noktasına inilir ve sıralı okunur. `(created_at, status)` ile `created_at > T` aralığındaki tüm statüler taranır, `status` girdi girdi filtrelenir. Kardinalitenin 4 olması kararı **değiştirmez**. Sıralamayı belirleyen eşitlik/aralık ayrımıdır, "seçici kolon önce" değil. (Ama `status = 'DELIVERED'` satırların %90'ıysa o değer için planner zaten seq scan seçebilir. Nadir statüler için partial index daha iyi olur, Ders 04.)
2. Index-only scan, visibility map'te all-visible olmayan sayfalar için heap'e gidiyor. Tablo sık güncelleniyor ve VACUUM yetişmiyor. Hemen `VACUUM tablo` düzeltir. Kalıcı çözüm, o tablo için autovacuum'u agresifleştirmektir (`ALTER TABLE ... SET (autovacuum_vacuum_scale_factor = 0.01, ...)`). INCLUDE'daki kolon sık güncelleniyorsa onu index'ten çıkarmayı düşün, çünkü non-HOT update'ler ölü index girdisi bırakıp fetch sayısını artırır.
3. (a) Key versiyonu `ORDER BY created_at` ve `created_at` üzerinde aralık aramasını ağaçtan inerek karşılar, INCLUDE versiyonu karşılayamaz (Sort gerekir, aralık sadece filtredir). (b) UNIQUE index'te INCLUDE kolonları tekillik kontrolüne katılmaz. Ayrıca INCLUDE kolonunun B-tree operatör sınıfı olması gerekmez. Boyut farkı pratikte yoktur, çünkü index'in %99+'ı leaf sayfalarıdır ve leaf'te her iki kolon da tam tutulur. PG12+ suffix truncation, internal sayfalara zaten sadece ayırt edici prefix'i yazar.
4. CONCURRENTLY, başlangıçta ve fazlar arasında, kendisinden eski snapshot'ı olan **tüm transaction'ların bitmesini** bekler (`virtualxid`). (a) Flyway'in kendi transaction seviyesindeki advisory lock'u açık bir transaction tutuyordur (`flyway.postgresql.transactional.lock=false` ile çözülür). (b) Uygulamada ya da bir raporlama aracında uzun süredir açık bir transaction vardır (`idle in transaction` ya da uzun bir sorgu). `pg_stat_activity`'de `xact_start`'ı en eski olanı bul.
5. Ağacın yüksekliği 3 olduğu için 3 index sayfası + 1 heap sayfası = **4 buffer** okur. 1 milyarda B-tree yüksekliği tipik olarak 4 olur (bigint için bir sayfaya ~360 leaf girdisi, internal sayfada yüzlerce çocuk sığar), yani **~5 buffer**. Asıl fark, internal sayfaların hep cache'te olmasıdır. Leaf ve heap sayfasının cache'te olup olmaması önemlidir.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden)</b></summary>

Ölçüm için önce `01` → `05` dosyaları sırayla çalıştırıldı. Sonra:

**Mevcut index'le** (`tenant_id = 42`; 04'teki UPDATE'ten sonra bu kiracının 1005 siparişinden 8'i PENDING):

```
-- Q1
 Limit (actual time=42.638..42.643 rows=8 loops=1)
   Buffers: shared hit=108 read=875                          ← 983 buffer
   ->  Sort
         ->  Bitmap Heap Scan on orders
               Filter: (status = 'PENDING'::text)
               Rows Removed by Filter: 997                   ← kiracının tüm satırları okunup atıldı
               Heap Blocks: exact=974
               ->  Bitmap Index Scan on orders_tenant_created
                     Index Cond: (tenant_id = 42)
-- Q2
 Aggregate (actual time=0.020..0.021 rows=1 loops=1)
   Buffers: shared hit=5
   ->  Index Scan using orders_tenant_created on orders (rows=3)   ← amount için heap'e gidiyor
```

**Tasarım (tek index ile ikisi birden mümkün değil):**

```sql
-- Q1: eşitlik (tenant_id, status) → sıralama (created_at)
CREATE INDEX CONCURRENTLY orders_tenant_status_created
    ON orders (tenant_id, status, created_at);
-- Q2: eşitlik (tenant_id) → aralık (created_at), amount INCLUDE → index-only.
-- Eski (tenant_id, created_at) artık bunun prefix'i, silinir.
CREATE INDEX CONCURRENTLY orders_tenant_created_cov
    ON orders (tenant_id, created_at) INCLUDE (amount);
DROP INDEX CONCURRENTLY orders_tenant_created;
VACUUM ANALYZE orders;
```

**Sonra:**

```
-- Q1
 Limit (actual time=0.048..0.050 rows=8 loops=1)
   Buffers: shared hit=8 read=3                              ← 983 → 11 buffer
   ->  Sort (rows=8)
         ->  Bitmap Heap Scan on orders
               Heap Blocks: exact=8
               ->  Bitmap Index Scan on orders_tenant_status_created
                     Index Cond: ((tenant_id = 42) AND (status = 'PENDING'::text))
-- Q2
 Aggregate (actual time=0.050..0.050 rows=1 loops=1)
   Buffers: shared hit=1 read=3                              ← 5 → 4 buffer, heap'e hiç gidilmiyor
   ->  Index Only Scan using orders_tenant_created_cov on orders (rows=3)
         Heap Fetches: 0
```

Q1'de hâlâ `Sort` var. Bu yanlış değil: sadece 8 satır döneceği için planner bitmap + 8 satırlık quicksort'u sıralı index taramasından ucuz buldu. Kiracının binlerce PENDING siparişi olsaydı aynı index ile `Index Scan Backward` + `Limit` seçilirdi ve Sort kalkardı. Önemli olan, index'in o seçeneği **mümkün kılması**. Q2'de kazanç küçük görünüyor (5 → 4) ama farkı heap'e hiç gitmemek yaratır: soğuk cache'te 3 rastgele I/O yok olur, gün aralığı genişledikçe fark satır sayısıyla birlikte büyür.

**HOT etkisi:** `status` artık bir index'in **key** kolonu. Status'u değiştiren her UPDATE non-HOT olur ve tablonun **tüm** index'lerine (PK, cov, ...) yeni girdi yazar. Bu bedel kaçınılmaz: `status`'a göre filtreleyen herhangi bir index (partial index'in `WHERE status IN (...)` koşulu dahil) status güncellemelerinde HOT'u kapatır. Yapabileceğin şey bedeli küçültmektir. Q1 sadece nadir statüler için soruluyorsa `(tenant_id, created_at) WHERE status IN ('PENDING','FAILED')` gibi bir **partial index** çok daha küçük olur ve çoğunluk statüler (DELIVERED) ona hiç girmez (Ders 04). Status geçişleri saniyede yüzlerce ise bu trade-off'u `n_tup_hot_upd / n_tup_upd` oranı ve index boyutu büyümesiyle ölçerek ver. `fillfactor`'ı düşürmek HOT için sayfada yer açar ama index'teki bir kolon değişiyorsa HOT'u kurtarmaz.

</details>

---

⬅️ [Ders 02](../02-explain-analyze-buffers/README.md) · ➡️ Ders 04: Partial, expression ve unique index'ler
