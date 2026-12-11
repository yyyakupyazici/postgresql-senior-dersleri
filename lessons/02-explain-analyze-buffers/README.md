# Ders 02 — EXPLAIN ve EXPLAIN (ANALYZE, BUFFERS) Okumak

> ⏱️ Süre: ~30 dk (15 dk okuma + 15 dk demo)  
> 🎯 Hedef: Bir plana bakıp 60 saniyede şu üç soruyu cevaplayabilmek: **Zaman nereye gitti? Planner nerede yanıldı? Kaç sayfa okundu?**

"Sorgu yavaş" diye gelen her ticket'ın ilk adımı aynı: planı al ve oku. Mid seviye geliştirici `EXPLAIN` çıktısında "Seq Scan var, index ekleyelim" der. Senior ise önce **tahmin edilen satır ile gerçek satırı** karşılaştırır, sonra **buffer sayısına** bakar, en son süreye. Çünkü süre o anki cache durumuna göre değişir, okunan sayfa sayısı değişmez. Yanlış plan da çoğu zaman eksik index'ten değil, yanlış satır tahmininden çıkar.

---

## 0. Hazırlık

```bash
docker compose up -d
psql -h localhost -U postgres -d dersler -f lessons/02-explain-analyze-buffers/01-setup.sql
```

`01-setup.sql` iki tablo kurar:

- `customers`: 100.000 satır
- `orders`: 1.000.000 satır, ~118 MB. `status` dağılımı bilerek çarpık: DELIVERED %89,6, SHIPPED %8,3, PENDING %2, FAILED %0,1.

Ardından `customer_id`, `created_at` ve `status` kolonlarına index ekler ve `VACUUM ANALYZE` çalıştırır.

```
  relname  | relpages | reltuples |  size
-----------+----------+-----------+---------
 customers |      925 |    100000 | 7400 kB
 orders    |    15152 |   1000000 | 118 MB
```

> Bu dersteki tüm çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.15, `shared_buffers=128MB`, `track_io_timing=on`, 2 CPU) gerçekten çalıştırılarak alındı. O ortamda Docker yoktu, bu yüzden `initdb` + `pg_ctl` ile kurulu PostgreSQL kullanıldı. Senin makinende süreler farklı çıkar, ama plan şekilleri, satır sayıları ve buffer sayıları aynı ya da çok yakın olur. SQL dosyalarını **sırayla** çalıştır (`02` → `06`).

---

## 1. Düz `EXPLAIN`: planner'ın tahmini

`EXPLAIN` sorguyu **çalıştırmaz**. Sadece planner'ın seçtiği planı ve o plan için yaptığı tahminleri gösterir.

```sql
EXPLAIN SELECT * FROM orders;
```
```
 Seq Scan on orders  (cost=0.00..25152.00 rows=1000000 width=80)
```

| Alan | Anlamı |
|---|---|
| `cost=0.00..25152.00` | **startup cost .. total cost.** Birim milisaniye değil, soyut bir "maliyet birimi" (1 = bir sayfayı sıralı okumak). Startup, ilk satırı üretmeden önceki maliyet. Total, tüm satırları üretmenin maliyeti. |
| `rows=1000000` | Bu node'un üreteceği **tahmini** satır sayısı |
| `width=80` | Ortalama satır genişliği (byte). Sort ve hash için bellek tahmininde kullanılır |

### Cost sihir değil, formül

```sql
SET max_parallel_workers_per_gather = 0;   -- formülü net görmek için (sadece bu oturumda)
EXPLAIN SELECT * FROM orders WHERE amount > 499;
```
```
 Seq Scan on orders  (cost=0.00..27652.00 rows=2003 width=80)
   Filter: (amount > '499'::numeric)
```
```
 relpages | reltuples | seq_page_cost | cpu_tuple_cost | cpu_operator_cost | seqscan_cost | seqscan_with_filter_cost
----------+-----------+---------------+----------------+-------------------+--------------+--------------------------
    15152 |     1e+06 |             1 |           0.01 |            0.0025 |        25152 |                    27652
```

`15152 × 1.0 (sayfa) + 1.000.000 × 0.01 (satır) + 1.000.000 × 0.0025 (filtre operatörü) = 27652`. Birebir tutuyor.

Buradan iki pratik sonuç çıkıyor:

1. Planner'ın kararları `pg_class.relpages/reltuples` ve `pg_statistic` değerlerine dayanır. **İstatistik bayatsa cost da yanlıştır** (bkz. bölüm 4).
2. `random_page_cost` (varsayılan 4.0) gibi parametreler index ile seq scan arasındaki dengeyi değiştirir. SSD'de genelde 1.1–1.5'e çekilir (Ders 21).

### Startup cost neden önemli?

```
 Sort  (cost=213681.84..216181.84 rows=1000000 width=80)          ← ilk satır için tüm girdiyi sıralamalı
   Sort Key: amount
   ->  Seq Scan on orders  (cost=0.00..25152.00 rows=1000000 width=80)

 Limit  (cost=0.42..0.84 rows=10 width=80)                         ← ilk 10 satır neredeyse bedava
   ->  Index Scan using orders_created_at_idx on orders  (cost=0.42..41135.43 rows=1000000 width=80)
```

`LIMIT` olduğunda planner, startup cost'u düşük olan planı tercih eder (index zaten sıralı veriyor). `ORDER BY created_at LIMIT 10` ile `ORDER BY amount LIMIT 10` arasındaki fark tam olarak budur: birinde sıralı bir index var, diğerinde yok.

### Paralel plan okurken

```
 Gather  (cost=1000.00..21560.63 rows=2003 width=80)
   Workers Planned: 2
   ->  Parallel Seq Scan on orders  (cost=0.00..20360.33 rows=835 width=80)
```

`Parallel Seq Scan` altındaki `rows=835` **işçi başına** tahmin. Leader de çalıştığı için toplam yaklaşık 2,4 katı oluyor (2003). Bölüm 3'te `ANALYZE` çıktısında aynı şeyi `loops=3` olarak göreceksin.

---

## 2. Scan türleri: aynı tablo, farklı seçicilik

`03-scan-turleri.sql` içindeki sorgular. Hepsi `EXPLAIN (ANALYZE, BUFFERS)` ile çalıştırıldı, yani **gerçekten çalıştılar**.

| Scan | Ne zaman | Plan içinde dikkat edilecek satırlar |
|---|---|---|
| **Seq Scan** | Satırların büyük kısmı lazım, ya da uygun index yok | `Filter`, `Rows Removed by Filter` |
| **Index Scan** | Az satır, ya da index sırası işe yarıyor (ORDER BY / LIMIT) | `Index Cond`, her satır için heap'e gider |
| **Index Only Scan** | İstenen tüm kolonlar index'te, sayfalar visibility map'te "all-visible" | `Heap Fetches` (0'a yakın olmalı) |
| **Bitmap Index + Bitmap Heap Scan** | Orta seçicilik. Önce TID'leri toplar, sonra heap'i **fiziksel sırayla** bir kez okur | `Heap Blocks: exact / lossy`, `Recheck Cond` |

### (a) PK ile tek satır → Index Scan
```
 Index Scan using orders_pkey on orders  (cost=0.42..8.44 rows=1 width=80) (actual time=0.106..0.107 rows=1 loops=1)
   Index Cond: (id = 500000)
   Buffers: shared hit=4 read=3
```
7 sayfa okundu: B-tree'nin 3 seviyesi + 1 heap sayfası. Bir kısmı cache'teydi (hit), bir kısmı değildi (read).

### (b) Bir günlük aralık → Index Scan, (c) aynı aralık sadece index kolonu → Index Only Scan
```
 Index Scan using orders_created_at_idx on orders  (cost=0.42..172.17 rows=3637 width=80) (actual time=0.057..0.870 rows=3456 loops=1)
   Buffers: shared hit=53 read=12
 Execution Time: 1.040 ms

 Index Only Scan using orders_created_at_idx on orders  (cost=0.42..113.17 rows=3637 width=8) (actual time=0.052..0.425 rows=3456 loops=1)
   Heap Fetches: 0
   Buffers: shared hit=13
 Execution Time: 0.544 ms
```
3.456 satır için sadece 65 sayfa okundu, çünkü `created_at` tablonun fiziksel sırasıyla korele (satırlar insert sırasıyla yazıldı). Index Only Scan'de heap'e hiç gidilmedi (`Heap Fetches: 0`), sayfa sayısı 65'ten 13'e indi. Bunun için visibility map'in güncel olması gerekir, yani VACUUM. Ayrıntısı Ders 03'te.

### (d) Satırların %2'si ama sayfaların %100'ü → Bitmap Heap Scan
```
 Bitmap Heap Scan on orders  (cost=227.68..16440.03 rows=20033 width=80) (actual time=6.349..48.588 rows=20000 loops=1)
   Recheck Cond: (status = 'PENDING'::text)
   Heap Blocks: exact=15151                  ← tablo 15152 sayfa!
   Buffers: shared hit=15078 read=93
   ->  Bitmap Index Scan on orders_status_idx  (...) (actual time=3.919..3.920 rows=20000 loops=1)
         Buffers: shared hit=19 read=1
```
🔥 **Prod dersi:** "Satırların sadece %2'sini çekiyorum, index kesin hızlandırır" düşüncesi yanlış olabilir. PENDING satırları her 50 satırda bir (her sayfada ~1 tane) dağıldığı için **neredeyse her sayfa** okundu. Önemli olan satır yüzdesi değil, **dokunulan sayfa yüzdesi**. `Heap Blocks` satırı bunu sana doğrudan söyler.

### (e) %90 seçicilik → Seq Scan, (e2) aynı filtre ama `count(*)` → Index Only Scan
```
 Parallel Seq Scan on orders  (cost=0.00..20360.33 rows=374125 width=6) (actual time=0.015..112.243 rows=298667 loops=3)
   Filter: (status = 'DELIVERED'::text)
   Rows Removed by Filter: 34667
   Buffers: shared hit=15152

 Parallel Index Only Scan using orders_status_idx on orders  (...) (actual time=0.029..45.465 rows=298667 loops=3)
   Heap Fetches: 0
   Buffers: shared hit=771
```
Aynı WHERE koşulu ama farklı SELECT listesi, farklı plan. `avg(amount)` heap'teki `amount` kolonuna ihtiyaç duyar. `count(*)` ise sadece index'e bakarak cevaplanabilir: 15.152 yerine 771 sayfa.

### (f) Index olmayan kolon → Seq Scan + "Rows Removed by Filter"
```
 Gather  (...) (actual time=1.074..141.718 rows=109 loops=1)
   ->  Parallel Seq Scan on orders  (cost=0.00..21402.00 rows=48 width=80) (actual time=4.274..132.027 rows=36 loops=3)
         Filter: ((amount >= '100'::numeric) AND (amount <= 100.05))
         Rows Removed by Filter: 333297
         Buffers: shared hit=15152
```
109 satır döndürmek için ~1M satır okunup çöpe atıldı. **"Rows Removed by Filter" döndürülen satırdan kat kat büyükse**, bu index (ya da daha iyi bir index) adayıdır.

---

## 3. `ANALYZE`: gerçek değerler ve `loops` tuzağı

`EXPLAIN ANALYZE` her node için şunu ekler: `(actual time=STARTUP..TOTAL rows=N loops=L)`.

- `actual time` milisaniye cinsindendir ve **döngü başına ortalamadır**.
- `rows` da **döngü başına ortalamadır**.
- Node'un gerçek toplamı = değer × `loops`.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.email, o.id, o.amount
FROM customers c JOIN orders o ON o.customer_id = c.id
WHERE c.id BETWEEN 1 AND 50;
```
```
 Nested Loop  (cost=0.72..2641.35 rows=550 width=35) (actual time=0.054..1.990 rows=511 loops=1)
   Buffers: shared hit=666 read=1
   ->  Index Scan using customers_pkey on customers c  (...) (actual time=0.038..0.045 rows=50 loops=1)
         Buffers: shared hit=5 read=1
   ->  Index Scan using orders_customer_id_idx on orders o  (cost=0.42..47.74 rows=11 width=22) (actual time=0.005..0.037 rows=10 loops=50)
         Index Cond: (customer_id = c.id)
         Buffers: shared hit=661
```

İç node "rows=10, 0.037 ms" diyor. Bu sayılar küçük görünüyor ama aslında **50 kez × ~10 satır = ~500 satır** ve **50 × 0.037 ≈ 1.85 ms** demek. Buffers ise döngü başına değil, **toplamdır** (661).

Tahmin per-loop `rows=11`, gerçek per-loop `rows=10`: planner haklı çıkmış. Ama `loops=50000` gördüğünde dur ve çarp. Bir sonraki bölüm tam olarak bunu anlatıyor.

Diğer önemli satırlar:

| Satır | Ne anlatır |
|---|---|
| `Rows Removed by Filter` | Okunup atılan satırlar (index adayı) |
| `Rows Removed by Index Recheck` | Bitmap lossy olmuş, `work_mem` küçük olabilir |
| `Heap Fetches` | Index Only Scan heap'e gitmek zorunda kaldı, VACUUM/visibility map sorunu |
| `Sort Method: external merge Disk: …` | Sort `work_mem`'e sığmadı, diske taştı |
| `Batches: N` (Hash, N>1) | Hash join diske taştı |
| `Workers Planned: 2 / Workers Launched: 0` | Paralel işçi bulunamadı (`max_parallel_workers` doymuş) |
| `Planning Time` vs `Execution Time` | Çok join'li sorgularda planlama da pahalı olabilir |

---

## 4. Asıl mesele: `rows` tahmini vs gerçek

Planner, join algoritmasını, join sırasını ve index kullanıp kullanmayacağını **satır tahminine** göre seçer. Tahmin 1 iken gerçek 50.000 ise, seçilen plan 1 satır için optimize edilmiştir ve 50.000 satırda çöker.

`04-loops-ve-tahmin.sql`: Autovacuum'u sadece bu demo için kapatıp 50.000 siparişi istatistikte hiç olmayan bir duruma (`REFUNDED`) çekiyoruz. Prod'da bunun karşılığı: büyük bir batch job, yeni bir enum değeri, ya da bir tabloya toplu import yapıldıktan hemen sonra gelen sorgular.

**ANALYZE öncesi** (bayat istatistik):
```
 GroupAggregate  (cost=16.76..16.79 rows=1 width=43) (actual time=144.504..155.408 rows=5 loops=1)
   Buffers: shared hit=149563 read=1197 written=1197
   ->  Sort  (cost=16.76..16.77 rows=1 width=9) (actual time=142.271..145.881 rows=50000 loops=1)
         ->  Nested Loop  (cost=0.72..16.75 rows=1 width=9) (actual time=0.056..128.405 rows=50000 loops=1)
               ->  Index Scan using orders_status_idx on orders o  (cost=0.42..8.44 rows=1 width=14) (actual ... rows=50000 loops=1)
                     Index Cond: (status = 'REFUNDED'::text)
               ->  Index Scan using customers_pkey on customers c  (cost=0.29..8.31 rows=1 width=11) (actual time=0.002..0.002 rows=1 loops=50000)
                     Buffers: shared hit=148803 read=1197 written=1197
 Execution Time: 155.468 ms
```

**`ANALYZE orders;` sonrası:**
```
 HashAggregate  (cost=20759.37..20759.44 rows=5 width=43) (actual time=89.809..89.816 rows=5 loops=1)
   Buffers: shared hit=1682
   ->  Hash Join  (cost=3750.80..20380.62 rows=50500 width=9) (actual time=38.817..77.500 rows=50000 loops=1)
         ->  Bitmap Heap Scan on orders o  (cost=575.80..17073.05 rows=50500 width=14) (actual ... rows=50000 loops=1)
               Heap Blocks: exact=715
         ->  Hash  (...) (actual ... rows=100000 loops=1)
               Buckets: 131072  Batches: 1  Memory Usage: 5712kB
               ->  Seq Scan on customers c  (...)
 Execution Time: 89.903 ms
```

| | Önce | Sonra |
|---|---|---|
| `orders` tahmini / gerçek | **1** / 50.000 | 50.500 / 50.000 |
| Join | Nested Loop (iç taraf 50.000 kez) | Hash Join |
| Okunan sayfa | **150.760** | **1.682** |
| Süre | 155 ms | 90 ms |

Süre farkı "sadece" 1,7 kat. Ama sayfa farkı **90 kat**. Tablo büyüdükçe ya da veri cache'te olmadığında süre farkı da bu orana yaklaşır. Bu yüzden **buffer sayısı süreden daha güvenilir bir ölçüttür**. Ayrıca `written=1197` satırına dikkat: bir SELECT diske yazdı. Backend, yeni sayfaya yer açmak için kirli sayfaları kendisi diske yazmak zorunda kaldı. Bu, `shared_buffers` küçük ya da checkpoint/bgwriter geride demektir (Ders 21).

> Heap Blocks'un 15.151 değil 715 çıkması da ilginç: UPDATE edilen satırların yeni versiyonları tablonun sonundaki boş sayfalara yazıldı (Ders 01: UPDATE = yeni tuple). Yani 50.000 satır fiziksel olarak art arda dizildi.

### Planı okuma algoritması (bunu ezberle)

1. **En içteki (en alttaki) node'lardan başla, yukarı çık.** Her node'da `rows` (tahmin) ile `actual rows` değerini karşılaştır.
2. **Tahminin ilk kez 10 kattan fazla saptığı node'u bul.** Üstündeki her şey bu yanlış bilgiyle planlanmıştır. Sorunun kökü oradadır, yavaş görünen üst node'da değil.
3. Sapmanın sebebini sınıflandır:
   - **Bayat istatistik** → `ANALYZE`, autovacuum ayarları (Ders 07, 17)
   - **Korele kolonlar** (`country='TR' AND city='İstanbul'`) → extended statistics (Ders 07)
   - **Fonksiyon/ifade** (`lower(email) = ...`, `created_at::date = ...`) → expression index veya sorguyu yeniden yazmak (Ders 04, 09)
   - **Generic plan / parametre** → bölüm 6
4. Sonra **zamanın nereye gittiğine** bak: `actual total time × loops` en büyük olan node hangisi?
5. **Buffers**: `read` yüksekse I/O, `hit` yüksekse CPU/bellek. `temp` varsa `work_mem`.

---

## 5. `BUFFERS`: sayfa muhasebesi

| Sayaç | Anlamı |
|---|---|
| `shared hit` | Sayfa `shared_buffers`'ta bulundu |
| `shared read` | `shared_buffers`'ta yoktu, OS'ten istendi. OS page cache'ten de gelmiş olabilir, diskten de; `I/O Timings` bunu ayırt etmeye yardım eder |
| `shared dirtied` | Bu sorgu sayfayı değiştirdi (UPDATE, ya da SELECT'in hint bit yazması) |
| `shared written` | Bu backend kirli sayfayı **kendisi** diske yazdı (kötü işaret) |
| `temp read/written` | Sort/hash/materialize `work_mem`'e sığmadı, geçici dosyaya taştı |
| `I/O Timings` | `track_io_timing=on` ise okuma ve yazmada harcanan gerçek ms |

> 1 buffer = 8 KB. `shared hit=150000` ≈ 1,2 GB bellek trafiği demek. "Cache'ten okuyor, sorun yok" deme: 150k sayfayı cache'ten okumak da CPU yakar ve lock/latch rekabeti yaratır.

### Sort diske taşınca (`05-buffers-ve-temp.sql`)

```
-- work_mem = 4MB
 Sort  (...) (actual time=1523.805..1673.672 rows=1000000 loops=1)
   Sort Method: external merge  Disk: 24464kB
   Buffers: shared hit=10779 read=5860, temp read=6114 written=6129
   I/O Timings: shared read=14.309, temp read=14.848 write=38.408
 Execution Time: 1755.833 ms

-- work_mem = 64MB
 Sort  (...) (actual time=1103.026..1274.237 rows=1000000 loops=1)
   Sort Method: quicksort  Memory: 63639kB
   Buffers: shared hit=10805 read=5828
 Execution Time: 1316.581 ms

-- work_mem = 4MB ama LIMIT 20
 Limit  (...) (actual time=317.468..317.474 rows=20 loops=1)
   ->  Sort  (...)
         Sort Method: top-N heapsort  Memory: 26kB
 Execution Time: 317.500 ms
```

Gözlemler:
- Diskteki sort 24 MB, ama bellekte aynı veri 63 MB tuttu. Bellek içi format daha "şişman"dır, `work_mem`'i diskteki boyuta göre ayarlama.
- Burada fark sadece ~%30, çünkü temp dosyası OS cache'te kaldı. Yavaş diskte ve aynı anda 50 bağlantı bunu yaparken fark çok daha büyük olur.
- **Asıl çözüm genelde `work_mem` artırmak değildir.** Ya `LIMIT` ile top-N'e çevir, ya da sıralamayı bir index'e yaptır. `work_mem` **her sort/hash node'u başına, bağlantı başına** ayrılır: 200 bağlantı × 3 node × 64 MB = 38 GB (Ders 08, 21).
- ⚠️ Ölçüm gürültüsü: aynı sorgunun ilk çalıştırması 4.572 ms, sonraki ikisi 1.756 ms ve 1.725 ms sürdü. İlk çalıştırmada JIT derlemesi 126 ms tuttu ve cache soğuktu. **Bir sonuca varmadan önce sorguyu 2–3 kez çalıştır.** Cost'u `jit_above_cost`'u (100.000) aşan sorgularda planın altında `JIT:` bölümünü görürsün. OLTP'de JIT çoğu zaman zarar verir (Ders 21).

### Soğuk vs sıcak cache
```
 Aggregate (...) (actual time=13.308..13.309 rows=1 loops=1)
   Buffers: shared read=925          ← önceki büyük sort customers sayfalarını shared_buffers'tan atmıştı
   I/O Timings: shared read=3.035

 Aggregate (...) (actual time=10.240..10.241 rows=1 loops=1)
   Buffers: shared hit=925           ← ikinci çalıştırma: hepsi cache'ten
```
Toplam (925) iki çalıştırmada da aynı, sadece hit/read dağılımı değişti. Plan karşılaştırırken **hit + read toplamına** bak.

---

## 6. Prod'da EXPLAIN kullanırken (`06-dml-generic-plan-json.sql`)

### 6a. `EXPLAIN ANALYZE` sorguyu çalıştırır, DML dahil!
```sql
BEGIN;
EXPLAIN (ANALYZE, BUFFERS, WAL)
UPDATE orders SET note = 'checked' WHERE status = 'FAILED';
ROLLBACK;
```
```
 Update on orders  (cost=0.42..1793.97 rows=0 width=0) (actual time=10.618..10.619 rows=0 loops=1)
   Buffers: shared hit=4615 read=395 dirtied=509
   WAL: records=1000 bytes=114000
   ->  Index Scan using orders_status_idx on orders  (...) (actual ... rows=1000 loops=1)
```
`WAL` opsiyonu (PG13+) sorgunun ürettiği WAL'ı gösterir: 1.000 satır için 1.000 kayıt, ~114 KB. Replikasyon ve Debezium lag'ini konuşurken (Ders 22, 27) bu sayılar önemli olacak. ROLLBACK etsen bile **WAL üretilmiştir**, replica'lara ve slot'lara gider.

Ayrıca: 2 saat süren bir sorguda `EXPLAIN ANALYZE` de 2 saat sürer. Prod'da önce düz `EXPLAIN`, sonra `SET statement_timeout` ile korunarak `ANALYZE`. Ya da auto_explain kullan (Ders 10).

### 6b. Ölçmenin maliyeti: `TIMING OFF`
```
EXPLAIN (ANALYZE)             → Execution Time: 171.886 ms
EXPLAIN (ANALYZE, TIMING OFF) → Execution Time: 148.037 ms   (actual rows hâlâ var, süre yok)
```
Her satır için saat okumak overhead yaratır (bazı sanallaştırılmış ortamlarda çok daha fazla). Sadece satır sayılarını görmek istiyorsan `TIMING OFF` kullan. auto_explain'de de `log_timing=off` aynı amaca hizmet eder.

### 6c. `SETTINGS`: "bende hızlı, prod'da yavaş" tartışmasını bitirir
```
 Index Scan using orders_customer_id_idx on orders  (cost=0.42..13.82 rows=11 width=80)
   Index Cond: (customer_id = 42)
 Settings: random_page_cost = '1.1', work_mem = '32MB'
```
Plana etki eden ve varsayılandan farklı olan ayarları planın altına yazar. Ticket'a plan yapıştırırken her zaman ekle.

### 6d. Uygulaman değer değil **parametre** gönderir: generic plan
JDBC sorguları `WHERE status = $1` şeklinde gider. PostgreSQL bir prepared statement'ı ilk 5 çalıştırmada **custom plan** ile (değeri bilerek) planlar. Sonra **generic plan**'ın (değeri bilmeden yapılan planın) maliyeti custom planların ortalamasından kötü değilse ona geçer. pgjdbc de varsayılan olarak 5. çalıştırmadan sonra (`prepareThreshold=5`) server-side prepared statement kullanır.

PG16+ ile generic planı doğrudan görebilirsin:
```sql
EXPLAIN (GENERIC_PLAN) SELECT * FROM orders WHERE status = $1;
```
```
 Bitmap Heap Scan on orders  (cost=2885.93..22643.92 rows=250000 width=80)   ← "4 değer var, her biri 1/4" varsayımı
   Recheck Cond: (status = $1)
```
```sql
EXPLAIN SELECT * FROM orders WHERE status = 'FAILED';
```
```
 Index Scan using orders_status_idx on orders  (cost=0.42..1793.97 rows=1267 width=80)
```

Prepared statement ile:
```
   name    | generic_plans | custom_plans
-----------+---------------+--------------
 by_status |             0 |            6      ← planner generic'e geçmemeyi seçti (generic daha pahalı)

-- custom plan:                Index Scan ...  Execution Time: 1.676 ms
-- force_generic_plan ile:     Gather → Parallel Bitmap Heap Scan (rows=250000 tahmini, gerçek 1000)
--                             Execution Time: 14.096 ms   (8 kat yavaş)
```
Burada planner doğru kararı verdi ve custom planda kaldı. Ama çarpık dağılımlı kolonlarda (tenant_id, status) **ilk 5 çağrı küçük bir değerle, sonrakiler büyük bir değerle** gelirse ya da tersi olursa, generic plan prod'da "bir anda yavaşladı" vakası yaratır. Teşhis: `pg_prepared_statements.generic_plans`, `plan_cache_mode`, auto_explain. Ayrıntılar Ders 10 ve 18'de.

### 6e. `FORMAT JSON`
Araçlar için: [explain.dalibo.com](https://explain.dalibo.com), pgMustard, ve aşağıdaki Spring örneğindeki plan regresyon testleri. Gerçek çıktıdan bir parça:
```json
"Node Type": "Index Scan", "Index Name": "orders_pkey", "Plan Rows": 1, "Actual Rows": 1, "Actual Loops": 1,
"Shared Hit Blocks": 4, "Shared Read Blocks": 3, "I/O Read Time": 0.023, ...
```

---

## 7. Sık yapılan hatalar ve anti-patternler

1. **Sadece `EXPLAIN` ile karar vermek.** Tahmin ile gerçeği karşılaştırmadan sorunu bulamazsın. Mümkünse her zaman `ANALYZE, BUFFERS` kullan.
2. **Sadece `Execution Time`'a bakmak.** Cache durumuna göre 10 kat oynar. Buffer toplamı daha istikrarlıdır.
3. **`loops`'u görmezden gelmek.** `actual time=0.002 ... loops=50000` masum görünür, ama 50.000 kez çalışmış demektir.
4. **"Seq Scan = kötü" refleksi.** Tablonun %90'ını okuyacaksan Seq Scan doğru plandır. Küçük tabloda da öyle.
5. **Psql'de literal değerle test edip uygulamadaki parametreli sorguyu unutmak.** Generic plan, tip dönüşümü (ör. `bigint` kolona `numeric` parametre gelmesi index'i devre dışı bırakır) ve `search_path` farkları psql'de görünmez.
6. **Prod'da DML'i `EXPLAIN ANALYZE` ile transaction dışında çalıştırmak.** Veri değişir. Hiç gerçekleşmemiş bir "silme testi" olmaz.
7. **Boş/küçük dev veritabanında plan değerlendirmek.** 1.000 satırlık tabloda her şey Seq Scan'dir. Plan ancak gerçekçi hacimde ve gerçekçi dağılımda anlamlıdır (bu yüzden tüm derslerde `generate_series` var).
8. **Ölçümden önce `ANALYZE` çalıştırmamak.** Büyük bir yüklemeden hemen sonra plan almak, yanlış teşhisin klasik sebebidir.
9. **Planı tek seferlik ölçüp sonuca varmak.** JIT ve soğuk cache ilk ölçümü bozar.

---

## 8. Spring Boot tarafı

### 8.1 Uygulamanın gerçekten gönderdiği SQL'i yakala
```yaml
# application.yml (dev / teşhis profili)
logging:
  level:
    org.hibernate.SQL: DEBUG                       # SQL metni
    org.hibernate.orm.jdbc.bind: TRACE             # Hibernate 6: bind parametreleri
    org.springframework.jdbc.core.JdbcTemplate: DEBUG
    org.springframework.jdbc.core.StatementCreatorUtils: TRACE   # JdbcTemplate parametreleri
spring:
  jpa:
    properties:
      hibernate.format_sql: true
```
`spring.jpa.show-sql=true` kullanma. stdout'a basar, parametreleri göstermez. Prod'da SQL loglamak yerine **pg_stat_statements + auto_explain** kullan (Ders 10).

### 8.2 Plan regresyon testi (örnek proje)
[`examples/02-explain-analyze-buffers`](../../examples/02-explain-analyze-buffers):

- `PlanInspector`: Sorguyu **aynı JDBC parametreleriyle** `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` olarak çalıştırır. Bunu her zaman rollback edilen bir transaction içinde yapar (`status.setRollbackOnly()`), böylece DML güvenlidir.
- `PlanRegressionTest`:
  - Kritik sorgu `orders_customer_id_idx` kullanıyor mu, `orders` üzerinde Seq Scan var mı, kaç sayfa okunuyor (`< 100`) diye kontrol eder. **Süreyi assert etmez**, çünkü CI'da kırılgan olur.
  - Bayat istatistiği "en kötü tahmin hatası > 100 kat" olarak yakalar, `ANALYZE` sonrası `< 10` kat olduğunu doğrular.
  - EXPLAIN ANALYZE ile yapılan UPDATE'in geri alındığını doğrular.

```java
PlanReport plan = inspector.analyze(OrderQueries.RECENT_ORDERS_SQL, 42L, 20);
assertThat(plan.hasSeqScanOn("orders")).isFalse();
assertThat(plan.nodes()).anyMatch(n -> "orders_customer_id_idx".equals(n.indexName()));
assertThat(plan.totalSharedBlocks()).isLessThan(100);
```

> ⚠️ **Dürüst not:** Bu ders hazırlanırken çalışma ortamımda Maven Central'a erişim kapalıydı ve Docker da yoktu. Bu yüzden `mvn -q verify` **çalıştırılamadı**. Yapabildiklerim şunlar oldu:
> (1) Testlerdeki SQL'leri (seed, plan, bayat istatistik senaryosu) aynı hacimle PostgreSQL 16.15'te çalıştırıp assertion eşiklerini doğruladım: index sorgusu 15 buffer okudu; tahmin hatası ANALYZE öncesi 10.000 kat, sonrası ~1 kat çıktı.
> (2) `PlanInspector`'ın JSON ayrıştırma mantığını gerçek Jackson ile derleyip `PlanInspectorParseTest`'teki değerlerle çalıştırdım; beklenen sonuçlar çıktı.
>
> Kendi makinende `mvn -q verify` ile çalıştır. Hata çıkarsa bir sonraki derste düzeltelim.

### 8.3 Parametre tipleri planı değiştirir
- `bigint` kolona `BigDecimal` / `numeric` parametre bağlarsan karşılaştırma `numeric` üzerinden yapılır ve **index kullanılmaz**. Entity alanının tipi kolon tipiyle aynı olmalı (`Long` ↔ `bigint`).
- `uuid` kolona `String` gönderiyorsan pgjdbc `varchar` olarak bağlar ve hata alırsın. Ya `UUID` tipini kullan, ya da `stringtype=unspecified` ayarını bilerek aç.
- Bir sorgu psql'de hızlı ama uygulamada yavaşsa ilk şüphelin **generic plan** ve **tip dönüşümü** olsun.

---

## 9. Prod kontrol listesi

- [ ] `track_io_timing = on` (I/O Timings için; modern donanımda overhead'i ihmal edilebilir, emin değilsen `pg_test_timing` ile ölç)
- [ ] Yavaş sorgu ticket'ına plan eklerken: `EXPLAIN (ANALYZE, BUFFERS, SETTINGS)` (+ DML ise `WAL`, `BEGIN/ROLLBACK` içinde)
- [ ] Planı okurken sıra: **tahmin vs gerçek → loops → buffers → süre**
- [ ] 10 kattan büyük tahmin sapmasının kökü bulundu (istatistik / korelasyon / ifade / generic plan)
- [ ] Prod'da `EXPLAIN ANALYZE` öncesi `SET statement_timeout` ayarlandı
- [ ] Toplu yükleme / büyük batch sonrası `ANALYZE` çalıştırılıyor
- [ ] Kritik sorgular için plan regresyon testi var (buffer + node tipi üzerinden)
- [ ] `temp_blks_written` ve `Sort Method: external` izleniyor (Ders 10: `pg_stat_statements`)
- [ ] Uygulama parametre tipleri kolon tipleriyle uyumlu

---

## 10. Mini quiz

1. `Index Scan ... (actual time=0.004..0.006 rows=3 loops=20000)` gördün. Bu node toplam kaç satır üretti, yaklaşık kaç ms harcadı?
2. Bir sorgu satırların %2'sini döndürüyor ama Bitmap Heap Scan tablonun neredeyse tüm sayfalarını okuyor. Bu nasıl olabilir, plan çıktısında hangi satır bunu gösterir?
3. `EXPLAIN` ile `EXPLAIN ANALYZE` arasındaki temel fark nedir? Prod'da `DELETE` için `EXPLAIN ANALYZE` çalıştırırken ne yaparsın?
4. Plan en üstte 2 saniye gösteriyor. En alttaki `Index Scan` node'unda `rows=1` tahmin, `actual rows=80000`. Sorunun kökü neresidir, ilk olarak neyi kontrol edersin?
5. Psql'de literal değerle 2 ms süren sorgu, uygulamada (JDBC) bir süre sonra 300 ms'ye çıkıyor. En olası iki sebep nedir, nasıl doğrularsın?

## 11. Alıştırma

`orders` tablosunda şu sorguyu ele al:

```sql
SELECT o.id, o.amount, c.email
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.created_at >= '2026-06-01' AND o.created_at < '2026-06-08'
  AND c.country = 'TR'
ORDER BY o.amount DESC
LIMIT 50;
```

1. `EXPLAIN (ANALYZE, BUFFERS, SETTINGS)` ile planı al. Her node için tahmin/gerçek oranını tablo halinde yaz.
2. Zamanın en çok harcandığı node'u ve en çok buffer okunan node'u bul. Aynı node mu?
3. `SET work_mem = '256kB'` ile tekrar çalıştır. Planda ne değişti (Sort Method, Hash Batches, temp)?
4. `LIMIT 50`'yi kaldır ve farkı açıkla (startup cost, Sort Method).
5. Bonus: `customers.country` için `c.country = 'TR'` tahmini doğru mu? Neden doğru/yanlış olduğunu `pg_stats` ile göster.

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. Değerler döngü başına ortalamadır. Toplam ≈ 3 × 20.000 = **60.000 satır**. Süre ≈ 0,006 ms × 20.000 = **~120 ms**. Bu tipik bir Nested Loop iç tarafıdır. Dış taraftaki satır tahmini muhtemelen 20.000'den çok daha düşüktü.
2. Satırlar tabloya dağılmıştır (her sayfada birkaç tane), bu yüzden %2 satır, %100 sayfaya karşılık gelir. Plandaki `Heap Blocks: exact=N` (ve `Buffers`) satırı kaç heap sayfasına dokunulduğunu gösterir. Çözüm genelde daha seçici bir index (composite/partial, Ders 03–04) ya da fiziksel düzen (CLUSTER, partitioning) olur.
3. `EXPLAIN` sadece planlar, `EXPLAIN ANALYZE` sorguyu **çalıştırır** ve gerçek değerleri ölçer. DML için: `BEGIN; SET LOCAL statement_timeout = '…'; EXPLAIN (ANALYZE, BUFFERS, WAL) DELETE …; ROLLBACK;`. Lock'ların tutulduğunu ve WAL'ın rollback'e rağmen üretildiğini unutma. Mümkünse replica ya da prod kopyası üzerinde dene.
4. Kök, tahminin ilk saptığı **en alttaki node**dur. Üstündeki join ve sort seçimleri "1 satır" varsayımıyla yapıldı. İlk kontrol: `pg_stat_user_tables.last_analyze/last_autoanalyze` ve `n_mod_since_analyze` (bayat istatistik). Sonra koşulu incele: fonksiyon mu, korele kolonlar mı, parametre mi?
5. (a) **Generic plan**: 5 çalıştırmadan sonra parametreden bağımsız plana geçildi. Doğrulama: `EXPLAIN (GENERIC_PLAN)`, `pg_prepared_statements`, `plan_cache_mode=force_custom_plan` ile karşılaştırma, auto_explain. (b) **Tip uyuşmazlığı**: Parametre farklı tipte bağlanıyor ve index kullanılamıyor. Doğrulama: bind parametre logları, auto_explain çıktısındaki `Filter: ((col)::numeric = $1)` gibi cast'ler. Ek olarak: farklı `search_path`, farklı `work_mem` (rol/DB seviyesinde `SET` edilmiş olabilir; `SETTINGS` opsiyonu ile gör).

</details>

<details>
<summary><b>Alıştırma ipuçları</b></summary>

- 7 günlük aralık yaklaşık 24.000 sipariş demek. `created_at` index'i fiziksel sırayla korele olduğu için Index Scan ya da Bitmap Heap Scan ucuz olur.
- `country = 'TR'` 5 değerden biri, `pg_stats.most_common_vals/most_common_freqs` ile tahmin %20 çıkar ve doğrudur. Sapma beklenmez, çünkü veri `g % 5` ile düzgün dağıtıldı.
- Benim makinemde `LIMIT 50` ile planner zekice bir yol seçti: 7 günlük siparişleri **join'den önce** `amount DESC` ile sıraladı (`Gather Merge` → `Sort`), sonra `Nested Loop` + `Memoize` ile müşteriye bakıp 50 tane TR bulunca durdu. `Memoize` iç taraftaki sonuçları önbelleğe alan bir node'dur (PG14+). Sadece 212 sipariş işlendi, 53 ms sürdü. Kendi planında `loops=` değerine bak.
- LIMIT kaldırılınca plan `Hash Join` + üstte tam `Sort`'a döndü. `work_mem=256kB` ile benim makinemde şunlar görüldü: `Hash ... Batches: 4`, `Sort Method: external merge Disk: 232kB`, `temp read=224 written=225`.
- Zaman ile buffer her zaman aynı node'da toplanmaz. CPU ağırlıklı node (sort, hash build) zaman yer ama buffer okumaz.

</details>

---

**Sonraki ders:** 03 — B-tree index derinlemesine: composite index sırası, covering index (INCLUDE), index-only scan, visibility map.
