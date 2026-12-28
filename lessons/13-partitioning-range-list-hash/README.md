# Ders 13 — Partitioning I: range/list/hash, partition pruning, partition key seçimi

> ⏱️ Süre: ~30 dk (20 dk okuma + 10 dk demo)  
> 🎯 Hedef: Partitioning'in neyi gerçekten hızlandırdığını, neyi **yavaşlattığını** ölçerek görmek. Planda pruning'in ne zaman planlama anında, ne zaman çalışma anında (`Subplans Removed`, `never executed`) yapıldığını okumak. Pruning'i öldüren sorgu kalıplarını (kolonda fonksiyon, `LocalDateTime`, key'siz `findById`) tanımak ve partition key'i ilk seferde doğru seçmek.

Partitioning bir **index değildir**. Büyük bir tabloyu, parent'ın arkasında duran birçok küçük tabloya böler. Her partition kendi heap'i, kendi index'leri, kendi istatistiği ve kendi vacuum'u olan **ayrı bir tablodur**. Parent'ın kendi verisi yoktur, sadece satırları yönlendirir.

| Tür | Ne zaman | Pruning hangi koşulda çalışır |
|---|---|---|
| `RANGE` | Zamana bağlı veri: olay, log, sipariş, ölçüm | `=`, `<`, `>`, `BETWEEN`, `IN` |
| `LIST` | Az sayıda bilinen değer: ülke, bölge, tenant grubu | `=`, `IN` |
| `HASH` | Doğal aralığı olmayan, eşit dağıtılması gereken anahtar: `customer_id` | Sadece `=` ve `IN`. Aralık sorgusunda hiç çalışmaz |

**Neden partition'larız?** (öncelik sırasıyla)

1. **Retention:** Eski ayı `DELETE` ile değil, `DETACH` + `DROP` ile atmak. Bu derste: 335k satırlık DELETE **65 MB WAL + 40 MB vacuum WAL** üretti ve heap küçülmedi. DROP partition **171 kB WAL**, ~2 ms (3.1).
2. **Bakım birimi:** Vacuum, `REINDEX`, `ANALYZE` partition başına çalışır. Sıcak ay sık, soğuk aylar hiç vacuum'lanmaz. 2 TB'lık tek tabloda autovacuum'un bir turu saatler sürer.
3. **Pruning:** Sorgu partition key'iyle filtreliyorsa ilgisiz partition'lar plana hiç girmez.

**Neden partition'lamayız?** Partitioning "sorgularım hızlansın" için **kötü bir sebeptir**. Doğru index'i olan bir sorgu partition'sız tabloda zaten hızlıdır. Partition key'i içermeyen her sorgu ise **daha yavaş** olur (2.2, 6).

**Prod'da ne patlar?**

- 1 Ocak 00:00'da bütün insert'ler `no partition of relation "events" found for row` hatası veriyor. Yeni yılın partition'ını açan migration unutulmuş (4.4, 7).
- Rapor sorgusu `to_char(created_at, 'YYYY-MM') = ?` ile yazılmış. Partition'a geçiş "performans için" yapıldı ama sorgu hâlâ **13 partition'ın hepsini** seq scan ediyor: 403 ms, 64k buffer. Düzgün aralıkla 30 ms (Alıştırma A).
- `repository.findById(id)` her çağrıda **bütün partition'ların PK index'ine** bakıyor. 1.000 partition'da bu tek satırlık lookup 1.000 index araması demek (Alıştırma B, 6).
- Günlük partition'a geçildi (3 yıl = 1.095 partition). Partition key'siz bir sorgu **planlamada 44 ms** harcıyor ve **2.193 lock** alıyor. Yoğun saatte `LWLock:LockManager` bekleyişleri patlıyor (6).
- `DEFAULT` partition'a aylarca "karadeniz" satırları doldu. Karadeniz için partition açmak istendiğinde komut hata veriyor. Başarılı olsa bile `DEFAULT`'u ACCESS EXCLUSIVE lock altında baştan sona tarıyor (4.2).
- Java tarafı `LocalDateTime` gönderiyor. Aynı rapor UTC'de çalışan pod'da ve İstanbul saatinde çalışan pod'da **farklı satırlar** döndürüyor (Alıştırma C).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/13-partitioning-range-list-hash
psql -h localhost -U postgres -d dersler -f 01-setup.sql          # ~15-40 sn
psql -h localhost -U postgres -d dersler -f 02-range-pruning.sql
psql -h localhost -U postgres -d dersler -f 03-retention.sql      # DELETE/DROP ROLLBACK ile geri alınır
psql -h localhost -U postgres -d dersler -f 04-list-hash.sql
psql -h localhost -U postgres -d dersler -f 05-constraint-index.sql   # bilerek hata veren komutlar var
psql -h localhost -U postgres -d dersler -f 06-partition-sayisi.sql   # 1.131 tablo açar, ~5 sn
# alıştırma: 07-alistirma.sql, çözüm: 08-alistirma-cozum.sql
```

| Tablo | Satır | Not |
|---|---|---|
| `ders13.events_plain` | 3.942.000 (696 MB, index'lerle) | 2026 yılı, 8 sn'de bir olay. Partition'sız referans |
| `ders13.events` | aynı veri | Aylık `RANGE (created_at)`, 13 partition (`2026_01` … `2027_01`), her biri ~62 MB |
| `ders13.orders_by_region` | 700.000 | `LIST (region)`: `bati`, `guney`, `DEFAULT` |
| `ders13.carts` | 800.000 | `HASH (customer_id)`, 8 partition |
| `ders13.metrics_daily` / `metrics_monthly` | 1.000.000 | 1.095 günlük vs 36 aylık partition (6. bölüm) |

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `shared_buffers=128MB`, `work_mem=4MB`, `track_io_timing=on`, `max_parallel_workers_per_gather=0`) gerçekten çalıştırılarak alındı. Okunurluk için kısalttım. Docker daemon'u ayağa kalktı ama Docker Hub'a erişim engelli olduğu için `postgres:17` imajını çekemedim; `initdb` ile kurduğum PG 16'yı kullandım. Bu dersteki davranışlar PG 17'de aynı. Süreler makineye göre oynar; plan şekilleri, buffer ve WAL büyüklükleri sabittir.

> ⚠️ Bütün dosyalar `SET timezone = 'UTC'` ile başlar (alıştırma hariç). Partition sınırları UTC ay başlarıdır. Bunun neden önemli olduğunu alıştırmada göreceksin.

---

## 1. Zihin modeli

```
                 events  (relkind = 'p', heap'i YOK)
                   │  PARTITION BY RANGE (created_at)
     ┌─────────────┼──────────────┬─────────────── ...
 events_2026_01  events_2026_02  events_2026_03          (her biri relkind = 'r', normal tablo)
 [2026-01-01,    [2026-02-01,    [2026-03-01,
  2026-02-01)     2026-03-01)     2026-04-01)            alt sınır DAHİL, üst sınır HARİÇ
```

- **Satır yönlendirme (tuple routing):** `INSERT INTO events` satırı key'ine göre doğru partition'a yazar. Uyan partition yoksa (ve DEFAULT yoksa) insert hata verir.
- **Pruning:** Planner `WHERE` koşulunu partition sınırlarıyla karşılaştırır, ilgisiz partition'ları plandan çıkarır. Üç zamanda olabilir:

| Ne zaman | Koşul | Planda nasıl görünür |
|---|---|---|
| Planlama anında | Sabit değer: `created_at >= '2026-03-01'` | İlgisiz partition'lar plana hiç girmez. Tek partition kalırsa `Append` bile yok |
| Executor başlarken (initial) | `STABLE` ifade (`now()`, `timestamp`→`timestamptz` cast'i) ya da generic plan'daki `$1` | `Append` altında `Subplans Removed: N` |
| Çalışırken (exec) | Değer başka bir düğümden geliyor: subquery sonucu, nested loop'un dış satırı | Partition'lar planda durur, çalışmayanlar `(never executed)` |

- **Index'ler:** Parent'ta açılan index "partitioned index"tir (`relkind = 'I'`). Her partition'da gerçek bir kopyası olur. **Global index yoktur.** Bu yüzden `UNIQUE`/`PK` partition key'i içermek zorundadır (5).

---

## 2. RANGE partition ve pruning (`02-range-pruning.sql`)

### 2.1 Tek ay sorgusu: partition ≠ otomatik hız (P1)

Mart ayının olay tipi dağılımı, iki tabloda da aynı sorgu:

```sql
SELECT event_type, count(*) FROM events_plain     -- ve FROM events
WHERE created_at >= '2026-03-01' AND created_at < '2026-04-01'
GROUP BY event_type;
```

```
-- Partition'sız
 HashAggregate (actual time=72.788..72.790 rows=5 loops=1)
   Buffers: shared hit=7005
   ->  Index Scan using events_plain_created_idx on events_plain (actual ... rows=334800 loops=1)
         Index Cond: ((created_at >= '2026-03-01 ...') AND (created_at < '2026-04-01 ...'))
 Execution Time: 72.842 ms

-- Partition'lı
 HashAggregate (actual time=67.411..67.413 rows=5 loops=1)
   Buffers: shared hit=32 read=5404 written=32
   ->  Seq Scan on events_2026_03 events (actual ... rows=334800 loops=1)
         Filter: ((created_at >= '2026-03-01 ...') AND (created_at < '2026-04-01 ...'))
 Execution Time: 67.440 ms
```

Nasıl okunur:

- Partition'lı planda **tek bir partition** var ve üstünde `Append` bile yok. Bu, **planlama anında** pruning. Diğer 12 partition'a hiç dokunulmadı.
- Planner partition'ın **tamamını** istediğimizi bildiği için index yerine `Seq Scan` seçti: 5.436 sayfa sıralı okuma. Partition'sız tabloda aynı iş 7.005 sayfalık index scan.
- **Süre neredeyse aynı** (72 → 67 ms). Index'i doğru olan sorguyu partitioning kayda değer hızlandırmaz. Kazanç, partition'sız tablonun index'i olmadığında ya da tablo RAM'e sığmadığında ortaya çıkar. Asıl kazanç retention ve bakımda (3. bölüm).

### 2.2 Partition key'siz sorgu: her partition'a ayrı ayrı (P2)

```sql
SELECT count(*) FROM events WHERE customer_id = 4242;
```

```
 Aggregate (actual time=0.149..0.150 rows=1 loops=1)
   Buffers: shared hit=49
   ->  Append (actual time=0.016..0.146 rows=46 loops=1)
         ->  Index Only Scan using events_2026_01_customer_id_idx on events_2026_01 events_1 (actual rows=3 loops=1)
               Index Cond: (customer_id = 4242)
               Buffers: shared hit=4
         ->  Index Only Scan using events_2026_02_customer_id_idx on events_2026_02 events_2 (actual rows=5 loops=1)
         ... (12 partition'ın her birinde ayrı index araması, her biri 4 buffer)
         ->  Seq Scan on events_2027_01 events_13 (actual rows=0 loops=1)
 Planning Time: 0.981 ms
 Execution Time: 0.210 ms

-- Partition'sız
 Aggregate (actual time=0.021..0.022 rows=1 loops=1)
   Buffers: shared hit=5
   ->  Index Only Scan using events_plain_customer_idx on events_plain (actual rows=46 loops=1)
 Planning Time: 0.042 ms
 Execution Time: 0.055 ms
```

- 13 partition × (B-tree kökünden yaprağa ~3–4 sayfa) = **49 buffer**. Partition'sız tabloda tek B-tree, **5 buffer**.
- Planlama **0,04 ms → 0,98 ms** (~23 kat). Planner 13 tabloyu ve 39 index'i açıp her biri için ayrı yol hesapladı.
- 13 partition'da bu fark mikrosaniyeler. 1.000 partition'da milisaniyelere çıkar ve saniyede binlerce çağrılan bir endpoint'te CPU'yu yer (6. bölüm).

**Kural:** Partition key'i, uygulamanın sorgularının **neredeyse hepsinde** filtre olarak bulunan kolondan seç. Sık sorgu "bir müşterinin bütün geçmişi" ise ve tablo zamana göre partition'lıysa, bu sorgu her zaman bütün partition'ları gezer.

### 2.3 Kolonda fonksiyon/cast pruning'i öldürür (P3)

```sql
WHERE date_trunc('month', created_at) = '2026-03-01'   -- 13 partition'ın hepsi, Seq Scan
WHERE created_at::date = '2026-03-15'                  -- 13 partition'ın hepsi, Seq Scan
WHERE created_at >= '2026-03-15' AND created_at < '2026-03-16'   -- tek partition, Index Only Scan
```

```
 Aggregate
   ->  Append
         ->  Seq Scan on events_2026_01 events_1
               Filter: ((created_at)::date = '2026-03-15'::date)
         ... 13 partition
---
 Aggregate
   ->  Index Only Scan using events_2026_03_created_at_idx on events_2026_03 events
         Index Cond: ((created_at >= '2026-03-15 00:00:00+00') AND (created_at < '2026-03-16 00:00:00+00'))
```

Pruning, Ders 09'daki index kuralıyla aynı mantıkta çalışır: planner sadece **çıplak kolon** ile sabit arasındaki karşılaştırmayı partition sınırlarıyla eşleyebilir. `created_at::date` ifadesinin hangi partition'a düştüğünü çıkaramaz. Üstelik `timestamptz → date` cast'i oturumun saat dilimine bağlıdır (STABLE): aynı satır İstanbul'da başka güne düşer.

Doğrusu her zaman **yarı açık aralık**: `>= başlangıç AND < bitiş`. `BETWEEN '...' AND '... 23:59:59'` de pruning yapar ama son saniyenin kesirlerini kaçırır.

### 2.4 `now()` ve generic plan: executor başında pruning (P4, P5)

```sql
SELECT count(*) FROM events WHERE created_at >= now() - interval '7 days';
```

```
 Aggregate (actual rows=1 loops=1)
   ->  Append (actual rows=110831 loops=1)
         Subplans Removed: 11
         ->  Index Only Scan using events_2026_12_created_at_idx on events_2026_12 events_1 (actual rows=110830 loops=1)
               Index Cond: (created_at >= (now() - '7 days'::interval))
         ->  Seq Scan on events_2027_01 events_2 (actual rows=1 loops=1)
```

`now()` `STABLE`'dır: değeri planlama anında değil, sorgu başladığında belli olur. Planner partition'ları plana koyar, executor başlarken 11'ini atar. `Subplans Removed: 11` bunu gösterir. Sonuç olarak yine sadece 2 partition okunur, doğru çalışıyor.

Aynı şey **prepared statement + generic plan**'da olur. Uygulaman (pgjdbc, `prepareThreshold=5`) aynı SQL'i 5 kez çalıştırdıktan sonra server-side prepared statement'a geçer. PostgreSQL bir süre sonra parametreden bağımsız **generic plan**'a geçebilir:

```sql
SET plan_cache_mode = force_generic_plan;
PREPARE ay_sayisi(timestamptz, timestamptz) AS
  SELECT count(*) FROM events WHERE created_at >= $1 AND created_at < $2;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE ay_sayisi('2026-06-01', '2026-06-08');
```

```
 Aggregate (actual rows=1 loops=1)
   ->  Append (actual rows=75600 loops=1)
         Subplans Removed: 12
         ->  Index Only Scan using events_2026_06_created_at_idx on events_2026_06 events_1 (actual rows=75600 loops=1)
               Index Cond: ((created_at >= $1) AND (created_at < $2))
```

Pruning çalışıyor, ama **plan bütün partition'ları içeriyor** ve her çalıştırmada executor bu planı açıp budar. 13 partition'da önemsiz. 1.095 partition'da ölçülebilir bir maliyet (6.3).

### 2.5 Join/subquery ile çalışma anında pruning (P6)

```sql
SELECT count(*) FROM events e
WHERE e.created_at = (SELECT max(created_at) FROM events_plain WHERE id < 1000);
```

```
 Aggregate (actual rows=1 loops=1)
   InitPlan 1 (returns $1)
     ->  Aggregate (actual rows=1 loops=1) ...
   ->  Append (actual rows=1 loops=1)
         ->  Index Only Scan using events_2026_01_created_at_idx on events_2026_01 e_1 (actual rows=1 loops=1)
               Index Cond: (created_at = $1)
         ->  Index Only Scan using events_2026_02_created_at_idx on events_2026_02 e_2 (never executed)
         ->  Index Only Scan using events_2026_03_created_at_idx on events_2026_03 e_3 (never executed)
         ... 12 partition (never executed)
```

Değer bir alt sorgudan geliyor, executor başlarken bile bilinmiyor. Partition'lar planda duruyor ama `$1` hesaplandıktan sonra sadece biri çalıştı. **`(never executed)` gördüğünde pruning çalışmıştır.** Hata sanma.

### 2.6 Pruning kapalıyken (P7)

`SET enable_partition_pruning = off` ile tek günlük sorgu: 13 partition'ın her birinde index araması, **67 buffer**. Açıkken tek partition, **33 buffer**. Bu ayarı sadece kıyas için kullan. Prod'da kapatmak için hiçbir sebep yok.

---

## 3. Retention: DELETE vs DETACH/DROP (`03-retention.sql`)

### 3.1 Aynı iş, iki yol

Ocak ayını (334.799 satır) silmek. WAL miktarını `pg_current_wal_insert_lsn()` farkıyla ölçüyoruz. Her iki deneme de `ROLLBACK` ile geri alınıyor.

```
=== R1: Partition'sız tabloda DELETE
DELETE 334799
Time: 192.455 ms
 uretilen_wal
--------------
 65 MB

=== R2: Partition'lı tabloda DETACH + DROP
ALTER TABLE
DROP TABLE
 uretilen_wal
--------------
 171 kB

--- parent üzerindeki lock
 tablo  |        mode         | granted
--------+---------------------+---------
 events | AccessExclusiveLock | t
```

DELETE'i gerçekten commit edince (R3):

```
 n_live_tup | n_dead_tup | heap_boyutu
------------+------------+-------------
    3607191 |     334799 | 500 MB

VACUUM (VERBOSE) events_plain;
tuples: 334799 removed, 3607169 remain
index scan needed: 5436 pages from table (8.49% of total) had 334799 dead item identifiers removed
WAL usage: 25296 records, 5331 full page images, 41850871 bytes
 vacuum_sonrasi_heap
---------------------
 500 MB
```

| | DELETE | DETACH + DROP |
|---|---|---|
| WAL | 65 MB + vacuum'da 40 MB | 171 kB |
| Süre | 192 ms + vacuum (bu tabloda 0,26 sn, prod'da dakikalar) | ~2 ms |
| Diskte yer | Geri gelmez (heap 500 MB kaldı). Boşluk sadece yeni insert'lerle yeniden kullanılır | Dosya silinir, yer anında OS'e döner |
| Index | 3 index'te ölü kayıtlar, bloat (Ders 06) | Index'ler de dosya olarak gider |
| Replica / CDC | 65 MB WAL replica'ya ve Debezium slot'una akar (Ders 22–27) | Neredeyse hiç |

Bu ölçek küçük. Prod'da 50 GB'lık bir ay için DELETE onlarca GB WAL, saatlerce replica lag ve günlerce bloat demek. DROP yine milisaniyeler.

### 3.2 Bedeli: ACCESS EXCLUSIVE lock

`DETACH PARTITION` (ve `DROP` ile `CREATE TABLE ... PARTITION OF`) parent üzerinde **ACCESS EXCLUSIVE** lock ister. Lock'u almak için o an `events`'i okuyan **her** sorgunun bitmesini bekler. Beklerken arkasına gelen bütün sorgular da onun arkasında kuyruğa girer (Ders 16). 10 dakikalık bir rapor sorgusu çalışırken yapılan DETACH, 10 dakika boyunca tabloyu kilitler.

Doğrusu:

- `SET lock_timeout = '2s'` ile dene, alamazsan sonra tekrar dene (örnek projedeki `PartitionMaintenance` bunu yapıyor).
- PG14+: `ALTER TABLE ... DETACH PARTITION ... CONCURRENTLY` (transaction içinde çalışmaz, iki aşamalı). Ders 14'te.
- Yeni partition'ı `CREATE TABLE ... PARTITION OF` yerine ayrı tablo olarak açıp `ATTACH PARTITION` ile bağlamak parent'ta sadece **SHARE UPDATE EXCLUSIVE** ister (kendi denememde gördüm: `AccessShareLock` + `ShareUpdateExclusiveLock`). Ders 14'te.

---

## 4. LIST, HASH, DEFAULT ve satır yönlendirme (`04-list-hash.sql`)

### 4.1 LIST pruning (L1)

```
WHERE region = 'ege'             → Seq Scan on orders_by_region_bati           (tek partition)
WHERE region IN ('ege', 'dogu')  → Append: orders_by_region_bati + orders_by_region_def
```

`dogu` hiçbir listede yok, `DEFAULT`'ta duruyor. `DEFAULT` partition, listede olmayan **her** değer için taranır.

### 4.2 DEFAULT partition tuzağı (L2)

```
       partition        |   region   | count
------------------------+------------+--------
 orders_by_region_def   | dogu       | 100000
 orders_by_region_def   | ic-anadolu | 100000
 orders_by_region_def   | karadeniz  | 100000

CREATE TABLE orders_by_region_karadeniz PARTITION OF orders_by_region FOR VALUES IN ('karadeniz');
ERROR:  updated partition constraint for default partition "orders_by_region_def" would be violated by some row
```

Yeni partition açılırken PostgreSQL, `DEFAULT`'ta o değere sahip satır kalmadığından emin olmak zorunda. Hiç satırı olmayan bir değer (`'kktc'`) için bile `DEFAULT`'u baştan sona tarar (`pg_stat_user_tables.seq_scan` 4 → 5 oldu). Bunu ACCESS EXCLUSIVE lock altında yapar. 300 GB'lık bir `DEFAULT` partition'da bu, dakikalarca kilitli bir tablo demek.

**Kural:** RANGE'de `DEFAULT` açma. Sınır dışı satır **hata versin** ki partition açmayı unuttuğunu hemen fark et. LIST'te `DEFAULT` gerekiyorsa boş kalıp kalmadığını alarmla izle: `SELECT count(*) FROM ..._def` > 0 ise alarm.

### 4.3 HASH partition (L3)

```
 partition | count
-----------+--------
 carts_p0  | 101152
 carts_p1  | 100600
 ...
 carts_p7  |  99816

WHERE customer_id = 4242            → sadece carts_p0
WHERE customer_id IN (1, 2, 3)      → 3 partition
WHERE customer_id BETWEEN 1 AND 10  → 8 partition'ın hepsi
```

- Dağılım eşit, çünkü hash. Ama aralık sorguları hiç budanmaz.
- HASH'in **retention avantajı yoktur**: eski veri her partition'a dağılmış durumda. Kullanım alanı dar: çok büyük, zaman ekseni olmayan bir tabloyu vacuum ve index boyutu açısından eşit parçalara bölmek. Partition sayısını değiştirmek (8 → 16) bütün veriyi yeniden yazmak demek. Baştan büyük seç ya da hiç kullanma.

### 4.4 Uyan partition yoksa (L4)

```
INSERT INTO events VALUES (99999999, '2027-03-05 10:00+00', ...);
ERROR:  no partition of relation "events" found for row
DETAIL:  Partition key of the failing row contains (created_at) = (2027-03-05 10:00:00+00).
```

Bu hata prod'da her zaman **ayın ilk saniyesinde** ve gece yarısı gelir. Gelecek ayların partition'larını **önceden** ve **otomatik** aç, "kaç ay ileriye partition var" metriğine alarm koy (7. bölüm).

### 4.5 Partition key'i UPDATE etmek (L5)

```
    tableoid    |   ctid   |       created_at
----------------+----------+------------------------
 events_2026_04 | (454,34) | 2026-04-03 14:13:20+00
UPDATE events SET created_at = created_at + interval '45 days' WHERE id = 1000000;
 events_2026_05 | (5435,4) | 2026-05-18 14:13:20+00
```

Satır başka partition'a taşındı. İçeride bu bir **DELETE + INSERT**: HOT update yok, her index'e yeni kayıt, eski partition'da dead tuple. Aynı anda o satırı `FOR UPDATE` ile kilitlemeye çalışan transaction'lar "tuple to be locked was already moved to another partition" hatası alabilir. Partition key **değişmeyen** bir kolon olmalı: `created_at` evet, `status` ya da `updated_at` asla.

### 4.6 Her partition ayrı tablo (L6)

`pg_stat_user_tables`'ta her partition'ın kendi `n_dead_tup`, `last_autovacuum` ve `last_analyze` değerleri var. `pg_partition_tree('events')` hiyerarşiyi verir. İzleme sorgularını parent değil **partition** düzeyinde yaz.

> ⚠️ Autovacuum parent'ı (`relkind = 'p'`) **ANALYZE etmez**. Parent düzeyindeki istatistikler (partition'lar arası join tahminleri için) sadece elle `ANALYZE events` ile güncellenir. Büyük yükleme sonrası ya da gece işinde çalıştır.

---

## 5. PK, UNIQUE, FK ve index kuralları (`05-constraint-index.sql`)

```
CREATE TABLE k1 (id bigint PRIMARY KEY, created_at timestamptz NOT NULL) PARTITION BY RANGE (created_at);
ERROR:  unique constraint on partitioned table must include all partitioning columns
DETAIL:  PRIMARY KEY constraint on table "k1" lacks column "created_at" which is part of the partition key.
```

- **Global index yok**, bu yüzden benzersizlik sadece partition içinde garanti edilebilir. PK `(id, created_at)` olmak zorunda.
- Sonuç (K3): **aynı `id` iki farklı partition'a girebilir.**

```
    tableoid    | id |       created_at
----------------+----+------------------------
 events_2026_01 |  1 | 2026-01-01 00:00:08+00
 events_2026_07 |  1 | 2026-07-01 00:00:00+00
```

  `id` bir sequence/identity'den geliyorsa pratikte sorun olmaz. Dışarıdan gelen bir anahtarın (sipariş no, idempotency key) global benzersiz olması gerekiyorsa ayrı, partition'sız bir "anahtar tablosu" tut.
- **FK (K4):** PG12+'da partition'lı tabloya FK verebilirsin, ama referans veren tablo da `(event_id, event_created_at)` taşımak zorunda. `REFERENCES events (id)` "there is no unique constraint matching given keys" hatası verir.
- **Index (K5, K6):** Parent'taki index'in her partition'da kopyası var. Yeni partition açınca index'ler otomatik gelir:

```
       relname       | relkind | partition_index_sayisi
---------------------+---------+------------------------
 events_created_idx  | I       |                     13
 events_customer_idx | I       |                     13
 events_pkey         | I       |                     13
```

- **K7: Parent'ta `CREATE INDEX CONCURRENTLY` yapılamaz:** `ERROR: cannot create index on partitioned table "events" concurrently`. Dolu tabloya lock'suz index eklemenin yolu: `CREATE INDEX ... ON ONLY events (...)` (geçersiz, `indisvalid = f` olarak başlar), her partition'da `CREATE INDEX CONCURRENTLY`, sonra `ALTER INDEX ... ATTACH PARTITION`. Son partition bağlanınca parent index geçerli olur. Ders 14'te uçtan uca.

---

## 6. Partition sayısı: "günlük partition" neden tehlikeli (`06-partition-sayisi.sql`)

Aynı 1M satır, iki tabloda: 1.095 günlük partition vs 36 aylık partition. `(device_id, ts)` index'i ikisinde de var.

### 6.1 Planlama süresi (N1, N2)

```
         senaryo          | planning_ms | execution_ms
--------------------------+-------------+--------------
 daily  / key'siz max(ts) |       44.46 |         3.99
 monthly/ key'siz max(ts) |        1.60 |         0.13
 daily  / tek gün         |        0.08 |         0.03
 monthly/ tek gün         |        0.03 |         0.01
```

- Key'li sorgu (tek güne pruning) iki tabloda da ucuz. Sabit değerle pruning, partition'ları açmadan önce yapılır.
- Key'siz sorgu günlük tabloda **44 ms planlama**. Sorgunun kendisi 4 ms. Saniyede 200 kez çağrılan bir endpoint, sadece planlama için ~9 CPU çekirdeği yakar.
- Bağlantının ilk sorgusunda relcache soğuk: aynı tek günlük sorgu ilk çalıştırmada 2,34 ms planlandı (aylıkta 0,18 ms). Pool'daki her yeni bağlantı bu bedeli öder.

### 6.2 Lock sayısı (N3)

```
-- key'siz sorgu, günlük tablo
 toplam_lock | fastpath | ana_lock_tablosu
-------------+----------+------------------
        2193 |       16 |             2177

-- tek günlük sorgu
 toplam_lock | fastpath | ana_lock_tablosu
-------------+----------+------------------
           5 |        5 |                0
```

- Sorgu, dokunduğu **her partition ve her index için** bir `AccessShareLock` alır. 1.095 partition × (tablo + index) ≈ 2.193 lock.
- Backend başına sadece **16 fast-path** slotu var (PG16/17). Gerisi paylaşılan lock tablosuna gider. Bu tablo `LWLock:LockManager` ile korunur. Çok bağlantılı yük altında `pg_stat_activity.wait_event = 'LockManager'` patlar. (PG18 fast-path slot sayısını `max_locks_per_transaction`'a göre büyüttü. Yine de 2.000 lock'u çözmez.)
- Paylaşılan lock tablosunun boyutu `max_locks_per_transaction × (max_connections + max_prepared_transactions)`. Çok partition'a dokunan uzun transaction'lar "out of shared memory / You might need to increase max_locks_per_transaction" hatasına yol açar.

### 6.3 Generic plan + çok partition (N4)

```
 Append (actual rows=1 loops=1)
   Subplans Removed: 1094
   ->  Index Scan using metrics_d_20260601_device_id_ts_idx on metrics_d_20260601 ...
Time: 27.943 ms      ← ilk EXPLAIN: 1.095 partition'lık generic plan'ı kurmak
Time: 0.642 ms       ← generic plan ile EXECUTE
Time: 0.407 ms
Time: 0.201 ms       ← custom plan ile EXECUTE
Time: 0.116 ms
```

Generic plan'da her çalıştırma 1.095 alt planı başlatıp 1.094'ünü budar. Custom plan'a göre **2–5 kat** yavaş. pgjdbc'nin varsayılan `prepareThreshold=5` ayarıyla 5. çalıştırmadan sonra bu yola girebilirsin.

**Kural (kabaca):** Partition sayısını yüzlerle sınırlı tut, binlere çıkma. Zaman serisinde **aylık** çoğu sistem için doğru başlangıç. Günlük partition sadece bir partition ayda yüzlerce GB'a çıkıyorsa ve retention günlükse anlamlı. Partition başına hedef boyut: kabaca **birkaç GB ile birkaç on GB** arası.

---

## 7. Spring Boot tarafı (`examples/13-partitioning-range-list-hash`)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

### 7.1 Partition'ları uygulama açar, Flyway değil

`V1__schema.sql` sadece parent'ı ve index'leri açar. Partition'ları `PartitionMaintenance` açar: açılışta ve her gece (`@Scheduled`, UTC), **3 ay ileriye**, idempotent.

```java
Boolean isNew = tx.execute(status -> {
    jdbc.execute("SET LOCAL lock_timeout = '2s'");                    // parent'ta ACCESS EXCLUSIVE için kuyrukta bekleme
    jdbc.queryForObject("SELECT pg_advisory_xact_lock(?)", Object.class, ADVISORY_KEY);  // birden fazla pod
    if (exists(name)) return false;
    jdbc.execute("CREATE TABLE %s PARTITION OF %s FOR VALUES FROM ('%s') TO ('%s')".formatted(
            quoteIdent(name), quoteIdent(parent),
            MonthlyPartitions.from(month).format(BOUND),     // 2027-02-01 00:00:00Z
            MonthlyPartitions.to(month).format(BOUND)));     // 2027-03-01 00:00:00Z
    return true;
});
// lock_timeout (55P03) → Spring: PessimisticLockingFailureException → logla, sonraki çalışmada tekrar dene
```

Neden migration değil: "Gelecek yılın partition'larını açan V47 migration'ı" birinin aklına gelmek zorunda. Gelmezse 1 Ocak 00:00'da insert'ler patlar. Uygulamanın kendisi açarsa ve `monthsCovered()` metriğine alarm koyarsan (< 2 ay → uyarı) bu olay yaşanmaz. Ders 14'te aynı işi `pg_partman` ile yapacağız.

### 7.2 Partition key her sorguda, `OffsetDateTime` ile

```java
static final String COUNT_BY_TYPE_IN_RANGE_SQL = """
        SELECT count(*) FROM events
        WHERE event_type = ? AND created_at >= ? AND created_at < ?
        """;

public long countByTypeInMonth(String eventType, YearMonth month) {
    return jdbc.queryForObject(COUNT_BY_TYPE_IN_RANGE_SQL, Long.class,
            eventType, MonthlyPartitions.from(month), MonthlyPartitions.to(month));  // OffsetDateTime, UTC
}
```

- **`LocalDateTime` gönderme.** pgjdbc onu `timestamp without time zone` olarak bağlar. `timestamptz` kolonla karşılaştırmak için sunucu onu **oturumun TimeZone'una göre** çevirir. Bu cast `STABLE` olduğu için planlama anında pruning yapılamaz (executor başında yapılır). Daha kötüsü, aynı Java değeri farklı TimeZone'lu oturumlarda **farklı satırlar** döndürür. `PruningPlanTest` bunu kanıtlıyor. `OffsetDateTime` (ya da `Instant` → `OffsetDateTime`) kullan.
- pgjdbc bağlantı açarken oturumun `TimeZone`'unu **JVM'in varsayılan saat dilimine** ayarlar. Container'da `TZ` farklıysa davranış pod'dan poda değişir. JVM'i `-Duser.timezone=UTC` ile çalıştır. Hibernate kullanıyorsan `spring.jpa.properties.hibernate.jdbc.time_zone=UTC` ekle.

### 7.3 Kimlik = `(id, created_at)`

```java
public record Event(Long id, OffsetDateTime createdAt, long customerId, String eventType, String payload) {
    public record Key(long id, OffsetDateTime createdAt) {}
}
```

Uygulama içinde (URL'lerde, mesajlarda, diğer tablolardaki referanslarda) `id` tek başına değil `(id, createdAt)` taşınmalı. Taşınmazsa her lookup bütün partition'ları gezer. Test: `findByIdOnly` planında **15 partition**, `findByKey` planında **1**.

**JPA/Hibernate kullanıyorsan:**

```java
@Entity @Table(name = "events") @IdClass(EventId.class)
class EventEntity {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) Long id;
    @Id @Column(name = "created_at") OffsetDateTime createdAt;
    ...
}
record EventId(Long id, OffsetDateTime createdAt) implements Serializable {}
```

- `JpaRepository<EventEntity, EventId>`. `findById(new EventId(id, ts))` tek partition'a iner. Sadece `id` ile arayan custom metotlar (`findByIdIn(...)`) yazma.
- `@GeneratedValue(IDENTITY)` Hibernate'in JDBC batch insert'ünü kapatır. Yoğun insert'te sequence + `pooled` optimizer kullan (Ders 19).
- Partition'ı Hibernate'e tanıtmana gerek yok. Hibernate parent tabloya yazar, yönlendirmeyi PostgreSQL yapar. Ama `ddl-auto` asla açık olmasın: Hibernate partition'lı tablo üretemez. Şemayı Flyway yönetir.

### 7.4 Testler

| Test | Kanıtladığı |
|---|---|
| `PartitionMaintenanceTest` | Açılışta 2026-12 … 2027-03 açılıyor. İkinci çağrı hiçbir şey açmıyor (idempotent). Yeni partition'a 3 index otomatik geliyor. Sınırlar UTC: `2027-01-31 23:59:59.999999+00` → Ocak, `2027-02-01 00:00+00` → Şubat, `2027-02-01 02:00+03` → Ocak. `monthsCovered()=4`. Başka bir bağlantı parent'ta açık transaction tutarken ~2 sn bekleyip vazgeçiyor, transaction bitince açıyor |
| `EventRepositoryTest` | Insert doğru partition'a gidiyor (`tableoid`) ve UTC'ye çevriliyor. Partition olmayan tarihe insert `DataIntegrityViolationException`. Aylık sayım, `to_char`'lı eski sorguyla aynı sonucu veriyor. Ay sınırını aşan "son olaylar" iki partition'dan sıralı geliyor |
| `PruningPlanTest` | Aylık sayım planında tek partition ve `Append` yok. `findByIdOnly` 15 partition, `findByKey` 1. Generic plan'da `Subplans Removed: 14`. `LocalDateTime` parametreyle İstanbul/UTC oturumları farklı satır döndürüyor ve planda `Subplans Removed` var. `OffsetDateTime` ile planlama anında tek partition. `created_at::date` ile 15 partition |

> ⚠️ **Dürüst not:** `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı (403) ve Docker Hub'ı engelliyor (Docker daemon'u ayağa kalktı ama `postgres:17` imajı çekilemedi, Testcontainers çalışamaz). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Yaptığım: `Event`, `MonthlyPartitions`, `PartitionMaintenance` ve `EventRepository` sınıflarını Ubuntu paketindeki Spring JDBC/TX 4.3 ve pgjdbc 42.7.2 ile Java 21'de derledim (Boot'a ait tek sınıf olan `ApplicationReadyEvent` ve slf4j için derleme stub'ı kullandım). `V1__schema.sql`'i PostgreSQL 16.16'ya uyguladım. Üç test sınıfındaki bütün senaryoları (31 kontrol: aynı seed, aynı SQL'ler, aynı sabit saat) Spring Boot'suz bir deneme programında üç kez koştum, üçünde de hepsi geçti. İlk koşuda 3 kontrol **testin kendi hatası** yüzünden kırıldı (plan satırlarını sayarken index satırını da partition saymak, seed 864 sn aralıklı olduğu için İstanbul sınırının tam 21:00'e denk gelmemesi). İkisini de JUnit testlerinde düzelttim. Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 8. Sık yapılan hatalar ve anti-patternler

1. **"Tablo büyüdü, partition'layalım" deyip sorguları incelememek.** Sorguların çoğu partition key'ini içermiyorsa partitioning onları **yavaşlatır** (2.2, 6).
2. **Partition key'i yanlış kolondan seçmek.** `updated_at`, `status` gibi değişen kolonlar: her güncelleme bir DELETE + INSERT (4.5). Kuralı: değişmeyen, neredeyse her sorguda bulunan, retention'ı tanımlayan kolon.
3. **Kolonda fonksiyon:** `date_trunc`, `::date`, `to_char`, `extract(year from ...)`. Pruning yok (2.3).
4. **`LocalDateTime` / `timestamp without time zone` parametre.** Pruning planlama anından çalışma anına kayar, sonuç oturumun saat dilimine bağlı olur (Alıştırma C).
5. **Günlük/saatlik partition'ı "ne kadar küçük o kadar iyi" sanmak.** Planlama süresi, lock sayısı ve relcache belleği partition sayısıyla büyür (6).
6. **RANGE'de DEFAULT partition açmak.** Hatalar sessizce DEFAULT'a dolar, sonra o aralık için partition açamazsın (4.2).
7. **Gelecek partition'ları elle/migration'la açmak** ve kapsama alarmı koymamak (4.4).
8. **`findById(id)` ve id ile gelen referanslar.** Partition key'i kimliğin parçası yap (7.3).
9. **Retention'ı hâlâ `DELETE ... WHERE created_at < ...` ile yapmak.** Partition'ın en büyük kazancını çöpe atmak (3.1).
10. **DETACH/DROP/CREATE PARTITION'ı `lock_timeout`'suz çalıştırmak.** Uzun bir sorgunun arkasında kuyruk oluşur, bütün tablo durur (3.2).
11. **HASH partition'ı "dağıtık olsun" diye seçmek.** Retention avantajı yok, aralık sorguları budanmaz, partition sayısını değiştirmek bütün veriyi yeniden yazmak demek (4.3).
12. **Global benzersizlik beklemek.** `UNIQUE (order_no)` partition'lı tabloda partition key'siz açılamaz (5).
13. **Parent'ı hiç ANALYZE etmemek.** Autovacuum parent'ı ANALYZE etmez (4.6).

---

## 9. Prod kontrol listesi

- [ ] Partition'a geçmeden önce: `pg_stat_statements`'ta (Ders 10) en çok çalışan 20 sorgunun kaçı aday partition key'i ile filtreliyor? %90'ın altındaysa tekrar düşün.
- [ ] Partition key değişmeyen bir kolon mu, `timestamptz` mi, `NOT NULL` mı?
- [ ] Partition sınırları UTC'de mi tanımlı? Uygulama UTC mi gönderiyor (`OffsetDateTime`/`Instant`, JVM `-Duser.timezone=UTC`, `hibernate.jdbc.time_zone=UTC`)?
- [ ] Partition sayısı yüzlerle mi sınırlı? Tek partition birkaç GB ile birkaç on GB arasında mı?
- [ ] Gelecek partition'lar otomatik açılıyor mu (uygulama job'ı ya da `pg_partman`)? "Kaç ay ileriye partition var" metriği ve < 2 ay alarmı var mı?
- [ ] RANGE tablosunda DEFAULT partition yok mu? LIST'te varsa satır sayısına alarm var mı?
- [ ] Retention `DETACH` (+ arşiv) + `DROP` ile mi yapılıyor? DDL'ler `lock_timeout` ile mi çalışıyor?
- [ ] PK/UNIQUE partition key'ini içeriyor mu? Global benzersizlik gerekiyorsa ayrı bir tablo var mı?
- [ ] Repository'lerde partition key'siz lookup kaldı mı? Planda `Append` altında bütün partition'lar görünüyor mu?
- [ ] `EXPLAIN`'de `Subplans Removed` ya da `(never executed)` görünce paniğe kapılma: pruning çalışmış demektir. Asıl alarm işareti: `Append` altında bütün partition'lar `loops=1` ile çalışmışsa.
- [ ] İzleme sorguları (bloat, dead tuple, vacuum) partition düzeyinde mi? Parent'ı periyodik `ANALYZE` eden bir job var mı?
- [ ] `max_locks_per_transaction` partition sayısına göre gözden geçirildi mi? `wait_event = 'LockManager'` izleniyor mu?

---

## 10. Mini quiz

1. `events` tablosu `created_at`'e göre aylık partition'lı. Planda `Append` altında `Subplans Removed: 11` görüyorsun ve iki partition çalışmış. Bu iyi mi kötü mü? Hangi tür sorgu ya da parametre bunu üretir?
2. Bir sipariş tablosunu `status` kolonuna göre LIST partition'lamak (`NEW`, `PAID`, `SHIPPED`, `DONE`) isteniyor. Gerekçe: "Açık siparişler küçük partition'da olsun, sorgular hızlansın." Ne dersin? Bunun yerine ne önerirsin?
3. Günlük 2 GB büyüyen, 90 gün tutulan bir log tablosu için aylık mı günlük mü partition seçersin? Hangi sayıları hesaplarsın?
4. `CREATE UNIQUE INDEX ON events (idempotency_key)` hata veriyor. Neden? Idempotency garantisini nasıl sağlarsın?
5. Uygulama `created_at BETWEEN :start AND :end` sorgusunu `LocalDateTime` ile gönderiyor. Hangi iki sorun var, nasıl düzeltirsin?

## Alıştırma

`07-alistirma.sql`'de uygulamadan gelen 4 sorgu var. Oturum `Europe/Istanbul` saat diliminde (uygulama sunucusu gibi).

```sql
-- A: Aylık rapor
SELECT count(*) FROM events WHERE to_char(created_at, 'YYYY-MM') = '2026-05' AND event_type = 'order';
-- B: findById
SELECT * FROM events WHERE id = 1234567;
-- C: LocalDateTime parametre
SELECT count(*) FROM events WHERE created_at >= timestamp '2026-05-01 00:00' AND created_at < timestamp '2026-05-02 00:00';
-- D: Son 24 saat, bir müşteri
SELECT * FROM events WHERE customer_id = 4242 AND created_at BETWEEN '2026-12-30 21:00+03' AND '2026-12-31 21:00+03';
```

1. Her biri için önce tahmin et: pruning var mı, varsa planlama anında mı çalışma anında mı? Sonra `EXPLAIN (ANALYZE, BUFFERS)` ile doğrula.
2. Pruning'i bozuk olanları düzelt. A için sonucun aynı kaldığını kontrol et.
3. C'de sadece performans değil bir **doğruluk** sorunu da var. Ne?

---

<details>
<summary>📌 Quiz cevapları</summary>

1. **İyi.** Pruning çalışmış, sadece planlama anında değil **executor başlarken** yapılmış. Değer planlama anında bilinmiyordu, ama sorgu başlarken belliydi. Üreten durumlar: `STABLE` ifade (`now() - interval '7 days'`, `current_date`), `timestamp`→`timestamptz` cast'i (`LocalDateTime` parametre), generic plan'daki `$1` parametreleri (prepared statement, `prepareThreshold` sonrası). Partition sayısı az olduğu sürece sorun değil. Binlerce partition'da generic plan'ın açılış maliyeti ölçülebilir (6.3).

2. **Kötü fikir.** (a) Partition key **değişen** bir kolon: her durum geçişi bir DELETE + INSERT, her index'e yeni kayıt, eski partition'da dead tuple, HOT update yok. Eşzamanlı `FOR UPDATE` alan işlemler "tuple moved to another partition" hatası alabilir. (b) Retention avantajı yok. (c) `DONE` partition'ı sonsuza kadar büyür. Öneri: açık siparişler için **partial index** (`CREATE INDEX ... WHERE status IN ('NEW','PAID')`, Ders 04). Tablo gerçekten büyükse `created_at`'e göre RANGE partition + retention.

3. 90 gün × 2 GB = 180 GB. **Günlük** partition: 90 partition × 2 GB. **Aylık**: ~4 partition × 60 GB. İkisi de makul sayıda partition. Karar retention hassasiyetine bağlı: aylıkta 90. günü geçen veri en fazla bir ay daha diskte durur (en kötü ~240 GB). Günlükte her gün tam bir gün atılır. Burada günlük mantıklı: 90 partition az, retention tam. Hesaplanacaklar: partition sayısı (yüzler mi binler mi), partition başına boyut, sorguların tipik zaman aralığı (çoğu "son 1 saat" ise günlük partition'da tek partition'a iner), retention adımı.

4. Partition'lı tabloda UNIQUE/PK **partition key'ini içermek zorunda** (global index yok). `(idempotency_key, created_at)` unique'i işe yaramaz: aynı key farklı zamanla tekrar gelirse iki satır olur. Çözüm: idempotency için ayrı, partition'sız ve küçük bir tablo (`idempotency_keys (key PRIMARY KEY, event_id, event_created_at, created_at)`). Aynı transaction'da önce oraya `INSERT ... ON CONFLICT DO NOTHING`, satır eklendiyse olayı yaz. Bu tablonun da kendi retention'ı olmalı (ör. 7 gün sonra DELETE, küçük olduğu için sorun değil).

5. (a) **Doğruluk:** `LocalDateTime` → `timestamp without time zone`. `timestamptz` kolonla karşılaştırılırken oturumun TimeZone'una göre çevrilir. Pod'un JVM saat dilimine (pgjdbc onu oturuma yazar) göre farklı satırlar döner. (b) **Performans:** cast STABLE olduğu için planlama anında pruning yok, çalışma anında yapılıyor. Ek olarak `BETWEEN` üst sınırı **dahil** eder: `:end` bir sonraki günün 00:00'ı ise o andaki satır iki raporda birden sayılır. Düzeltme: `OffsetDateTime`/`Instant` ile UTC parametre, `created_at >= :start AND created_at < :end`. JVM `-Duser.timezone=UTC`.

</details>

<details>
<summary>🛠️ Alıştırma çözümü</summary>

**A: to_char → pruning yok (13 partition, Seq Scan)**

```
 Aggregate (actual rows=1 loops=1)
   Buffers: shared read=64003
   ->  Append (actual rows=66960 loops=1)
         ->  Seq Scan on events_2026_01 events_1 (actual rows=0 loops=1)
               Filter: ((event_type = 'order'::text) AND (to_char(created_at, 'YYYY-MM'::text) = '2026-05'::text))
               Rows Removed by Filter: 334799
         ...
         ->  Seq Scan on events_2026_04 events_4 (actual rows=270 loops=1)      ← dikkat!
         ->  Seq Scan on events_2026_05 events_5 (actual rows=66690 loops=1)
         ...
 Execution Time: 402.924 ms
```

İlginç ayrıntı: Nisan partition'ından 270 satır geldi. Oturum İstanbul'da olduğu için `to_char` UTC 30 Nisan 21:00–24:00 arasını "Mayıs" sayıyor. Rapor zaten saat dilimine bağlıydı.

Düzeltme (UTC ay sınırlarıyla, partition sınırlarıyla aynı):

```sql
SELECT count(*) FROM events
WHERE created_at >= '2026-05-01 00:00+00' AND created_at < '2026-06-01 00:00+00' AND event_type = 'order';
```

```
 Aggregate (actual rows=1 loops=1)
   Buffers: shared hit=32 read=5404
   ->  Seq Scan on events_2026_05 events (actual rows=66960 loops=1)
 Execution Time: 29.894 ms

 eski  | yeni
-------+-------
 66960 | 66960      ← eski sorgu "AT TIME ZONE 'UTC'" ile UTC'ye sabitlenince sonuç aynı
```

**403 ms → 30 ms, 64.003 → 5.436 buffer.** Raporun "İstanbul ayı" olması gerekiyorsa sınırları `'2026-05-01 00:00+03'` / `'2026-06-01 00:00+03'` ver: iki partition'a iner, yine doğru budanır.

**B: findById → 13 partition'da ayrı index araması**

```
 Append (actual rows=1 loops=1)
   Buffers: shared hit=4 read=37
   ->  Index Scan using events_2026_01_pkey on events_2026_01 events_1 (actual rows=0 loops=1)
   ... 13 partition
```

Düzeltme: `WHERE id = 1234567 AND created_at = '2026-04-25 07:28:56+00'` → tek partition, 4 buffer. Uygulamada kimlik `(id, created_at)` olmalı (7.3). Başka bir yol: zaman bilgisini id'nin içine gömen bir kimlik (UUIDv7 ya da snowflake). Ama sorguya yine `created_at` aralığını eklemen gerekir. Planner id'den tarihi kendisi çıkaramaz.

**C: LocalDateTime → çalışma anında pruning + yanlış gün**

```
 Append (actual rows=10800 loops=1)
   Subplans Removed: 11
   ->  Index Only Scan using events_2026_04_created_at_idx on events_2026_04 events_1 (actual rows=1350 loops=1)
         Index Cond: ((created_at >= '2026-05-01 00:00:00'::timestamp without time zone) AND ...)
   ->  Index Only Scan using events_2026_05_created_at_idx on events_2026_05 events_2 (actual rows=9450 loops=1)
```

- Pruning planlama anında değil (`Subplans Removed`): `timestamp` → `timestamptz` cast'i oturum saat dilimine bağlı, STABLE.
- **Doğruluk sorunu:** Aynı `timestamp '2026-05-01 00:00'` değeri:

```
      oturum      |    ilk_satir_utc    |    son_satir_utc
------------------+---------------------+---------------------
 UTC oturumu      | 2026-05-01 00:00:00 | 2026-05-01 23:59:52
 Istanbul oturumu | 2026-04-30 21:00:00 | 2026-05-01 20:59:52
```

  Uygulamanın iki pod'u farklı `TZ` ile çalışıyorsa aynı ekran farklı veri gösterir.
- Düzeltme: `timestamptz` parametre (Java'da `OffsetDateTime`/`Instant`). Planlama anında budanır, sonuç oturumdan bağımsızdır.

**D: Sorun yok.** `BETWEEN` iki `timestamptz` sabitiyle planlama anında budandı, tek partition (`events_2026_12`), `customer_id` index'i kullanıldı. Sadece iki not: `BETWEEN` üst sınırı dahil eder (yarı açık aralık tercih et). "Son 24 saat" ay başına denk gelince iki partition'a iner, bu da normal.

</details>
