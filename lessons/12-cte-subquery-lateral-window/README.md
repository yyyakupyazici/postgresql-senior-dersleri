# Ders 12 — CTE, subquery, LATERAL ve window function performansı

> ⏱️ Süre: ~30 dk (20 dk okuma + 10 dk demo)  
> 🎯 Hedef: Aynı soruyu dört farklı SQL şekliyle yazabildiğinde planner'ın her birini **nasıl** çalıştırdığını plandan okumak. CTE'nin ne zaman "optimizasyon duvarı" olduğunu, `SubPlan`'ın ne zaman satır başına çalıştığını, `NOT IN`'in neden hem yanlış hem yavaş olabildiğini ve "grup başına top-N" için LATERAL ile window function arasında doğru seçimi yapmayı öğrenmek.

Bu dört yapı SQL'i okunur kılar. Ama planner açısından **aynı şey değiller**:

| Yapı | Planner ne görür | Tipik tuzak |
|---|---|---|
| `WITH x AS (...)` | PG12+: tek referanslıysa içine eritir (inline). Değilse **ayrı bir adımda materialize eder** | İki kez kullanılan CTE'ye dış filtre inmez, index kullanılmaz |
| `(SELECT ...)` SELECT listesinde | `SubPlan`: dış sorgunun **her satırı için** bir kez çalışır | 100k satır × 2 subquery = 200k index araması |
| `IN / EXISTS / NOT EXISTS` | Semi join / anti join: normal join algoritmaları | `NOT IN` anti join'e **çevrilemez** |
| `JOIN LATERAL (... LIMIT n)` | Dış satır başına parametreli bir alt plan (nested loop) | Bütün tabloda çalıştırınca nested loop pahalılaşır |
| `row_number() OVER (...)` | Girdiyi `PARTITION BY + ORDER BY` sırasına sokan Sort (ya da index) + `WindowAgg` | Top-N için bile **bütün** girdi okunur ve sıralanır |

**Prod'da ne patlar?**

- "Okunur olsun diye" sorgu bir CTE'ye alınıyor ve CTE iki yerde kullanılıyor. PG12+ bu CTE'yi **materialize** eder: 164k satır diske yazılır, her referans onu baştan tarar. 0,07 ms'lik sorgu **156 ms** olur (2.2).
- Panel sorgusunda SELECT listesinde iki correlated subquery var ve ikisi de o CTE'yi okuyor. Sonuç **7,1 sn** ve **7,5 GB temp okuma**. Aynı sonucu veren LATERAL sürüm **11–18 ms** (alıştırma).
- Kara liste tablosuna biri `customer_id` girmeden kayıt atıyor. `NOT IN (SELECT customer_id ...)` artık **hiç satır döndürmüyor**: kampanya kimseye gitmiyor, hata da yok (4.3).
- "Hiç sipariş vermemiş müşteriler" raporu `NOT IN` ile yazılmış. Liste `work_mem`'e sığmadığı için hash'lenemiyor, sorgu 100k × 2M karşılaştırma yapıyor ve **20 sn'de bile bitmiyor**. `NOT EXISTS` ile **146 ms** (4.4).
- Bozuk veride (A'nın ebeveyni B, B'nin ebeveyni A) recursive CTE sonsuz döngüye giriyor ve `statement_timeout` yoksa bağlantıyı sonsuza kadar tutuyor (3.3).
- "Her müşterinin son siparişi" `DISTINCT ON` ile yazılmış: **2,5 sn**. `LATERAL ... LIMIT 1` ile **0,3 sn** (5.3).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/12-cte-subquery-lateral-window
psql -h localhost -U postgres -d dersler -f 01-setup.sql            # ~25 sn
psql -h localhost -U postgres -d dersler -f 02-cte.sql
psql -h localhost -U postgres -d dersler -f 03-cte-yazma-recursive.sql
psql -h localhost -U postgres -d dersler -f 04-subquery.sql         # S7 bilerek 20 sn timeout'a düşer
psql -h localhost -U postgres -d dersler -f 05-lateral-topn.sql
psql -h localhost -U postgres -d dersler -f 06-window.sql
# alıştırma: 07-alistirma.sql (~7 sn), çözüm: 08-alistirma-cozum.sql
```

| Tablo | Satır | Not |
|---|---|---|
| `ders12.customers` | 100.000 | 7 bölge; her 10. müşteri `kobi`, her 50. `kurumsal` (`region='ege' AND segment='kurumsal'` = 286 müşteri) |
| `ders12.orders` | 2.000.000 (286 MB) | Son 365 gün, müşteri başına ~20 sipariş, tabloya dağınık. Index'ler: `(customer_id, created_at DESC)`, `(created_at)` |
| `ders12.categories` | 4.700 | 7 seviyeli ağaç, her düğümün 4 çocuğu |
| `ders12.blocked_customers` | 2.000 | `customer_id` bilerek NULL'lanabilir |

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `shared_buffers=128MB`, `work_mem=4MB`, `track_io_timing=on`, `max_parallel_workers_per_gather=0`) gerçekten çalıştırılarak alındı; okunurluk için kısalttım. Docker olmadığı için `postgres:17` imajını kullanamadım, `initdb` ile kurduğum PG 16'yı kullandım. Bu dersteki davranışlar (CTE inline kuralları, `Run Condition`, `CYCLE`) PG 17'de aynı. Veri `random()` ile üretiliyor, süreler %10–30 oynar; plan şekilleri ve buffer büyüklükleri sabittir.

---

## 1. Zihin modeli: planner "yazdığın şekli" ne kadar değiştirebilir?

Planner join'leri serbestçe yeniden sıralar, filtreleri aşağı iter, subquery'leri düzleştirir. Ama **bazı sınırlar anlamı korumak için zorunlu**. Bu derste o sınırları arıyoruz:

1. **Materialize edilen CTE** bir sınırdır: dış filtre içeri inmez, CTE'nin sonucu bir "geçici tablo" gibi taranır (`CTE Scan`).
2. **SELECT listesindeki correlated subquery** çoğu zaman join'e çevrilmez: `SubPlan` olarak satır başına çalışır.
3. **`NOT IN`** NULL semantiği yüzünden anti join'e çevrilemez.
4. **Window function** sonucuna konan filtre, partition kolonu değilse window'un altına inemez.
5. **`LIMIT`'li subquery** düzleştirilemez. LATERAL'ı hızlı yapan şey de tam olarak budur: dış satır başına "ilk N"i index'ten okur ve durur.

Planda aradığın kelimeler: `CTE Scan`, `SubPlan N` / `hashed SubPlan N`, `InitPlan`, `Semi Join` / `Anti Join`, `WindowAgg` + `Run Condition`, `Sort Method: external merge`, ve en önemlisi `loops=`.

---

## 2. CTE: inline mı, materialize mı? (`02-cte.sql`)

PG12'den beri kural şu. Bir CTE **üç koşulun hepsini** sağlıyorsa üst sorguya eritilir (inline):

- recursive değil,
- yan etkisi yok (`INSERT/UPDATE/DELETE` yok, `volatile` fonksiyon yok: `random()`, `nextval()`, `clock_timestamp()`...),
- sorguda **tek bir kez** referanslanıyor.

Biri bile sağlanmıyorsa CTE **bir kez hesaplanır, sonucu saklanır** (önce `work_mem`'de, sığmazsa temp dosyada). Her referans bu saklanmış sonucu `CTE Scan` ile baştan sona okur. Kuralı sorgu bazında ezmek için `AS MATERIALIZED` / `AS NOT MATERIALIZED` var.

> ⚠️ PG11 ve öncesinde **bütün** CTE'ler materialize edilirdi ("optimization fence"). Eski bir blog yazısında "CTE yavaştır" ya da "planner'ı zorlamak için CTE kullan" görürsen bu yüzdendir. PG12'ye geçen ekiplerde bazı sorgular hızlandı, eskiden duvara güvenen birkaç sorgu da yavaşladı.

### 2.1 Tek referans: inline (C1)

```sql
WITH recent AS (SELECT * FROM orders WHERE created_at > now() - interval '30 days')
SELECT count(*) FROM recent WHERE customer_id = 4242;
```

```
 Aggregate (actual time=0.056..0.057 rows=1 loops=1)
   Buffers: shared hit=4 read=3
   ->  Index Only Scan using orders_customer_created_idx on orders (actual rows=1 loops=1)
         Index Cond: ((customer_id = 4242) AND (created_at > (now() - '30 days'::interval)))
 Execution Time: 0.071 ms
```

**Nasıl okunur:** Planda CTE'nin adı yok. `customer_id = 4242` filtresi ile CTE'nin içindeki `created_at` filtresi **tek bir `Index Cond`'da birleşmiş**. CTE yazmanın hiçbir maliyeti olmamış.

### 2.2 İki referans: otomatik materialize (C2)

```sql
WITH recent AS (SELECT * FROM orders WHERE created_at > now() - interval '30 days')
SELECT (SELECT count(*) FROM recent WHERE customer_id = 4242) AS c1,
       (SELECT count(*) FROM recent WHERE customer_id = 4243) AS c2;
```

```
 Result (actual time=155.159..155.163 rows=1 loops=1)
   Buffers: shared hit=1 read=18389 written=15705, temp read=1101 written=1101
   CTE recent
     ->  Bitmap Heap Scan on orders (actual rows=163885 loops=1)
           Recheck Cond: (created_at > (now() - '30 days'::interval))
           Heap Blocks: exact=17939
   InitPlan 2 (returns $1)
     ->  Aggregate (actual rows=1 loops=1)
           ->  CTE Scan on recent (actual rows=1 loops=1)
                 Filter: (customer_id = 4242)
                 Rows Removed by Filter: 163884
   InitPlan 3 (returns $2)
     ->  Aggregate (actual rows=1 loops=1)
           Buffers: temp read=1101 written=1
           ->  CTE Scan on recent recent_1 (actual rows=3 loops=1)
                 Filter: (customer_id = 4243)
                 Rows Removed by Filter: 163882
 Execution Time: 155.761 ms
```

**Nasıl okunur:**

- `CTE recent` ayrı bir alt plan olarak çalışmış: son 30 günün **164k satırı** heap'ten okunmuş (17.939 sayfa, yani tablonun neredeyse tamamı, çünkü siparişler tabloya dağınık).
- Sonuç `temp written=1101` ile (≈ 8,6 MB) diske taşmış. `work_mem=4MB` yetmemiş.
- `customer_id` filtresi CTE'nin **içine inmemiş**: `CTE Scan ... Filter`, `Rows Removed by Filter: 163884`. 1 satır için 164k satır elenmiş.
- İkinci referans heap'e gitmemiş, temp dosyayı okumuş (`temp read=1101`). "Bir kez hesapla, iki kez oku" vaadi gerçek ama burada işe yaramıyor: index ile tek müşteri 3 buffer'dı.
- `written=15705`: Taze yüklenmiş tabloyu ilk kez okuyan sorgu hint bit'leri set edip sayfaları kirletti. `shared_buffers` küçük olduğu için kirli sayfaları kendisi diske yazmak zorunda kaldı. Ders 01'deki "SELECT de yazar" etkisi. İkinci çalıştırmada kaybolur.

**156 ms, C1'in 2.000 katı.** Sebep tek: CTE'nin iki kez yazılmış olması.

### 2.3 `NOT MATERIALIZED`: her referans ayrı ayrı inline (C3)

```sql
WITH recent AS NOT MATERIALIZED (...)  -- gövde aynı
```

```
 Result (actual time=0.049..0.050 rows=1 loops=1)
   InitPlan 1 (returns $0)
     ->  Aggregate
           ->  Index Only Scan using orders_customer_created_idx on orders (actual rows=1 loops=1)
                 Index Cond: ((customer_id = 4242) AND (created_at > ...))
   InitPlan 2 (returns $1)
     ->  Aggregate
           ->  Index Only Scan using orders_customer_created_idx on orders orders_1 (actual rows=2 loops=1)
                 Index Cond: ((customer_id = 4243) AND (created_at > ...))
 Execution Time: 0.060 ms
```

CTE metni iki yere kopyalanmış gibi düşün. Her kopya kendi filtresiyle index'e gidiyor.

### 2.4 `MATERIALIZED` ne zaman doğru seçim? (C4 vs C5)

Ters durum: CTE **pahalı bir aggregate** ve iki kez okunuyor. Her referansta yeniden hesaplamak istemezsin:

```sql
WITH cust_rev AS MATERIALIZED (
    SELECT customer_id, sum(amount) AS rev
    FROM orders WHERE created_at > now() - interval '90 days'
    GROUP BY customer_id
)
SELECT count(*) FILTER (WHERE rev > (SELECT avg(rev) FROM cust_rev)) AS ortalama_ustu,
       count(*) AS toplam
FROM cust_rev;
```

| | Plan | Süre |
|---|---|---|
| C4 `MATERIALIZED` (iki referansta varsayılan da bu) | 1 × `HashAggregate` (493k satır → 99k grup), iki `CTE Scan` | **469 ms** |
| C5 `NOT MATERIALIZED` | 2 × `Bitmap Heap Scan` + 2 × `HashAggregate (Batches: 21, Disk Usage: 15320kB)` | **872 ms** |

Kural: **CTE'nin sonucu küçük ve hesaplaması pahalıysa materialize iyi. Sonucu büyük ve her referans onun küçük bir parçasını istiyorsa inline iyi.** Varsayılan davranış (iki referans = materialize) her zaman doğru tahmin değil. Planı okumadan karar verme.

### 2.5 Volatile fonksiyon inline'ı engeller (C6)

```sql
WITH sample AS (SELECT id, customer_id, random() AS r FROM orders WHERE created_at > now() - interval '1 day')
SELECT * FROM sample WHERE customer_id = 4242;
```

```
 CTE Scan on sample
   Filter: (customer_id = 4242)
   CTE sample
     ->  Bitmap Heap Scan on orders
           Recheck Cond: (created_at > (now() - '1 day'::interval))
```

Tek referans olmasına rağmen `random()` yüzünden materialize edildi. Kendi yazdığın PL/pgSQL fonksiyonları da varsayılan olarak `VOLATILE`'dır! Sorguda kullandığın fonksiyon gerçekten yan etkisizse `STABLE` ya da `IMMUTABLE` işaretle (Ders 04, expression index'te de aynı şart vardı).

---

## 3. Veri değiştiren CTE'ler ve recursive CTE (`03-cte-yazma-recursive.sql`)

### 3.1 Aynı snapshot: CTE'ler birbirinin değişikliğini görmez (W1)

```sql
WITH upd AS (UPDATE wallet SET balance = balance - 30 WHERE id = 1 RETURNING balance)
SELECT (SELECT balance FROM wallet WHERE id = 1) AS tablodan_okunan,
       (SELECT balance FROM upd)                 AS returning_ile;
```

```
 tablodan_okunan | returning_ile
-----------------+---------------
             100 |            70
```

Statement'ın bütün parçaları **aynı snapshot**'ı görür (Ders 01, MVCC). UPDATE'in yeni değerini görmenin tek yolu `RETURNING`. Aynı satırı iki CTE'de birden güncellemek de tanımsızdır, yapma.

### 3.2 Tek statement'ta arşive taşıma (W2)

```sql
WITH moved AS (
    DELETE FROM orders
    WHERE id IN (SELECT id FROM orders
                 WHERE status = 'CANCELLED' AND created_at < now() - interval '360 days'
                 ORDER BY id LIMIT 1000)
    RETURNING *
)
INSERT INTO orders_archive SELECT * FROM moved;
```

```
 Insert on orders_archive (actual rows=0 loops=1)
   CTE moved
     ->  Delete on orders (actual rows=1000 loops=1)
           ->  Nested Loop (actual rows=1000 loops=1)
                 ->  HashAggregate ... ->  Limit ->  Sort (top-N heapsort) -> Bitmap Heap Scan on orders
                 ->  Index Scan using orders_pkey on orders (actual rows=1 loops=1000)
   ->  CTE Scan on moved (actual rows=1000 loops=1)
 Execution Time: 60.971 ms
```

Silme ve ekleme tek statement, tek transaction: arada çökme olursa ikisi de geri alınır. Ama dikkat:

- **`LIMIT 1000` ile batch'le.** Tek seferde 5M satır taşımak: uzun transaction (vacuum'u bloklar, Ders 17), dev WAL patlaması (Ders 22), uzun süre tutulan row lock'lar.
- `DELETE` doğrudan `LIMIT` almaz, bu yüzden `id IN (SELECT ... LIMIT n)` kalıbı.
- Java tarafında döngü: etkilenen satır `0` olana kadar her batch'i **ayrı transaction**'da çalıştır.

### 3.3 Recursive CTE: ağaçlar (R1–R3)

```sql
WITH RECURSIVE tree AS (
    SELECT id, parent_id, 1 AS depth FROM categories WHERE id = 3      -- anchor
  UNION ALL
    SELECT c.id, c.parent_id, t.depth + 1                              -- recursive term
    FROM categories c JOIN tree t ON c.parent_id = t.id
)
SELECT depth, count(*) FROM tree GROUP BY depth ORDER BY depth;
```

```
   CTE tree
     ->  Recursive Union (actual rows=1365 loops=1)
           ->  Index Scan using categories_pkey on categories (actual rows=1 loops=1)
           ->  Nested Loop (actual rows=227 loops=6)
                 ->  WorkTable Scan on tree t (actual rows=228 loops=6)
                 ->  Index Scan using categories_parent_id_idx on categories c (actual rows=1 loops=1365)
                       Index Cond: (parent_id = t.id)
 Execution Time: 1.843 ms

 depth | count
-------+-------
     1 |     1
     2 |     4
     3 |    16
     4 |    64
     5 |   256
     6 |  1024
```

**Nasıl okunur:** `loops=6`: recursive term 6 kez çalıştı. İlk beşi 2.–6. seviyeleri üretti, altıncısı boş döndü ve recursion durdu. `WorkTable Scan`: bir önceki iterasyonun ürettiği satırlar. Her iterasyon `parent_id` index'ine gidiyor. **`parent_id` üzerinde index yoksa** her seviyede bütün tablo taranır. Recursive CTE'lerde en sık unutulan index budur.

R2'de alt ağacı `orders` ile birleştirdik (1.365 kategori → 47k sipariş, 99 ms). Planner recursive sonucun satır sayısını tahmin etmekte zorlanır. Büyük join'lerde `rows=` tahminini gerçek değerle karşılaştır (Ders 07).

**Döngü (R3).** Veriyi bozuyoruz: `UPDATE categories SET parent_id = 10 WHERE id = 3` (10'un ebeveyni zaten 3). Yukarı doğru yürüyen korumasız sorgu:

```
psql:03-cte-yazma-recursive.sql:74: ERROR:  canceling statement due to statement timeout
```

`UNION ALL` aynı satırı tekrar tekrar üretir ve hiç durmaz. Sadece `statement_timeout` kurtardı. PG14+'da `CYCLE` cümlesiyle:

```sql
WITH RECURSIVE up AS (...)
CYCLE id SET is_cycle USING path
SELECT id, parent_id, is_cycle, path FROM up;
```

```
 id | parent_id | is_cycle |      path
----+-----------+----------+----------------
  3 |        10 | f        | {(3)}
 10 |         3 | f        | {(3),(10)}
  3 |        10 | t        | {(3),(10),(3)}
```

Döngüyü kapatan satır `is_cycle = t` ile işaretlenir ve oradan devam edilmez. Prod'daki emniyet kemerleri:

1. `CYCLE` (ya da PG13 ve öncesi için elle `path` dizisi + `NOT id = ANY(path)`),
2. derinlik limiti (`WHERE t.depth < 20`),
3. rol/endpoint seviyesinde `statement_timeout`.

> `UNION` (ALL'suz) tekrar eden **tüm satırları** eler. Satır `(id, parent_id)` olduğunda döngüyü durdurur, ama `depth` ya da `path` gibi her iterasyonda değişen bir kolon eklediğin anda durduramaz. Döngü koruması için `UNION`'a güvenme. Üstelik her iterasyonda hash ile tekrar kontrolü yapar, yani yavaştır.

---

## 4. Subquery'ler (`04-subquery.sql`)

### 4.1 SELECT listesinde correlated subquery = satır başına SubPlan (S1–S3)

```sql
SELECT c.id,
       (SELECT max(o.created_at) FROM orders o WHERE o.customer_id = c.id) AS last_order,
       (SELECT count(*)          FROM orders o WHERE o.customer_id = c.id) AS order_cnt
FROM customers c;
```

```
 Seq Scan on customers c (actual rows=100000 loops=1)
   Buffers: shared hit=600870 read=7350
   SubPlan 2
     ->  Result (actual rows=1 loops=100000)
           InitPlan 1 (returns $1)
             ->  Limit (actual rows=1 loops=100000)
                   ->  Index Only Scan using orders_customer_created_idx on orders o (actual rows=1 loops=100000)
   SubPlan 3
     ->  Aggregate (actual rows=1 loops=100000)
           ->  Index Only Scan using orders_customer_created_idx on orders o_1 (actual rows=20 loops=100000)
 Execution Time: 543.012 ms
```

**Nasıl okunur:** `loops=100000` iki kez: **200.000 ayrı index araması**, 608k buffer. Planner `max()`'ı akıllıca `ORDER BY ... LIMIT 1`'e çevirmiş (`InitPlan` + `Limit`), ama yine satır başına.

Aynı sonuç tek geçişte:

```sql
SELECT c.id, a.last_order, coalesce(a.order_cnt, 0)
FROM customers c
LEFT JOIN (SELECT customer_id, max(created_at) AS last_order, count(*) AS order_cnt
           FROM orders GROUP BY customer_id) a ON a.customer_id = c.id;
```

```
 Merge Left Join (actual rows=100000 loops=1)
   Buffers: shared hit=7666 read=276
   ->  Index Only Scan using customers_pkey on customers c
   ->  GroupAggregate
         ->  Index Only Scan using orders_customer_created_idx on orders (actual rows=2000000 loops=1)
 Execution Time: 200.846 ms
```

**608k → 7,9k buffer, 543 → 201 ms.** Az satırda ise (S1, 286 müşteri, 13,6 ms) SubPlan gayet makul. Sorun yapının kendisi değil, **dış satır sayısı**. `loops=`'a bak.

> `coalesce(..., 0)` önemli: SubPlan'lı sürümde siparişsiz müşteri için `count(*)` 0 döner; LEFT JOIN sürümünde NULL döner. Yeniden yazarken semantiği koru.

### 4.2 `IN` ve `EXISTS`: semi join (S4)

`WHERE c.id IN (SELECT customer_id FROM orders WHERE amount > 1990)` ve aynı şeyin `EXISTS` hali **aynı planı** verdi. Planner alt sonucu unique'leyip (`HashAggregate`) normal bir hash join'e çevirdi. Modern PostgreSQL'de "`EXISTS` her zaman `IN`'den hızlıdır" doğru değil. İkisi de semi join'e dönüşür.

### 4.3 `NOT IN` tuzağı #1: doğruluk (S5)

```
 not_in_null_yok      → 98000
 -- blocked_customers'a (NULL, 'manuel kayit') eklendi
 not_in_tek_null_var  → 0
 not_exists           → 98000
```

`x NOT IN (1, 2, NULL)` demek `x <> 1 AND x <> 2 AND x <> NULL` demektir. Son terim her zaman `NULL` olduğu için ifade hiçbir zaman `true` olmaz. **Tek bir NULL bütün sonucu boşaltır.** Hata yok, uyarı yok, sadece boş bir liste.

### 4.4 `NOT IN` tuzağı #2: performans (S6–S8)

Bu NULL semantiği yüzünden planner `NOT IN`'i anti join'e **çeviremez**. Elinde iki seçenek kalır:

```
-- S6: 2.000 satırlık liste work_mem'e sığdı
 Seq Scan on customers c
   Filter: (NOT (hashed SubPlan 1))
 Execution Time: 17.582 ms

-- S7: 2M satırlık liste sığmadı
 Seq Scan on customers c
   Filter: (NOT (SubPlan 1))
   SubPlan 1
     ->  Materialize
           ->  Seq Scan on orders
ERROR:  canceling statement due to statement timeout      -- 20 sn
```

`hashed SubPlan`: liste bir kez hash'lenir, her satır O(1) kontrol edilir. Düz `SubPlan` + `Materialize`: **her müşteri için 2M satırlık liste baştan taranır**, 100k × 2M. Hangisinin seçileceği **`work_mem`'e** bağlı. Yani veri büyüyünce aynı sorgu bir gün sessizce 17 ms'den "hiç bitmeyen"e geçer.

```sql
-- S8
SELECT count(*) FROM customers c
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.customer_id = c.id);
```

```
 Nested Loop Anti Join (actual rows=0 loops=1)
   ->  Seq Scan on customers c (actual rows=100000 loops=1)
   ->  Index Only Scan using orders_customer_created_idx on orders o (actual rows=1 loops=100000)
         Index Cond: (customer_id = c.id)
 Execution Time: 146.140 ms
```

Anti join, ilk eşleşmede durur (`rows=1`). **Kural: `NOT IN (subquery)` yazma, `NOT EXISTS` yaz.** `NOT IN (1, 2, 3)` gibi sabit listelerde sorun yok.

---

## 5. Grup başına top-N: LATERAL vs window vs DISTINCT ON (`05-lateral-topn.sql`)

"Her müşterinin son 3 siparişi" backend'de en sık yazılan sorgulardan biri. Üç yolu var.

### 5.1 Az sayıda grup (286 müşteri): LATERAL açık ara önde (L1 vs L2)

```sql
-- L1: window
SELECT * FROM (
    SELECT o.*, row_number() OVER (PARTITION BY o.customer_id ORDER BY o.created_at DESC) AS rn
    FROM customers c JOIN orders o ON o.customer_id = c.id
    WHERE c.region = 'ege' AND c.segment = 'kurumsal'
) t WHERE rn <= 3;

-- L2: LATERAL
SELECT c.id, o.*
FROM customers c
CROSS JOIN LATERAL (
    SELECT id, amount, created_at FROM orders
    WHERE customer_id = c.id
    ORDER BY created_at DESC
    LIMIT 3
) o
WHERE c.region = 'ege' AND c.segment = 'kurumsal';
```

```
-- L1
 WindowAgg (actual rows=858 loops=1)
   Run Condition: (row_number() OVER (?) <= 3)
   Buffers: shared hit=4061 read=3379
   ->  Sort (actual rows=5580 loops=1)
         Sort Key: o.customer_id, o.created_at DESC
         ->  Nested Loop (actual rows=5580 loops=1)
               ->  Seq Scan on customers c (actual rows=286 loops=1)
               ->  Index Scan using orders_customer_created_idx on orders o (actual rows=20 loops=286)
 Execution Time: 45.810 ms

-- L2
 Nested Loop (actual rows=858 loops=1)
   Buffers: shared hit=2688
   ->  Seq Scan on customers c (actual rows=286 loops=1)
   ->  Limit (actual rows=3 loops=286)
         ->  Index Scan using orders_customer_created_idx on orders (actual rows=3 loops=286)
               Index Cond: (customer_id = c.id)
 Execution Time: 8.139 ms
```

**Nasıl okunur:** Window sürümü her müşterinin **bütün** siparişlerini okudu (`rows=20 loops=286` = 5.580 satır, 7.440 buffer), sıraladı, sonra 3'ten sonrasını attı. LATERAL her müşteri için index'ten **sadece 3 satır** okudu (`rows=3`, 2.688 buffer). Müşteri başına sipariş sayısı 20 değil 2.000 olsaydı fark 10 kat değil 600 kat olurdu.

`Run Condition` (PG15+): `rn <= 3` koşulu `WindowAgg`'e itilmiş. Partition'da 3'ü geçince yeni satır üretmeyi bırakıyor. Ama **girdi yine tamamen okunuyor ve sıralanıyor**, çünkü bir sonraki partition'ın nerede başladığını bilmesi için. Run Condition sadece WindowAgg'in işini azaltır, okumayı değil.

### 5.2 Bütün gruplar (100k müşteri): fark kapanıyor ama yine LATERAL (L3–L5)

| Sorgu | Plan | Buffer | Süre |
|---|---|---|---|
| L3 window | `Index Scan` 2M satır (sırayı index veriyor) → `WindowAgg` | 2,0M | **2.366 ms** |
| L5 window, index yokken | `Seq Scan` → `Sort (external merge, Disk: 64600kB)` → `WindowAgg` | 18k + 16k temp | **1.054 ms** |
| L4 LATERAL | `Seq Scan customers` → `Limit` → `Index Scan` (`loops=100000`) | 0,6M | **664 ms** |

İlginç olan L3 vs L5: planner sıralamayı önlemek için index'i seçti ama **2M satırı index sırasıyla, heap'e rastgele erişerek** okudu (her satır büyük ihtimalle farklı bir sayfada). Index'i silince (L5) seq scan + 64 MB'lık disk sort **daha hızlı** çıktı. Planner'ın maliyet modeli burada yanıldı: sort'tan kaçınmanın kazancını, 2M rastgele heap erişiminin maliyetinden büyük saydı. Tablo `shared_buffers`'tan büyük olduğunda bu tür yanılgılar sık görülür. `random_page_cost` ve `effective_cache_size`'a Ders 21'de döneceğiz.

**Karar kuralı:**

- Grup listesi küçük ya da filtrelenmiş (bir sayfa müşteri, bir kullanıcının cihazları) → **LATERAL + `(grup, sıralama)` composite index**. Her zaman.
- Bütün tabloyu tek seferde işleyen bir rapor/batch → ikisini de ölç. LATERAL genelde önde. Window, grup başına satır sayısı azsa ve index yoksa rekabetçi.
- LATERAL'ın ön şartı **composite index**. `(customer_id, created_at DESC)` yoksa LATERAL her müşteri için sort yapar, felaket olur.

### 5.3 "Her grubun SON kaydı": `DISTINCT ON` vs `LATERAL LIMIT 1` (L6)

```sql
SELECT DISTINCT ON (customer_id) customer_id, id, amount, created_at
FROM orders ORDER BY customer_id, created_at DESC;
```

| | Plan | Süre |
|---|---|---|
| `DISTINCT ON` | `Unique` ← `Index Scan` **2M satır** | **2.495 ms** |
| `CROSS JOIN LATERAL (... LIMIT 1)` | `Nested Loop` ← `Limit` ← `Index Scan` (`rows=1 loops=100000`) | **305 ms** |

`DISTINCT ON` kısa ve okunur, ama bütün satırları okuyup grup başına ilkini tutar. PostgreSQL'de "loose index scan" yok (index'te bir sonraki farklı değere **atlayamaz**). LATERAL bu atlamayı dış tablodan (customers) gelen anahtarlarla elle yapıyor.

> 💡 Dış tablo yoksa atlamayı recursive CTE ile de yapabilirsin (L8/L9): `SELECT min(x) WHERE x > önceki` adımlarıyla. **Sadece farklı değer sayısı azsa kazandırır:** `status` (5 değer) için `DISTINCT` 107 ms → recursive atlama **0,12 ms**. Ama `customer_id` (100k değer) için 154 ms → 475 ms, yani **daha yavaş**. Her teknik için ölç.

### 5.4 `CROSS JOIN LATERAL` vs `LEFT JOIN LATERAL ... ON true` (L7)

```
   id   | son_siparis |          created_at
--------+-------------+-------------------------------
   4242 |     1085020 | 2026-12-10 23:46:09.960611+03
 100001 |             |                                   ← LEFT JOIN LATERAL
 cross_join_lateral_satir → 1                             ← CROSS JOIN LATERAL'da 100001 kayboldu
```

LATERAL alt sorgu satır döndürmezse `CROSS JOIN` dış satırı **düşürür** (inner join gibi). "Siparişi olmayan müşteri de listede olsun" diyorsan `LEFT JOIN LATERAL (...) ON true`. İstisna: alt sorgu `GROUP BY`'sız bir aggregate ise (`count(*)`) her zaman tek satır döner, `CROSS JOIN` güvenlidir (alıştırmadaki çözüm böyle).

---

## 6. Window function performansı (`06-window.sql`)

### 6.1 Global top-N için window kullanma (W1)

```
-- row_number() OVER (ORDER BY amount DESC) ... WHERE rn <= 10
 WindowAgg (actual rows=10 loops=1)
   Run Condition: (row_number() OVER (?) <= 10)
   ->  Sort (actual rows=11 loops=1)
         Sort Method: external merge  Disk: 66608kB
 Execution Time: 1088.148 ms

-- ORDER BY amount DESC LIMIT 10
 Limit (actual rows=10 loops=1)
   ->  Sort (actual rows=10 loops=1)
         Sort Method: top-N heapsort  Memory: 26kB
 Execution Time: 275.700 ms
```

`LIMIT` sort'a "sadece ilk 10'u tut" bilgisini verir: 26 kB'lık bir heap yeter (**top-N heapsort**). Window'un altındaki Sort bu bilgiyi almaz: 2M satırı **diskte tamamen** sıralar (66 MB). Run Condition çıktıyı 10'da kesse de sort çoktan bitmiştir. Tek bir global sıralama için `ORDER BY ... LIMIT` yaz. Window'u eşitlik (`rank`), partition ya da kayan hesap gerektiğinde kullan.

### 6.2 Her farklı pencere tanımı = ayrı bir Sort (W2, W3)

```sql
sum(amount)  OVER (PARTITION BY customer_id),
rank()       OVER (PARTITION BY category_id ORDER BY amount DESC),
avg(amount)  OVER (PARTITION BY status)
```

```
 WindowAgg
   ->  Sort  (Sort Key: orders.customer_id)                    Disk: 10128kB
         ->  WindowAgg
               ->  Sort  (Sort Key: category_id, amount DESC)  Disk: 8120kB
                     ->  WindowAgg
                           ->  Sort  (Sort Key: status)        Disk: 6032kB
 Execution Time: 465.111 ms
```

Üç farklı `PARTITION BY` = üç sort, üç kez diske taşma. W3'te ise `PARTITION BY customer_id` ve `PARTITION BY customer_id ORDER BY created_at` **tek bir Sort** (`customer_id, created_at`) üzerinden iki WindowAgg ile hesaplandı (248 ms). Planner, sıralaması "önek" olarak uyumlu pencereleri birleştirebiliyor. Pencere tanımlarını **ortak önekli** seçersen sort sayısı azalır. Aynı tanımı tekrar ediyorsan `WINDOW w AS (...)` ile isim ver.

> W2b: Dış sorgu window kolonlarını kullanmıyorsa (`SELECT count(*) FROM (... window ...) t`) planner window'u **tamamen siler**. Plandaki `WindowAgg` kaybolur. Benchmark yazarken buna dikkat et: ölçtüğün sorgu, sandığın sorgu olmayabilir.

### 6.3 Window sonucuna filtre: sadece partition kolonu iner (W4)

```sql
SELECT * FROM (
    SELECT customer_id, id, amount, sum(amount) OVER (PARTITION BY customer_id) AS musteri_toplam
    FROM orders
) t WHERE <filtre>;
```

| Filtre | Plan | Süre |
|---|---|---|
| `customer_id = 4242` | `WindowAgg` ← `Bitmap Index Scan (customer_id = 4242)`: filtre **içeri indi** | **0,12 ms** |
| `amount > 1999` | `Subquery Scan` `Filter: amount > 1999`, `Rows Removed by Filter: 1993963` ← `WindowAgg` 2M satır | **2.806 ms** |

İkinci filtre içeri inemez, çünkü inse `musteri_toplam` değişir (sadece 1999 üstü siparişlerin toplamı olur). Planner **anlamı korur**. Partition kolonuna filtre ise bütün bir partition'ı ya alır ya atar, toplam değişmez. Bu, Ders 11'deki "GROUP BY'lı view'a filtre" durumunun aynısı. View içinde window function varsa (`v_customer_ranking` gibi) dikkat.

### 6.4 Varsayılan frame `RANGE`: eşit değerler aynı toplamı alır (W5)

```
    gun     | tutar | varsayilan_range | rows_frame
------------+-------+------------------+------------
 2026-12-01 |   100 |              100 |        100
 2026-12-02 |    50 |              220 |        150
 2026-12-02 |    70 |              220 |        220
 2026-12-03 |    10 |              230 |        230
```

`ORDER BY` içeren pencerede varsayılan frame `RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW`: aynı `gun` değerine sahip satırlar ("peer"ler) birlikte sayılır. "Kümülatif bakiye" ekranında 2 Aralık için iki satırda da 220 görünür. Muhasebeci "50'lik işlemden sonra bakiye 150 olmalıydı" der. Satır satır kümülatif istiyorsan `ROWS` frame yaz **ve** `ORDER BY`'ı benzersiz yap (`ORDER BY gun, id`). Aksi halde eşit satırların sırası her çalıştırmada değişebilir.

### 6.5 Küçük kümede window ucuz (W6)

Tek müşterinin 15 siparişi üzerinde `lag()` + `ROWS` frame'li kümülatif toplam: 15 satırlık quicksort, iki `WindowAgg` (iki farklı frame), **0,145 ms**. Window function'lar pahalı değildir. **Girdisi büyük** olan window pahalıdır. Önce filtrele/aggregate et, sonra pencereyi aç.

---

## 7. Spring Boot tarafı (`examples/12-cte-subquery-lateral-window`)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

### 7.1 LATERAL + dizi parametresi: liste boyundan bağımsız tek SQL

```java
static final String LATEST_ORDERS_SQL = """
        SELECT c.customer_id, o.id, o.amount, o.created_at
        FROM unnest(?::bigint[]) AS c(customer_id)
        CROSS JOIN LATERAL (
            SELECT id, amount, created_at
            FROM orders
            WHERE customer_id = c.customer_id
            ORDER BY created_at DESC, id DESC
            LIMIT ?
        ) o
        ORDER BY c.customer_id, o.created_at DESC, o.id DESC
        """;

public List<LatestOrder> latestOrders(Collection<Long> customerIds, int perCustomer) {
    if (customerIds.isEmpty()) return List.of();
    return jdbc.query(LATEST_ORDERS_SQL,
            ps -> {
                ps.setArray(1, ps.getConnection().createArrayOf("bigint", customerIds.toArray()));
                ps.setInt(2, perCustomer);
            },
            (rs, i) -> new LatestOrder(rs.getLong("customer_id"), rs.getLong("id"),
                    rs.getBigDecimal("amount"), rs.getObject("created_at", OffsetDateTime.class)));
}
```

Neden `IN (:ids)` değil de `unnest(?::bigint[])`:

- `IN (:ids)` Spring/Hibernate tarafında `IN (?, ?, ?, ...)` olarak **liste boyu kadar** açılır. Her boy farklı bir SQL metnidir: `pg_stat_statements`'ta ayrı satırlar oluşur (Ders 10), prepared statement cache'i dolar, binlerce elemanlı listede bind parametre sınırına takılabilirsin.
- `unnest(?)` tek bir parametre, tek bir SQL. LATERAL'ın dış tablosu olarak da doğal duruyor.
- Index `(customer_id, created_at DESC, id DESC)`: tie-breaker `id` hem sonucu deterministik yapar hem de index sırasıyla birebir aynı olduğu için Sort adımını önler.

### 7.2 Diğer repository'ler

| Sınıf | Ne gösterir |
|---|---|
| `CustomerPanelRepository` | Alıştırmanın çözümü: tek `CROSS JOIN LATERAL` aggregate + `NOT EXISTS` |
| `CategoryTreeRepository` | Recursive CTE + `CYCLE` + derinlik limiti |
| `CustomerQueries.inactiveSince` | İki `NOT EXISTS` (Anti Join, NULL'a dayanıklı) |
| `CustomerQueries.topCustomersPerRegion` | Önce `GROUP BY` ile küçült, sonra `rank() OVER (PARTITION BY region ...)`; planda `Run Condition` |

**JPA/Hibernate notları:**

- Hibernate 6.x HQL CTE (`WITH`) ve lateral subquery join'leri destekliyor. Ama burada ne olduğunu **SQL planında** görmek istediğimiz için bu tür sorguları native SQL olarak yazmayı tercih ediyorum: `@Query(nativeQuery = true)` ya da JdbcTemplate/JdbcClient. Sonucu DTO/record'a map'le, entity'ye değil (Ders 19).
- Hibernate'in `@Formula("(SELECT count(*) FROM orders o WHERE o.customer_id = id)")` ile hesaplanan alanları = **SELECT listesinde correlated subquery** (4.1). Liste ekranında 1.000 entity çekince 1.000 SubPlan çalışır. `@Formula` görürsen `loops=`'a bak.
- Repository metodunda `NOT IN :ids` yazmak kendi başına NULL tuzağı değildir (Java listesinde null yoksa). Tuzak **subquery'li** `NOT IN`. JPQL'de `NOT IN (SELECT ...)` yerine `NOT EXISTS (SELECT ...)` yaz.
- Recursive sorguda `statement_timeout`'u `SET LOCAL` ile transaction içinde ver. Düz `SET` pool'daki bağlantıda kalır ve o bağlantıyı alan sonraki isteği de etkiler (testte `TransactionTemplate` ile gösterdim).

### 7.3 Testler

| Test | Kanıtladığı |
|---|---|
| `LatestOrdersRepositoryTest` | LATERAL sonucu `row_number()` sürümüyle aynı (sıra dahil); siparişsiz müşteri ve boş liste; planda `Limit` + index var, `Sort` ve `WindowAgg` yok |
| `CustomerPanelRepositoryTest` | LATERAL panel, alıştırmadaki yavaş sorguyla 3 bölgede aynı sonucu veriyor; kara listeye NULL eklenince LATERAL sürüm doğru kalıyor, `NOT IN`'li sürüm **boş** dönüyor; siparişsiz müşteri `count=0, lastAmount=null` |
| `CategoryTreeRepositoryTest` | Seviye sayıları (1/4/16/64), `maxDepth` kesiyor; döngülü veride 86 satırda duruyor ve döngüyü işaretliyor |
| `CustomerQueriesTest` | `NOT IN` 998 → tek NULL ile 0; `NOT EXISTS` Anti Join, `NOT IN` SubPlan; bölge başına top-3 + `Run Condition` |
| `CtePlanTest` | Tek referanslı CTE inline; iki referans `CTE Scan`; `NOT MATERIALIZED` index'e iniyor; veri değiştiren CTE'de snapshot |

> ⚠️ **Dürüst not:** `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı engelliyor (403) ve Docker yok (Testcontainers çalışamaz). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Yaptığım: Repository sınıflarını (`Ders12Application` hariç; Boot jar'ı yok) Ubuntu paketindeki Spring JDBC/TX 4.3 ve pgjdbc 42.7.2 ile Java 21'de derledim. Flyway migration'ını `psql` ile PostgreSQL 16.16'ya uyguladım. Testlerdeki 5 sınıfın bütün senaryolarını (36 kontrol, aynı seed ve aynı SQL'ler) Spring Boot'suz bir deneme programında üç kez koştum: üçünde de hepsi geçti. Bind parametreli `EXPLAIN`'in (`CustomerQueriesTest`'teki `Run Condition` kontrolü) pgjdbc ile çalıştığını da bu şekilde doğruladım. Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 8. Sık yapılan hatalar ve anti-patternler

1. **"Okunur olsun" diye CTE'yi iki kez referanslamak.** PG12+ materialize eder, dış filtre içeri inmez (2.2). Ya `NOT MATERIALIZED` yaz ya da sorguyu yeniden kur.
2. **`MATERIALIZED`'i "hızlandırıcı" sanmak.** Sadece küçük sonuçlu, pahalı ve tekrar kullanılan CTE'de işe yarar (2.4).
3. **PG11'den kalma "CTE = fence" varsayımı.** Eski sorgularda planı CTE ile zorluyorsan, PG12+'da bu sorgular inline olup başka plana geçmiş olabilir. Bilinçli fence gerekiyorsa açıkça `MATERIALIZED` yaz.
4. **SELECT listesinde birden fazla correlated subquery** (ve JPA `@Formula`). `loops=` dış satır sayısı kadar. Tek LATERAL ya da GROUP BY + join'e çevir.
5. **`NOT IN (subquery)`.** NULL'da yanlış sonuç, büyük listede `work_mem`'e bağlı O(N×M). Daima `NOT EXISTS`.
6. **Grup başına top-N'i window ile yazıp composite index'i unutmak.** Önce `(grup, sıralama)` index'i, sonra LATERAL.
7. **Global top-N için `row_number()`.** `ORDER BY ... LIMIT` top-N heapsort kullanır, window kullanamaz (6.1).
8. **Window sonucunun dışına partition kolonu olmayan filtre koymak** ve filtrenin içeri ineceğini sanmak (6.3).
9. **Kümülatif toplamda varsayılan `RANGE` frame + benzersiz olmayan `ORDER BY`.** Eşit satırlar aynı değeri alır, sıra deterministik olmaz (6.4).
10. **Recursive CTE'de döngü koruması ve `parent_id` index'i olmaması** (3.3).
11. **Tek statement'ta milyonlarca satır taşıyan `DELETE ... RETURNING` CTE'si.** Batch'le (3.2).
12. **Benchmark'ta kullanılmayan window/subquery kolonları.** Planner onları siler, yanlış şeyi ölçersin (W2b).

---

## 9. Prod kontrol listesi

- [ ] Planda `CTE Scan` görüyorsan: CTE kaç kez referanslanıyor, `Rows Removed by Filter` büyük mü? Dış filtre içeri inmeli miydi?
- [ ] `SubPlan` görüyorsan `loops=` değerine bak. Dış satır sayısı binlerse join/LATERAL'a çevir. `hashed SubPlan` görüyorsan: veri büyüyünce düz `SubPlan`'a düşer mi?
- [ ] Kod tabanında `NOT IN (SELECT` ara (`grep -ri "not in *(select"`) ve hepsini `NOT EXISTS` yap. JPQL dahil.
- [ ] "Son N kayıt" sorgularının hepsinde `(grup_kolonu, sıralama_kolonu DESC[, id DESC])` index'i var mı? LATERAL planında `Sort` yok mu?
- [ ] `Sort Method: external merge` olan window sorguları: girdiyi önce filtrele/aggregate et; gerekirse sadece o sorgu için `SET LOCAL work_mem` (Ders 08).
- [ ] Recursive CTE'lerde `CYCLE` (PG14+) ya da path kontrolü + derinlik limiti + `statement_timeout`.
- [ ] Kendi SQL fonksiyonlarının volatility'si doğru mu (`STABLE`/`IMMUTABLE`)? Yanlış `VOLATILE` CTE inline'ını ve index kullanımını engeller.
- [ ] Veri değiştiren CTE'lerle toplu taşıma/silme işleri batch'li (`LIMIT n`) ve her batch ayrı transaction.
- [ ] Spring tarafında ID listeleri `IN (?, ?, ...)` yerine tek dizi parametresiyle (`= ANY(?)` / `unnest(?)`) gidiyor mu?
- [ ] `pg_stat_statements`'ta (Ders 10) `total_exec_time` sıralamasında üstteki sorguların planlarında bu dersteki kalıplar var mı?

---

## 10. Mini quiz

1. PG16'da şu CTE inline edilir mi? `WITH x AS (SELECT * FROM orders WHERE status = 'NEW') SELECT * FROM x a JOIN x b ON a.customer_id = b.customer_id WHERE a.id = 5;` Neden? Planda ne görürsün, nasıl düzeltirsin?
2. `WHERE id NOT IN (SELECT customer_id FROM blocked_customers)` sorgusu dün 20 ms'ydi, bugün 30 dakikadır bitmiyor. Kimse sorguyu değiştirmedi. İki olası sebep söyle (biri sonucu, biri süreyi etkiler).
3. "Her cihazın son 5 ölçümü" ekranı tek kullanıcının 12 cihazı için çalışıyor. `row_number()` mı LATERAL mı yazarsın, hangi index'i açarsın? Plan nasıl görünmeli?
4. `SELECT * FROM (SELECT *, sum(amount) OVER (PARTITION BY customer_id) s FROM orders) t WHERE created_at > now() - interval '1 day'` neden yavaş? `created_at` filtresini subquery'nin içine elle taşırsan sonuç değişir mi?
5. Kümülatif bakiye raporunda aynı gün içindeki iki işlem aynı bakiyeyi gösteriyor. Sebep nedir, iki değişiklikle nasıl düzeltirsin?

## Alıştırma

`07-alistirma.sql`'deki "kurumsal müşteri paneli" sorgusu ~7 sn sürüyor:

```sql
WITH recent AS (
    SELECT * FROM orders WHERE created_at > now() - interval '90 days'
)
SELECT c.id, c.name,
       (SELECT r.amount FROM recent r WHERE r.customer_id = c.id
        ORDER BY r.created_at DESC LIMIT 1)                       AS last_amount,
       (SELECT count(*) FROM recent r WHERE r.customer_id = c.id) AS cnt_90d
FROM customers c
WHERE c.segment = 'kurumsal' AND c.region = 'marmara'
  AND c.id NOT IN (SELECT customer_id FROM blocked_customers)
ORDER BY cnt_90d DESC, c.id
LIMIT 20;
```

1. `EXPLAIN (ANALYZE, BUFFERS)` çıktısında 7 saniyenin nereye gittiğini bul (ipucu: `temp read` ve `loops`).
2. Aynı 20 satırı veren, 50 ms altında çalışan bir sürüm yaz. `08-alistirma-cozum.sql`'deki `EXCEPT` kontrolüyle sonucun aynı olduğunu doğrula.
3. Bonus: `blocked_customers`'a `customer_id` NULL olan bir satır eklersen iki sürüm ne döndürür?

---

<details>
<summary>📌 Quiz cevapları</summary>

1. **Inline edilmez.** CTE iki kez referanslanıyor (`x a`, `x b`), bu yüzden PG12+ materialize eder. Planda `CTE x` altında `status = 'NEW'` olan bütün siparişlerin (~250k) taranıp temp'e yazıldığını, sonra iki `CTE Scan`'in join'lendiğini görürsün. `a.id = 5` filtresi CTE'nin içine inmez, index kullanılmaz. Düzeltme: `WITH x AS NOT MATERIALIZED (...)`. O zaman `a` tarafı `orders_pkey` ile tek satıra, `b` tarafı `customer_id` index'iyle ~20 satıra iner. Ya da CTE'yi tamamen kaldırıp self-join yaz.

2. **(a) Sonuç:** Biri `blocked_customers`'a `customer_id` NULL olan bir satır ekledi. `NOT IN` artık hiçbir satırı döndürmez (bu süreyi değil sonucu etkiler, ama "boş rapor" olarak fark edilir). **(b) Süre:** Liste büyüdü (ya da `work_mem` düşürüldü/istatistik değişti) ve hash tablosu artık `work_mem`'e sığmıyor. Plan `hashed SubPlan`'dan düz `SubPlan` + `Materialize`'a geçti: her dış satır için bütün liste taranıyor, O(N×M). Çözüm ikisi için de aynı: `NOT EXISTS` (Anti Join, NULL'a dayanıklı, `work_mem`'den bağımsız). Ayrıca kolona `NOT NULL` + FK koy.

3. **LATERAL.** Grup listesi küçük (12 cihaz). Index: `(device_id, measured_at DESC)`. Plan: `Nested Loop` → dışta 12 satırlık cihaz taraması → içte `Limit` → `Index Scan using ..._device_measured_idx`, `rows=5 loops=12`, **Sort yok**. `row_number()` her cihazın bütün ölçümlerini (belki milyonlarca) okuyup sıralardı. Run Condition bu okumayı engellemez.

4. `created_at` partition kolonu değil, bu yüzden filtre window'un altına inemez. Önce 2M satırın hepsi için `sum() OVER (PARTITION BY customer_id)` hesaplanır, sonra son 1 günün dışı atılır (`Subquery Scan ... Rows Removed by Filter`). Elle içeri taşırsan **sonuç değişir**: `s` artık "müşterinin bütün siparişlerinin toplamı" değil "son 1 gündeki siparişlerinin toplamı" olur. İstenen gerçekten bütün zamanların toplamıysa doğru çözüm: son 1 günün siparişlerini al, müşteri toplamlarını ayrı bir `GROUP BY` (ya da LATERAL `sum`) ile sadece o müşteriler için hesapla.

5. `ORDER BY` içeren pencerede varsayılan frame `RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW`. Aynı `ORDER BY` değerine sahip (aynı gün) satırlar peer sayılır ve hepsi grubun sonundaki toplamı alır. Düzeltme: (1) `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` (ya da kısaca `ROWS UNBOUNDED PRECEDING`), (2) `ORDER BY`'ı benzersiz yap: `ORDER BY islem_zamani, id`. Sadece `ROWS` yazıp ORDER BY'ı benzersiz yapmazsan eşit satırların sırası (ve dolayısıyla ara bakiyeler) çalıştırmadan çalıştırmaya değişebilir.

</details>

<details>
<summary>🛠️ Alıştırma çözümü</summary>

**1. Süre nereye gidiyor?** (benim ortamımda)

```
 Limit (actual rows=20 loops=1)
   Buffers: shared hit=11233 read=9047, temp read=990886 written=3314
   CTE recent
     ->  Bitmap Heap Scan on orders (actual rows=492803 loops=1)
   ->  Result
         ->  Sort (Sort Key: ((SubPlan 3)) DESC, c.id)  top-N heapsort
               ->  Seq Scan on customers c (actual rows=280 loops=1)
                     Filter: ((NOT (hashed SubPlan 4)) AND (segment = 'kurumsal') AND (region = 'marmara'))
                     SubPlan 3
                       ->  Aggregate (actual rows=1 loops=280)
                             ->  CTE Scan on recent r_1 (actual rows=5 loops=280)
                                   Filter: (customer_id = c.id)
                                   Rows Removed by Filter: 492798
         SubPlan 2
           ->  Limit (actual rows=1 loops=20)
                 ->  Sort  ->  CTE Scan on recent r (actual rows=9 loops=20)
                                   Rows Removed by Filter: 492794
 Execution Time: 7090.348 ms
```

- `recent` iki kez referanslandığı için **materialize** edildi: 493k satır temp'e yazıldı (`temp written=3314` ≈ 26 MB).
- `cnt_90d` SubPlan'ı 280 müşterinin **her biri için** bu 493k satırı temp'ten baştan okudu: `loops=280`, her seferde 492.798 satır elendi.
- `temp read=990886` blok ≈ **7,5 GB** temp okuma. 7 saniyenin neredeyse tamamı bu.
- Güzel bir ayrıntı: `last_amount` SubPlan'ı (`SubPlan 2`) sadece `loops=20` çalıştı. Planner onu `LIMIT`'ten **sonra** hesaplıyor. Ama `cnt_90d` `ORDER BY`'da olduğu için 280 kez çalışmak zorunda.
- `NOT IN` burada `hashed SubPlan`'a sığdı, ama kara liste büyürse düz SubPlan'a düşebilir. Ayrıca NULL tuzağı var.

**2. Çözüm:**

```sql
SELECT c.id, c.name, s.last_amount, s.cnt_90d
FROM customers c
CROSS JOIN LATERAL (
    SELECT count(*) AS cnt_90d,
           (array_agg(o.amount ORDER BY o.created_at DESC))[1] AS last_amount
    FROM orders o
    WHERE o.customer_id = c.id
      AND o.created_at > now() - interval '90 days'
) s
WHERE c.segment = 'kurumsal' AND c.region = 'marmara'
  AND NOT EXISTS (SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id)
ORDER BY s.cnt_90d DESC, c.id
LIMIT 20;
```

```
 Limit (actual rows=20 loops=1)
   Buffers: shared hit=2619 read=582
   ->  Sort (Sort Key: (count(*)) DESC, c.id)  top-N heapsort
         ->  Nested Loop (actual rows=280 loops=1)
               ->  Hash Anti Join (actual rows=280 loops=1)
                     Hash Cond: (c.id = b.customer_id)
                     ->  Seq Scan on customers c (actual rows=285 loops=1)
                     ->  Hash  ->  Seq Scan on blocked_customers b (actual rows=2000 loops=1)
               ->  Aggregate (actual rows=1 loops=280)
                     ->  Index Scan using orders_customer_created_idx on orders o (actual rows=5 loops=280)
                           Index Cond: ((customer_id = c.id) AND (created_at > (now() - '90 days'::interval)))
 Execution Time: 18.496 ms        (ilk denemede 11.378 ms)

 eksik | fazla | satir
-------+-------+-------
     0 |     0 |    20
```

- CTE yok: 493k satırlık ara sonuç hiç oluşmuyor.
- İki SubPlan yerine **tek LATERAL**: müşteri başına tek bir index range scan (`customer_id = c.id AND created_at > ...`), ortalama 5 satır. Sayım ve son tutar aynı geçişte.
- `NOT EXISTS` → `Hash Anti Join`.
- `CROSS JOIN LATERAL` güvenli, çünkü GROUP BY'sız aggregate her zaman 1 satır döndürür. Siparişsiz müşteri `cnt_90d=0`, `last_amount=NULL` ile gelir. Orijinal sorgu da öyle davranıyordu.
- **7.090 ms → 11–18 ms (~400–600 kat), 7,5 GB temp → 0.**

Alternatif: `last_amount` için `array_agg` yerine ikinci bir `LATERAL (... ORDER BY created_at DESC LIMIT 1)`. O da index'ten tek satır okur. Müşteri başına sipariş sayısı çok büyükse (binlerce) bu sürüm daha iyidir, çünkü `array_agg` bütün satırları toplar.

**3. Bonus:** NULL'lı satır eklenince orijinal sorgu `NOT IN` yüzünden **0 satır** döndürür, çözüm yine aynı 20 satırı döndürür. `CustomerPanelRepositoryTest.karaListedekiMusteriGelmez_blockedTablosundaNullOlsaBile` tam olarak bunu test ediyor.

</details>
