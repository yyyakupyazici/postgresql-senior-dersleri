# Ders 11 — View ve materialized view performansı

> ⏱️ Süre: ~30 dk (18 dk okuma + 12 dk demo)  
> 🎯 Hedef: Bir view'ın planner tarafından nasıl "açıldığını" bilmek, filtrenin view'ın içine **ne zaman inip ne zaman inmediğini** plandan okumak; materialized view'ı doğru index'le kurmak, **okumaları bloklamadan** tazelemek ve tam refresh'in yetmediği yerde artımlı özet tablosuna geçmek.

View ve materialized view isim olarak benzer ama tamamen farklı iki şeydir:

| | View | Materialized view |
|---|---|---|
| Ne saklanır | Sadece sorgu metni (rewrite kuralı) | Sorgunun **sonucu**, diskte gerçek bir heap olarak |
| Okuma maliyeti | Altındaki sorgunun maliyeti, her seferinde | Matview'ı okumak kadar (index konabilir) |
| Tazelik | Her zaman güncel | Son `REFRESH` anındaki kadar güncel |
| Performans etkisi | **Sıfır ya da negatif**: view sorguyu hızlandırmaz, sadece gizler | Okumayı hızlandırır, bedelini refresh'te ve bayatlıkta ödersin |

**Prod'da ne patlar?**

- "View kullanıyoruz, sorgu hızlı olmalı" sanılıyor. View bir sorgu kısaltmasıdır. Aggregate sonucuna konan filtre view'ın içine **inemez**, her çağrıda 2M satır işlenir: **2,06 s** (2.2).
- `LIMIT`'li bir view'a bölge filtresi ekleniyor. Filtre LIMIT'ten **sonra** uygulanıyor, ekran 100 yerine **11 satır** dönüyor. Hem yavaş hem **yanlış** (2.4, alıştırma).
- Normal `REFRESH MATERIALIZED VIEW` `ACCESS EXCLUSIVE` kilit alır. Refresh sürerken dashboard'un `SELECT`'i bekler (4).
- Daha sinsisi: matview üzerinde uzun bir rapor var, refresh kilidi **bekliyor**. Refresh daha başlamadı ama arkasındaki **bütün yeni okumalar** kuyruğa giriyor. Dashboard kilitleniyor (4, senaryo 3).
- `CONCURRENTLY` her şeyi çözer sanılıyor. Unique index yoksa hata verir; çok satır değiştiğinde normal refresh'ten **2,4 kat fazla WAL** yazar ve matview'ı **iki katına** şişirir (3.3).
- Matview'ın en son ne zaman tazelendiğini PostgreSQL **tutmaz**. Cron job sessizce düşer, ekran 3 gündür dünkü rakamları gösterir (5.1).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/11-view-materialized-view
psql -h localhost -U postgres -d dersler -f 01-setup.sql
psql -h localhost -U postgres -d dersler -f 02-view-inlining.sql
psql -h localhost -U postgres -d dersler -f 03-matview.sql
PGHOST=localhost PGUSER=postgres ./04-lock-demo.sh
psql -h localhost -U postgres -d dersler -f 05-refresh-stratejileri.sql
psql -h localhost -U postgres -d dersler -f 06-view-ve-migration.sql
# alıştırma: 07-alistirma.sql, çözüm: 08-alistirma-cozum.sql
```

`ders11.customers`: 100.000 satır, 7 bölge. `ders11.orders`: 2.000.000 satır (232 MB), son 365 gün, `customer_id` ve `created_at` index'li. Her müşterinin ~20 siparişi var ve bunlar tabloya dağınık.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `shared_buffers=128MB`, `work_mem=4MB`, `track_io_timing=on`, `max_parallel_workers_per_gather=0`) gerçekten çalıştırılarak alındı; okunurluk için kısalttım. Docker olmadığı için `postgres:17` imajını kullanamadım, `initdb` ile kurduğum PG 16'yı kullandım. Bu dersteki davranışlar PG 17'de aynı. Süreler %10–30 oynayabilir; buffer sayıları neredeyse sabittir.

---

## 1. View nasıl çalışır: rewriter + subquery pull-up

`CREATE VIEW v AS SELECT ...` dediğinde PostgreSQL bir `_RETURN` **rewrite kuralı** saklar. `SELECT ... FROM v WHERE x` yazınca rewriter `v`'yi tanımındaki sorguyla değiştirir: sorgu `FROM (view'ın sorgusu) v WHERE x` haline gelir. Sonra planner bu subquery'yi iki yoldan biriyle işler:

1. **Pull-up (düzleştirme):** Subquery basitse (`GROUP BY`, `DISTINCT`, window, `LIMIT`, aggregate, set operation yok) üst sorguya **erir**. Planner sanki view hiç yokmuş gibi tek bir join problemi görür. Senin `WHERE`'in doğrudan base tablonun index'ine gider.
2. **Predicate pushdown:** Subquery düzleştirilemiyorsa (ör. `GROUP BY` var) planner dış filtreyi **anlamı değişmeyecekse** subquery'nin içine iter. Değişecekse filtre dışarıda kalır ve planda `Subquery Scan ... Filter:` olarak görünürsün.

Planda view'ın adını görmüyorsan (sadece base tablolar), view tamamen erimiş demektir. `Subquery Scan on v_...` görüyorsan view ayrı bir adım olarak çalışıyor: **dış filtrenin nerede uygulandığına bak.**

---

## 2. Filtre view'ın içine iniyor mu? (`02-view-inlining.sql`)

### 2.1 Basit join view'ı ve join removal

```sql
CREATE VIEW v_order_details AS
SELECT o.id, o.customer_id, o.status, o.amount, o.created_at,
       c.name AS customer_name, c.region, c.segment
FROM orders o LEFT JOIN customers c ON c.id = o.customer_id;
```

**A1 — view üzerinden müşteri filtresi:**

```
 Nested Loop Left Join (actual rows=20 loops=1)
   Buffers: shared hit=24 read=5
   ->  Bitmap Heap Scan on orders o (actual rows=20 loops=1)
         ->  Bitmap Index Scan on orders_customer_id_idx (actual rows=20 loops=1)
               Index Cond: (customer_id = 4242)
   ->  Materialize (actual rows=1 loops=20)
         ->  Index Scan using customers_pkey on customers c (actual rows=1 loops=1)
               Index Cond: (id = 4242)
 Execution Time: 0.297 ms
```

View yok, iki base tablo var. `customer_id = 4242` doğrudan `orders_customer_id_idx`'e indi. Planner join koşulundan `c.id = 4242`'yi de türetti (equivalence class), customers'a da PK ile gitti.

**A2 — aynı view, sadece orders kolonları (`SELECT id, amount`):**

```
 Bitmap Heap Scan on orders o (actual rows=20 loops=1)
   Buffers: shared hit=23
   ->  Bitmap Index Scan on orders_customer_id_idx (actual rows=20 loops=1)
 Execution Time: 0.025 ms
```

**customers join'i plandan tamamen kalktı (join removal).** Şartları: `LEFT JOIN` olacak, sağ taraf tekil olacak (join kolonu üzerinde unique/PK) ve sağ tarafın hiçbir kolonu kullanılmayacak. O zaman join satır sayısını değiştiremez, planner da onu atar.

**A3 — aynı view `INNER JOIN` ile yazılsaydı:**

```
 Nested Loop (actual rows=20 loops=1)
   Buffers: shared hit=26
   ->  Index Only Scan using customers_pkey on customers c (actual rows=1 loops=1)
   ->  Bitmap Heap Scan on orders o (actual rows=20 loops=1)
```

customers kolonu istemesen de join duruyor. Çünkü INNER JOIN, eşi olmayan siparişi **eler**; planner bunun olmayacağını FK'ye bakarak varsaymaz (PG'de FK tabanlı inner join removal yok). Burada maliyeti 3 buffer, ama 8 tabloyu INNER JOIN'leyen "her şeyi gösteren" bir view'dan 2 kolon okuyan her endpoint 8 join'in bedelini öder.

> 👉 Kural: "Geniş" raporlama view'larında opsiyonel boyut tablolarını **`LEFT JOIN` + PK** ile bağla. Kullanılmayan join'ler bedavaya gider.

### 2.2 GROUP BY view'ı: gruplama kolonu evet, aggregate sonucu hayır

```sql
CREATE VIEW v_customer_totals AS
SELECT customer_id, count(*) AS order_count, sum(amount) AS total_amount, max(created_at) AS last_order_at
FROM orders WHERE status <> 'CANCELLED' GROUP BY customer_id;
```

**B1 — `WHERE customer_id = 4242`:**

```
 GroupAggregate (actual rows=1 loops=1)
   Buffers: shared hit=23
   ->  Bitmap Heap Scan on orders (actual rows=20 loops=1)
         Recheck Cond: (customer_id = 4242)
         Filter: (status <> 'CANCELLED'::text)
 Execution Time: 0.046 ms
```

Filtre gruplama kolonunda. Grubu dışarıdan filtrelemek ile satırları gruplamadan önce filtrelemek aynı sonucu verir, bu yüzden planner filtreyi `GROUP BY`'ın altına itti. 20 satır okundu.

**B2 — `WHERE total_amount > 75000`:**

```
 GroupAggregate (actual rows=0 loops=1)
   Group Key: orders.customer_id
   Filter: (sum(orders.amount) > '75000'::numeric)
   Rows Removed by Filter: 95000
   Buffers: shared hit=1658338 read=343551 written=11968
   ->  Index Scan using orders_customer_id_idx on orders (actual rows=1900000 loops=1)
 Execution Time: 2056.179 ms
```

`sum(...)` her grubu bitirmeden bilinemez. Filtre `HAVING` gibi aggregate'in **üstünde** kalıyor: 95.000 grup hesaplanıp hepsi atılıyor. 2 milyon buffer, 2 saniye. Planner ayrıca 4 MB'lık `work_mem` ile 95.000 grupluk hash aggregate'in diske taşacağını hesaplayıp sırayı customer_id index'inden almayı seçmiş; dağınık tabloda bu 2M rastgele sayfa erişimi demek (Ders 03'teki correlation konusu).

Bu sorguyu view ile hızlandıramazsın. Seçeneklerin: sonucu materialize etmek (3) ya da `total_amount`'ı yazma anında güncellenen bir özet tablosunda tutmak (5).

### 2.3 Window function view'ı: sadece PARTITION BY kolonları

```sql
CREATE VIEW v_orders_ranked AS
SELECT o.*, row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC) AS rn FROM orders o;
```

**C1 — `WHERE customer_id = 4242 AND rn <= 3`:** 0,082 ms. `customer_id` filtresi index'e indi, 20 satır sıralandı. Planda `Run Condition: (row_number() OVER (?) <= 3)` var: PG 15'ten beri `rn <= N` window'u erken durduruyor.

**C2 — `WHERE created_at >= '2026-12-23 23:00+03' AND rn = 1`:**

```
 Subquery Scan on v_orders_ranked (actual rows=240 loops=1)
   Filter: ((v_orders_ranked.created_at >= '2026-12-23 23:00:00+03'::timestamp with time zone) AND (v_orders_ranked.rn = 1))
   Rows Removed by Filter: 99760
   ->  WindowAgg (actual rows=100000 loops=1)
         ->  Incremental Sort (actual rows=2000000 loops=1)
               ->  Index Scan using orders_customer_id_idx on orders o (actual rows=2000000 loops=1)
 Execution Time: 2198.805 ms
```

`created_at` filtresi window'un içine inseydi `rn` farklı satırlara göre hesaplanırdı (o saatten önceki siparişler sıralamadan düşerdi). Anlam değişeceği için filtre dışarıda: 2M satır sıralanıyor, 2,2 saniye. Ayrıca sorgu muhtemelen yanlış soruyu soruyor: "son 1 saatte sipariş verip bu siparişi en son siparişi olan müşteriler" mi, yoksa "son 1 saatteki siparişler içinde müşteri başına en sonuncusu" mu? İkincisiyse filtre view'ın **içinde** olmalı, yani ayrı bir sorgu.

### 2.4 LIMIT içeren view: filtre her zaman sonra

```sql
CREATE VIEW v_latest_orders AS SELECT * FROM orders ORDER BY created_at DESC LIMIT 1000;
SELECT count(*) FROM v_latest_orders WHERE customer_id = 4242;
```

```
 Aggregate (actual rows=1 loops=1)
   ->  Subquery Scan on v_latest_orders (actual rows=0 loops=1)
         Filter: (v_latest_orders.customer_id = 4242)
         Rows Removed by Filter: 1000
         ->  Limit (actual rows=1000 loops=1)
               ->  Index Scan Backward using orders_created_at_idx on orders (actual rows=1000 loops=1)
```

Hızlı (0,24 ms), ama sonuç **0**. "4242'nin son siparişleri" sorusunu soran geliştirici "son 1000 siparişin içinde 4242'ninkiler" cevabını alıyor. `LIMIT`/`OFFSET`, `ORDER BY ... LIMIT` ya da `DISTINCT ON` içeren view'lar **filtrelenmek için değil, olduğu gibi okunmak için** yazılmalı.

### 2.5 Pushdown özet tablosu

| View'ın içinde | Dış filtre içeri iner mi? |
|---|---|
| Sadece join/WHERE (basit) | Evet, view tamamen erir |
| `GROUP BY` | Sadece gruplama kolonlarına konan filtre |
| Aggregate sonucu (`sum`, `count`) | Hayır (HAVING gibi dışarıda) |
| Window function | Sadece tüm window'ların `PARTITION BY` kolonları |
| `DISTINCT` | Sadece DISTINCT kolonlarına |
| `DISTINCT ON`, `LIMIT`, `OFFSET` | Hayır (anlam değişir) |
| `UNION ALL` | Evet, her koldaki sorguya ayrı ayrı |
| Volatile fonksiyon (`random()`, `nextval`) | Hayır |
| `security_barrier` view | Sadece `LEAKPROOF` fonksiyon/operatörler içeri iner |

`security_barrier` notu: RLS benzeri amaçla `CREATE VIEW ... WITH (security_barrier)` yazdıysan, kullanıcının `WHERE`'indeki leakproof olmayan fonksiyonlar view'ın kendi filtresinden **sonra** çalışır. Bu güvenlik için doğru ama index kullanımını engelleyebilir. Multi-tenant view'larda dış filtrelerin basit eşitlik/karşılaştırma olmasına dikkat et.

---

## 3. Materialized view (`03-matview.sql`)

### 3.1 Dashboard sorgusu: view vs matview

Son 30 günün bölge bazında günlük satışları:

```sql
CREATE VIEW v_daily_sales AS
SELECT (o.created_at AT TIME ZONE 'Europe/Istanbul')::date AS day, c.region,
       count(*) AS order_count, sum(o.amount) AS revenue
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'PAID' GROUP BY 1, 2;

SELECT day, sum(revenue) FROM v_daily_sales WHERE day >= date '2026-11-24' GROUP BY day ORDER BY day;
```

**Normal view üzerinden:**

```
 Sort (actual rows=30 loops=1)
   Buffers: shared hit=15250 read=2429
   ->  HashAggregate (actual rows=30 loops=1)
         ->  HashAggregate (actual rows=210 loops=1)
               ->  Hash Join (actual rows=138240 loops=1)
                     ->  Seq Scan on orders o (actual rows=138240 loops=1)
                           Filter: ((status = 'PAID'::text) AND (((created_at AT TIME ZONE 'Europe/Istanbul'::text))::date >= '2026-11-24'::date))
                           Rows Removed by Filter: 1861760
                     ->  Hash (actual rows=100000 loops=1)
                           ->  Seq Scan on customers c (actual rows=100000 loops=1)
 Execution Time: 410.715 ms
```

Filtre gruplama ifadesine kondu ve içeri indi (2.2'deki kural). Ama inen şey `(created_at AT TIME ZONE ...)::date >= ...`: kolonda fonksiyon (Ders 09), `created_at` index'i kullanılamıyor, 2M satır taranıyor. **410 ms, 17.679 buffer.**

**Matview:**

```sql
CREATE MATERIALIZED VIEW mv_daily_sales AS SELECT * FROM v_daily_sales;   -- 709 ms, 2.555 satır, 312 kB
CREATE INDEX mv_daily_sales_day_idx ON mv_daily_sales (day);
ANALYZE mv_daily_sales;
```

```
 Sort (actual rows=30 loops=1)
   Buffers: shared hit=21 read=2
   ->  HashAggregate (actual rows=30 loops=1)
         ->  Bitmap Heap Scan on mv_daily_sales (actual rows=210 loops=1)
               ->  Bitmap Index Scan on mv_daily_sales_day_idx (actual rows=210 loops=1)
                     Index Cond: (day >= '2026-11-24'::date)
 Execution Time: 0.105 ms
```

**410 ms → 0,1 ms, 17.679 → 23 buffer.** Matview sıradan bir tablo gibi okunur: index koyabilirsin, istatistiği vardır, planner onu tablo gibi planlar. Dikkat: matview'ın index'leri **senin işin**. Tanımdaki base tablo index'leri matview'a geçmez.

### 3.2 REFRESH: iki yol, iki kilit

| | `REFRESH MATERIALIZED VIEW` | `REFRESH MATERIALIZED VIEW CONCURRENTLY` |
|---|---|---|
| Nasıl | Sorguyu çalıştırır, sonucu **yeni bir dosyaya** yazar, eskisiyle değiştirir | Sorguyu temp tabloya çalıştırır, eskisiyle **diff**'ler, sadece farkı `DELETE`/`INSERT` eder |
| Kilit | `ACCESS EXCLUSIVE`: **okumalar da bekler** | `EXCLUSIVE`: okumalar devam eder, sadece başka refresh/yazma bekler |
| Ön şart | Yok | Matview'da **WHERE'siz, düz kolonlardan unique index**; matview daha önce doldurulmuş olmalı |
| Sonrası | Tertemiz yeni heap, bloat yok, `n_dead_tup=0` | Değişen satırlar kadar ölü tuple: **VACUUM gerekir** |
| WAL | Matview'ın tamamı kadar | Değişen satırlar kadar (az değişimde çok az; çok değişimde daha fazla) |

Unique index olmadan:

```
ERROR:  cannot refresh materialized view "ders11.mv_daily_sales" concurrently
HINT:  Create a unique index with no WHERE clause on one or more columns of the materialized view.
```

Expression index ya da partial unique index bu şartı **karşılamaz**. Matview'ın doğal anahtarı yoksa (ör. `GROUP BY` kolonları nullable) tanıma `row_number()` ile yapay anahtar eklemek yetmez, çünkü her refresh'te başka satırlara atanır ve diff her şeyi "değişti" sayar. Doğal anahtar (`GROUP BY` kolonları) en iyisidir.

### 3.3 Ölçüm: ne zaman hangisi daha pahalı?

Refresh maliyetini 100.000 satırlık (8,7 MB) `mv_customer_totals` üzerinde ölçtüm (`v_customer_totals`'ın materialize edilmiş hali, `customer_id` unique index'li):

| Senaryo | Süre | WAL | Filenode | Sonrası |
|---|---|---|---|---|
| E1: 1.000 yeni sipariş + normal REFRESH | 1.589 ms | **11 MB** | değişti (16564 → 16571) | 0 ölü tuple |
| E2: 1.000 yeni sipariş + CONCURRENTLY | 1.898 ms | **257 kB** | aynı | 1.000 insert, 951 delete, 951 ölü tuple |
| E3: her müşteriyi değiştiren güncelleme + CONCURRENTLY | 2.268 ms | **26 MB** | aynı | 80.396 insert + 80.396 delete, boyut **8,7 → 16 MB** |
| E4: aynı büyüklükte değişiklik + normal REFRESH | 1.673 ms | 11 MB | değişti | 8,7 MB, 0 ölü tuple |

Okuması:

- **Süreyi sorgu belirliyor.** Dört refresh de 1,6–2,3 s, çünkü hepsi 2M satırlık aggregate'i baştan çalıştırıyor. `CONCURRENTLY` sorguyu "artımlı" çalıştırmaz; sonucu tam hesaplar, sadece **yazmayı** artımlı yapar. Bir de diff maliyeti ekler (E2'de +%20, E3'te +%35).
- **WAL'ı değişim miktarı belirliyor.** Az değişimde `CONCURRENTLY` 43 kat az WAL yazdı (257 kB vs 11 MB). Replikaya, WAL arşivine ve CDC'ye (Ders 24–27) giden yük bu. Ama her satır değişince 26 MB yazdı: normal refresh'in **2,4 katı** (her değişen satır için DELETE + INSERT + index girişleri).
- **Filenode değişmesi:** Normal refresh yeni bir dosya yaratıp eskisini atar (`TRUNCATE` gibi). Logical replication matview'ları zaten yayınlamaz, ama fiziksel replikada bu, tüm matview'ın WAL'la taşınması demek.
- **Bloat:** E3'ten sonra matview 16 MB oldu, 81.347 ölü tuple. Autovacuum bunu temizler (matview'larda da çalışır), ama sık `CONCURRENTLY` refresh edilen büyük matview'ları `pg_stat_user_tables.n_dead_tup` ile izle (Ders 17).

> 👉 Karar: Okumalar refresh süresince bekleyemiyorsa `CONCURRENTLY`. Satırların büyük kısmı her refresh'te değişiyorsa (ör. "son 30 gün" kayan pencereli toplamlar) `CONCURRENTLY` hem daha yavaş hem daha çok WAL üretir. O zaman ya normal refresh'i kısa ve `lock_timeout`'lu yap, ya da iki matview'la "swap" stratejisine geç (5.4).

---

## 4. Kilit demosu: kim kimi bekletir? (`04-lock-demo.sh`)

**Senaryo 1: normal REFRESH sürerken dashboard okuması**

```
 oturum  |        mode         | granted | bekleme | bekletenler
---------+---------------------+---------+---------+-------------
 refresh | AccessExclusiveLock | t       | IO      | {}
 refresh | ExclusiveLock       | t       | IO      | {}

dashboard: ERROR:  canceling statement due to lock timeout
```

Refresh 1,6 s sürüyorsa dashboard isteği de 1,6 s bekler. 5 dakikada bir refresh = her 5 dakikada bir latency sıçraması. Matview büyüdükçe bu "kısa bir bekleme" dakikalara çıkar.

**Senaryo 2: CONCURRENTLY sürerken**

```
 oturum  |     mode      | granted
---------+---------------+---------
 refresh | ExclusiveLock | t

dashboard:  okunan = 95099     ← okuma beklemeden döndü, eski veriyi gördü
refresh2: ERROR:  canceling statement due to lock timeout   ← ikinci refresh bekler
```

Okuyucular refresh bitene kadar eski snapshot'ı görür (MVCC). Aynı matview'ı tazelemeye çalışan ikinci bir oturum ise kilit bekler. Spring Boot'ta 4 pod'da `@Scheduled` çalışıyorsa 4 refresh art arda sıraya girer ve aynı işi 4 kez yapar.

**Senaryo 3: uzun rapor + normal REFRESH = kuyruk** (prod kesintilerinin klasiği)

```
   oturum   |        mode         | granted | bekleme | bekletenler
------------+---------------------+---------+---------+-------------
 refresh    | AccessExclusiveLock | f       | Lock    | {8333}
 uzun_rapor | AccessShareLock     | t       | Timeout | {}

--- refresh henüz çalışmıyor, sadece bekliyor; yine de yeni okuma:
dashboard: ERROR:  canceling statement due to lock timeout
```

Bunu iyi anla. `uzun_rapor` sadece okuyor (`AccessShareLock`). `refresh` `AccessExclusiveLock` istiyor, alamıyor ve **kuyrukta bekliyor**. Yeni gelen `dashboard` da sadece okuyacak, `uzun_rapor` ile çakışmıyor. Ama PostgreSQL kilit kuyruğunda bekleyen `AccessExclusive`'in önüne geçmesine izin vermez (yoksa refresh sonsuza kadar aç kalırdı). Sonuç: 10 dakikalık bir rapor + 1 refresh = **10 dakika boyunca matview'ı okuyan herkes bekler.** Aynı mekanizma `ALTER TABLE`'da da var (Ders 16 ve 20).

**Senaryo 3b: refresh `lock_timeout = '500ms'` ile:**

```
refresh:   ERROR:  canceling statement due to lock timeout
dashboard: okunan = 95099
```

Refresh 500 ms'de vazgeçti, kuyruk dağıldı, dashboard okudu. Bir sonraki turda tekrar dener. **Normal refresh'i her zaman `lock_timeout` ile çalıştır.** (`CONCURRENTLY` de `EXCLUSIVE` istediği için yazanları ve diğer refresh'leri kuyruğa sokar; ona da koy.)

---

## 5. Refresh stratejileri (`05-refresh-stratejileri.sql`)

### 5.1 Tazelik kaydı ve tekil çalıştırma

PostgreSQL'de `pg_matviews` sadece `ispopulated` söyler; son refresh zamanı **yoktur**. Kendin tut:

```sql
CREATE PROCEDURE refresh_matview(p_matview regclass, p_concurrently boolean DEFAULT true) ...
    IF NOT pg_try_advisory_xact_lock(p_matview::oid::bigint) THEN
        RAISE NOTICE '% zaten tazeleniyor, atlandı', p_matview; RETURN;
    END IF;
    EXECUTE format('REFRESH MATERIALIZED VIEW %s %s', ...);
    INSERT INTO matview_refresh_log VALUES (p_matview, t0, clock_timestamp(), ...);
```

```
    matview     |          son_refresh          |       yas       | son_sure_ms
----------------+-------------------------------+-----------------+-------------
 mv_daily_sales | 2026-12-24 20:46:24.428224+03 | 00:00:00.000679 |       744.1
```

- `pg_try_advisory_xact_lock`: ikinci çağıran **beklemez, atlar** (senaryo 2'deki sıraya girme yok). Transaction bitince kilit kendiliğinden bırakılır.
- Log satırı refresh ile **aynı transaction'da**: refresh başarısızsa log da yazılmaz, alarm doğru çalışır.
- Alarm: `now() - son_refresh > 2 × periyot`. Ekranda da "son güncelleme: 14:35" göster. Kullanıcı bayat veriyi bilerek görsün.

### 5.2 Artımlı özet tablosu: "kapanmış gün değişmez"

Günlük satışlar için tam refresh 2M siparişi baştan toplar, oysa değişen sadece bugün (ve belki dün). Matview yerine normal bir tablo + upsert:

```sql
INSERT INTO daily_sales_summary AS s (day, region, order_count, revenue)
SELECT (o.created_at AT TIME ZONE 'Europe/Istanbul')::date, c.region, count(*), sum(o.amount)
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'PAID'
  AND o.created_at >= timestamptz '2026-12-23 00:00+03'      -- ham kolon: index kullanılır
GROUP BY 1, 2
ON CONFLICT (day, region) DO UPDATE
   SET order_count = EXCLUDED.order_count, revenue = EXCLUDED.revenue
   WHERE (s.order_count, s.revenue) IS DISTINCT FROM (EXCLUDED.order_count, EXCLUDED.revenue);
```

| | Süre | Dokunulan satır |
|---|---|---|
| `REFRESH MATERIALIZED VIEW CONCURRENTLY mv_daily_sales` | 702 ms | 2.555 satır yeniden hesaplandı |
| Artımlı upsert (son 2 gün) | **16,7 ms** | 7 satır |

Doğrulama (`EXCEPT` iki yönlü): `farkli_satir = 0`. `WHERE ... IS DISTINCT FROM`: değişmeyen satırı güncelleme, boşuna ölü tuple ve WAL üretme.

Bu strateji bir **iş kuralına** dayanıyor: "2 günden eski sipariş değişmez." Geç gelen iade/düzeltme varsa bu kural yanlıştır, o zaman 5.3.

### 5.3 Kirli anahtar kuyruğu: sadece değişenleri yeniden hesapla

`orders`'a dokunan her statement, etkilediği `customer_id`'leri bir kuyruğa yazar. Job sadece onları yeniden hesaplar:

```sql
CREATE UNLOGGED TABLE customer_totals_dirty (customer_id bigint PRIMARY KEY);

CREATE TRIGGER orders_mark_dirty_ins AFTER INSERT ON orders
    REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION mark_customer_dirty();
-- fonksiyon: INSERT INTO customer_totals_dirty SELECT DISTINCT customer_id FROM new_rows ON CONFLICT DO NOTHING;

-- job:
WITH claimed AS (DELETE FROM customer_totals_dirty RETURNING customer_id),
     fresh   AS (SELECT customer_id, count(*), sum(amount), max(created_at) FROM orders
                 WHERE customer_id IN (SELECT customer_id FROM claimed) AND status <> 'CANCELLED'
                 GROUP BY customer_id)
INSERT INTO customer_totals SELECT * FROM fresh
ON CONFLICT (customer_id) DO UPDATE SET ...;
```

| Ölçüm | Sonuç |
|---|---|
| 10.000 satırlık INSERT, trigger yok / var | 82 ms / 101 ms (tek ölçüm, gürültülü) |
| Kuyrukta kirli müşteri (10.000 insert + 300 düzeltme) | 10.270 |
| Sadece kirlileri yeniden hesapla | **325 ms** |
| Aynı iş tam REFRESH ile | 1.806 ms |
| Doğrulama (`customer_totals` vs `mv_customer_totals`) | `farkli_satir = 0` |

Dikkat edilecekler:

- **Statement-level trigger + transition table** (`REFERENCING NEW TABLE`): satır başına değil statement başına bir çağrı. Toplu insert'te ucuz. Ama Hibernate batch'i kapalıysa her satır ayrı statement olur ve trigger her satırda çalışır (Ders 19).
- DELETE için `OLD TABLE` ile ayrı trigger; `customer_id` güncellenebiliyorsa UPDATE'te eski ve yeni değeri birlikte yazmalısın. Müşterinin tüm siparişleri iptal olduysa özet satırını **silmen** gerekir (demoda 10.270 kirli müşteriden 10.257'si yazıldı, aradaki 13 böyle).
- Kuyruk `UNLOGGED`: crash'te boşalır. Kabul edilemezse normal tablo kullan, ya da crash sonrası tam refresh yap.
- Birden fazla worker kuyruğu paylaşacaksa `DELETE ... WHERE customer_id IN (SELECT ... FOR UPDATE SKIP LOCKED LIMIT 1000)` (Ders 16).
- Trigger yerine uygulama tarafında aynı transaction'da kuyruğa yazmak ya da CDC (Debezium, Ders 25) ile değişiklikleri dinlemek de mümkün. CDC trigger yükünü yazma yolundan çıkarır.

### 5.4 Strateji seçim tablosu

| Durum | Strateji |
|---|---|
| Küçük matview, birkaç dakikalık bayatlık kabul, okuma refresh sırasında bekleyebilir | Normal `REFRESH` + `lock_timeout` + log |
| Okuma bekleyemez, her refresh'te satırların küçük bir kısmı değişir | `REFRESH CONCURRENTLY` + unique index + autovacuum izleme |
| Okuma bekleyemez ve satırların çoğu değişir | İki matview + view swap: `mv_x_new` doldur, `CREATE OR REPLACE VIEW v_x AS SELECT * FROM mv_x_new` (kısa kilit), eskisini düşür. Ya da normal tablo + `TRUNCATE`'siz upsert |
| Zaman bazlı veri, eski dönem değişmez | Artımlı özet tablosu (5.2), büyürse partitioning (Ders 13) |
| Geç gelen değişiklikler var, anahtar bazlı toplam | Kirli anahtar kuyruğu (5.3) ya da CDC ile güncellenen özet |
| Gerçek zamanlı olmalı, yazma yükü düşük | Aynı transaction'da sayaç güncelleme (dikkat: sıcak satırda lock contention, Ders 16) |

Zamanlama için seçenekler: `pg_cron` (DB içinde, managed servislerde genelde var), uygulamada `@Scheduled` + advisory lock (6. bölüm) ya da Kubernetes CronJob. Hangisini seçersen seç: **tekil çalışma, timeout, log, alarm** dördü de olmalı.

---

## 6. View'lar ve migration'lar (`06-view-ve-migration.sql`)

```
--- A: SELECT * view oluşturulurken açılır; sonradan eklenen kolon view'da yok
 column_name
 id
 amount

--- B: view'ın kullandığı kolonun tipi değiştirilemez
ERROR:  cannot alter type of a column used by a view or rule
DETAIL:  rule _RETURN on view v_demo depends on column "amount"

--- C: CREATE OR REPLACE VIEW sadece sona kolon ekleyebilir
ERROR:  cannot change name of view column "amount" to "note"

--- D: WITH NO DATA ile oluşturulan matview okunamaz
ERROR:  materialized view "mv_demo" has not been populated
ERROR:  CONCURRENTLY cannot be used when the materialized view is not populated
```

Flyway açısından sonuçları:

- **`SELECT *` view'ı yalan söyler.** Tabloya kolon ekledin, view'ı kullanan entity kolonu göremiyor. View'larda kolonları açık yaz.
- **Tip değişikliği migration'ı view yüzünden patlar.** `DROP VIEW` → `ALTER TABLE` → `CREATE VIEW` aynı migration'da olmalı. Bağımlı view zincirleri (view üstünde view) varsa hepsini sırayla. Bu yüzden view'ları `R__v_order_details.sql` gibi **repeatable migration** olarak tutmak işini kolaylaştırır: tanım değişince Flyway yeniden çalıştırır. Ama tablo değişikliği yapan versioned migration'da yine önce DROP etmen gerekir.
- **Matview'da `OR REPLACE` yok.** Tanımı değiştirmek için `DROP` + `CREATE`. `CREATE MATERIALIZED VIEW ... AS ...` (veriyle) migration'ı sorgu süresince çalışır ve kilit tutar. `WITH NO DATA` ile oluşturursan ilk refresh'e kadar her okuma hata verir, ilk refresh de `CONCURRENTLY` olamaz. Büyük matview için: yeni adla oluştur (`mv_x_v2`), doldur, okumayı çeviren view'ı/uygulamayı değiştir, eskiyi sonra düşür.

---

## 7. Spring Boot tarafı

Örnek proje: [`examples/11-view-materialized-view`](../../examples/11-view-materialized-view) (Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers).

### 7.1 Matview'ı okumak

JdbcTemplate ile tablo gibi oku (`DailySalesRepository`). JPA kullanıyorsan matview'ı salt-okunur entity olarak eşle:

```java
@Entity
@Immutable                       // Hibernate dirty checking yapmaz, update üretmez
@Table(name = "mv_daily_sales")
public class DailySalesView {
    @EmbeddedId DailySalesId id;  // (day, region): matview'ın unique index'i
    long orderCount;
    BigDecimal revenue;
}
```

- `@Immutable` olmadan Hibernate entity'yi değişmiş sanıp `UPDATE mv_daily_sales` üretebilir, o da hata verir.
- Matview'ın gerçek bir anahtarı olmalı (CONCURRENTLY için zaten gerekli). `@Id` olarak rastgele bir kolon seçersen persistence context aynı id'li satırları tek entity'ye çökertir ve **sessizce eksik sonuç** dönersin.
- `@Subselect("SELECT ...")` ile hiç view yaratmadan da eşleyebilirsin. Bu da bir view'dır: aynı pushdown kuralları geçerli, Hibernate onu `from ( ... )` içine koyar.
- Spring Data projection (`interface DailySalesRow { LocalDate getDay(); ... }`) ile matview'dan sadece gereken kolonları çek.

### 7.2 Refresh'i güvenli tetiklemek

`MatviewRefresher.refresh(name, concurrently, lockTimeout, statementTimeout)`:

```java
return tx.execute(status -> {
    String qualified = jdbc.queryForObject(
        "SELECT format('%I.%I', schemaname, matviewname) FROM pg_matviews " +
        "WHERE matviewname = ? AND schemaname = ANY (current_schemas(false))", String.class, matview);
    Boolean locked = jdbc.queryForObject(
        "SELECT pg_try_advisory_xact_lock(hashtextextended(?, 11))", Boolean.class, qualified);
    if (!Boolean.TRUE.equals(locked)) return RefreshResult.SKIPPED_ALREADY_RUNNING;

    jdbc.execute("SET LOCAL lock_timeout = '" + lockTimeout.toMillis() + "ms'");
    jdbc.execute("SET LOCAL statement_timeout = '" + statementTimeout.toMillis() + "ms'");
    jdbc.execute("REFRESH MATERIALIZED VIEW " + (concurrently ? "CONCURRENTLY " : "") + qualified);
    jdbc.update("INSERT INTO matview_refresh_log ...");
    return RefreshResult.REFRESHED;
});
```

- `REFRESH` bind parametresi almaz. İsmi string'e eklemeden önce `pg_matviews`'ta doğrula ve `format('%I.%I')` ile quote et (SQL injection ve büyük/küçük harf sorunu).
- `SET LOCAL`: sadece bu transaction için. Düz `SET` yazarsan ayar HikariCP havuzundaki bağlantıda **kalır** ve o bağlantıyı alan bir sonraki istek de 2 saniyelik lock_timeout ile çalışır.
- Advisory lock `xact` versiyonu: transaction bitince bırakılır, bağlantı havuzda kirli kalmaz. Session-level `pg_advisory_lock` kullanırsan unlock'u unutmak = sonsuza kadar kilitli.
- ShedLock kullanıyorsan advisory lock yerine o da olur. Ama ShedLock'un `lockAtMostFor` süresi refresh'ten kısaysa iki pod yine üst üste biner; DB tarafındaki kilit ikinci bir emniyet.

`DailySalesRefreshJob`: `@Scheduled(fixedDelayString = "${ders11.refresh.daily-sales-delay:PT5M}")`. **`fixedRate` değil `fixedDelay`**: refresh 5 dakikayı aşarsa `fixedRate` çağrıları birikir. Hata yutulmaz, log'lanır; tazelik alarmı `MatviewFreshness.isStale(...)` ile (ör. Actuator `HealthIndicator` ya da Micrometer gauge: "saniye cinsinden yaş").

### 7.3 Testler (`MatviewTest`)

| Test | Kanıtladığı |
|---|---|
| `view_inlineEdilir_veGereksizLeftJoinKaldirilir` | `EXPLAIN` çıktısında view yok, `orders_customer_id_idx` var; sadece orders kolonları istenince `customers` plandan çıkıyor |
| `matviewEskiVeriyiGosterir_refreshSonrasiGuncellenir_veLoglanir` | Insert sonrası matview eski; `isStale=true`; refresh sonrası +10 ve `isStale=false` |
| `concurrentlyRefreshOkuyuculariBloklamaz` | Başka thread'de `CONCURRENTLY` refresh transaction'ı açıkken, 500 ms lock_timeout'lu okuma başarılı |
| `normalRefreshOkuyuculariBloklar` | Aynısı normal refresh ile: `CannotAcquireLockException` (lock timeout) |
| `ikinciRefreshBeklemedenAtlanir` | Refresh sürerken ikinci çağrı beklemeden `SKIPPED_ALREADY_RUNNING` |
| `uzunOkumaVarkenRefreshKuyrugaGirmez_lockTimeoutIleVazgecer` | Uzun okuma varken normal refresh lock_timeout ile vazgeçiyor, ardından yeni okumalar beklemiyor (senaryo 3b) |

> ⚠️ **Dürüst not:** `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı engelliyor (403) ve Docker yok (Testcontainers çalışamaz). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Yaptığım: `MatviewRefresher`, `MatviewFreshness`, `DailySalesRepository`'yi Ubuntu paketindeki Spring JDBC/TX **4.3** ve pgjdbc 42.7.2 ile derledim (`DailySalesRefreshJob` slf4j olmadığı için, `Ders11Application` Boot olmadığı için derlenmedi). Flyway migration'ını `psql` ile PostgreSQL 16.16'ya uyguladım ve testlerdeki 6 senaryoyu (12 kontrol) Spring Boot'suz bir deneme programında üç kez koştum: üçünde de hepsi geçti. Bu deneme bir hatayı da yakaladı: log tablosunda kolon adı `concurrently` idi, bu PostgreSQL'de **ayrılmış kelime** ve migration patlıyordu; `is_concurrent` yaptım. Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 8. Sık yapılan hatalar ve anti-patternler

1. **"View sorguyu hızlandırır" sanmak.** View sadece bir isimdir. Hızlandıran şey materialize etmek ya da doğru index'tir.
2. **View üstünde view üstünde view.** Her katman makul görünür. Ama en üstte bir `GROUP BY`/window/`DISTINCT` varsa dış filtre aşağı inemez ve tüm zincir her çağrıda baştan hesaplanır. Plan okunmaz hale gelir. İki katmandan fazlasını şüpheyle karşıla, planı `EXPLAIN` ile kontrol et.
3. **`LIMIT`/`DISTINCT ON`'lu view'ı filtrelemek.** Hem yanlış sonuç hem tam tarama (2.4, alıştırma).
4. **Gruplama ifadesinde fonksiyon** (`created_at::date`). Filtre içeri iner ama index'i kullanamaz (3.1). Ham kolon aralığıyla filtrele ya da ifadeye expression index koy (Ders 04).
5. **"Her şeyi gösteren" INNER JOIN view'ı** ile 2 kolon okumak. Opsiyonel boyutları `LEFT JOIN` + PK yap ki join removal çalışsın.
6. **Matview'a index koymamak.** Base tablonun index'leri matview'a geçmez; 2.555 satırlık matview'da fark etmez, 5M satırlıkta seq scan.
7. **Normal REFRESH'i `lock_timeout`'suz çalıştırmak.** Senaryo 3: tek bir uzun rapor tüm dashboard'u durdurur.
8. **Her pod'da `@Scheduled` refresh** ve tekil çalıştırma yok. Aynı refresh N kez, kilit kuyruğu, N kat CPU.
9. **CONCURRENTLY'yi her duruma koymak.** Çoğu satır değişiyorsa daha yavaş, daha çok WAL, iki kat bloat (3.3).
10. **Tazeliği izlememek.** PostgreSQL son refresh zamanını tutmaz; cron sessizce düşerse kimse fark etmez.
11. **Matview'ı OLTP okumalarında "doğruluk kaynağı" yapmak.** Bakiye, stok gibi okunduğu anda doğru olması gereken veri matview'dan okunmaz. Matview raporlama ve dashboard içindir.
12. **`SELECT *` ile view tanımlamak** ve sonra eklenen kolonun neden görünmediğine şaşırmak (6).

---

## 9. Prod kontrol listesi

**View'lar**
- [ ] Kritik view'lı sorguların `EXPLAIN (ANALYZE, BUFFERS)` çıktısında `Subquery Scan ... Filter:` var mı? Varsa filtre içeri inmiyor demektir; nedeni (aggregate, window, LIMIT) belli mi?
- [ ] View tanımlarında `SELECT *` yok, kolonlar açık.
- [ ] Opsiyonel boyut tabloları `LEFT JOIN` + PK/unique ile bağlı.
- [ ] View katmanı en fazla 2; her view Flyway'de repeatable migration (`R__`) olarak duruyor.
- [ ] Tablo tipi değiştiren migration'lar bağımlı view'ları düşürüp yeniden oluşturuyor (`pg_depend` / `\d+` ile kontrol).

**Materialized view'lar**
- [ ] Her matview'da sorgulara uygun index'ler ve (CONCURRENTLY kullanılıyorsa) WHERE'siz, düz kolonlu unique index var.
- [ ] Refresh: tekil (advisory lock / ShedLock / pg_cron), `lock_timeout` ve `statement_timeout` ayarlı, `fixedDelay`.
- [ ] Refresh süresi ve son başarılı zaman loglanıyor. Alarm: yaş > 2 × periyot ve refresh süresi > periyodun %50'si.
- [ ] `CONCURRENTLY` kullanılan matview'larda `n_dead_tup` ve boyut izleniyor; autovacuum yetişiyor.
- [ ] Refresh'in ürettiği WAL ölçüldü (replika lag'i, arşiv boyutu). Büyük matview'larda refresh saatleri trafik dışı mı?
- [ ] Ekranda "son güncelleme zamanı" gösteriliyor; iş birimi bayatlık süresini kabul etti.
- [ ] Refresh süresi büyümeye devam ediyorsa artımlı özete geçiş planı var (5.2–5.4).

---

## 10. Mini quiz

1. `v_customer_totals` (`GROUP BY customer_id`) üzerinden `WHERE customer_id = 42` 0,05 ms, `WHERE order_count > 30` 2 saniye sürüyor. Neden? İkincisini hızlandırmanın iki yolu nedir?
2. 8 tabloyu `INNER JOIN` ile bağlayan bir view'dan endpoint sadece `orders` kolonlarını okuyor. View'ı nasıl değiştirirsen join'ler plandan kalkar? Şartlar neler?
3. Dashboard'un okuduğu matview her 5 dakikada normal `REFRESH` ile tazeleniyor, refresh 3 saniye sürüyor. Bir gün dashboard 12 dakika boyunca yanıt vermiyor. Refresh yine 3 saniye sürmüş. Ne olmuş olabilir, nasıl önlenir?
4. 2M satırlık bir matview'da "son 30 günün müşteri toplamları" tutuluyor ve her refresh'te satırların ~%90'ı değişiyor. Ekip okumalar bloklanmasın diye `CONCURRENTLY`'ye geçti. Hangi üç metrik kötüleşir? Alternatifin ne?
5. `REFRESH MATERIALIZED VIEW CONCURRENTLY` sorguyu artımlı mı çalıştırır? Ölçümde neden 1.000 satır değiştiğinde de 1,9 s sürdü?

## 11. Alıştırma (`07-alistirma.sql`)

Ekip "son 30 günün en iyi 100 müşterisi" için `ORDER BY revenue_30d DESC LIMIT 100` içeren bir view yazmış. Bölge ekranı bunu `WHERE region = 'Ege'` ile kullanıyor (saniyede ~20 istek):

1. Bölge ekranı neden 100 değil ~10 satır dönüyor? Neden her çağrıda ~160 bin sipariş işleniyor? Planda bunu gösteren satırları bul.
2. Doğru sonucu (her bölgenin kendi ilk 100'ü) veren bir tanım yaz.
3. Bunu dashboard okumalarını bloklamadan 5 dakikada bir tazelenebilecek bir matview'a çevir. Gerekli index'leri ekle, bölge sorgusunun önce/sonra planını karşılaştır.
4. Refresh'in son ne zaman başarılı olduğunu nereden bileceksin?

Çözüm: `08-alistirma-cozum.sql` (önce kendin dene).

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. `customer_id` gruplama kolonu: gruba konan filtre gruplamadan önceki satırlara konan filtreyle aynı sonucu verir, planner onu `GROUP BY`'ın altına iter ve index'e gider. `order_count` ise aggregate sonucu: her grubu bitirmeden bilinemez, filtre `HAVING` gibi aggregate'in üstünde kalır, 100.000 grubun hepsi hesaplanır. Hızlandırmak: (a) sonucu materialize et (`mv_customer_totals` + `order_count` index'i) ve bayatlığı kabul et, (b) `order_count`'ı yazma anında ya da kirli anahtar kuyruğuyla güncellenen bir özet tablosunda tut ve index'le.
2. Boyut tablolarını `LEFT JOIN` yap. Join removal şartları: (i) `LEFT JOIN` (sağ taraf satır eleyemez), (ii) sağ tarafın join kolonu unique/PK (satır çoğaltamaz), (iii) sorgu sağ tarafın hiçbir kolonunu kullanmıyor (SELECT, WHERE, ORDER BY dahil). INNER JOIN eşi olmayan satırı elediği için FK olsa bile PostgreSQL onu kaldırmaz. Dikkat: INNER → LEFT dönüşümü, FK `NOT NULL` değilse sonucu değiştirebilir; kontrol et.
3. Kilit kuyruğu: matview üzerinde 12 dakikalık bir rapor (ya da açık kalmış bir transaction, `idle in transaction`) `AccessShareLock` tutuyordu. Refresh `AccessExclusiveLock` için kuyruğa girdi, arkasındaki tüm yeni okumalar da refresh'in arkasında bekledi. Refresh başladığında 3 saniye sürdü, ama bekleme 12 dakikaydı. Önlem: refresh'e `SET LOCAL lock_timeout = '2s'` (vazgeçsin, sonraki turda denesin), okumalar bekleyemiyorsa `CONCURRENTLY`, rapor sorgularına `statement_timeout`, `idle_in_transaction_session_timeout`. Teşhis: `pg_stat_activity` + `pg_blocking_pids()`.
4. (a) Refresh süresi (sorgu + diff + satır başına DELETE/INSERT), (b) WAL hacmi (ölçümde normal refresh'in 2,4 katı; replika lag ve arşiv), (c) bloat: matview neredeyse iki katına çıkar, autovacuum yükü artar ve okumalar şişmiş tabloyu tarar. Alternatif: normal refresh + `lock_timeout` (kısa kilit kabul edilebiliyorsa) ya da yeni bir matview'ı doldurup okuma view'ını ona çevirmek (swap). Asıl çözüm genelde "son 30 gün"ü günlük özetlerden toplamak: gün bazında artımlı tablo (5.2) + okumada 30 günü topla.
5. Hayır. Tanım sorgusunu **baştan, tam** çalıştırır, sonucu temp tabloya yazar, eski içerikle karşılaştırır (full join), sadece farkı uygular. Artımlı olan sadece yazma tarafı. 1.000 satır değişse de 2M siparişlik aggregate baştan hesaplandığı için ~1,9 s sürdü; normal refresh'ten biraz uzun, çünkü üstüne diff maliyeti var. Hesaplamayı artımlı yapmak istiyorsan özet tablosu + upsert (5.2/5.3).

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>08-alistirma-cozum.sql</code>)</b></summary>

**1.** Önceki plan:

```
 Subquery Scan on v_top_customers_30d (actual rows=11 loops=1)
   Filter: (v_top_customers_30d.region = 'Ege'::text)
   Rows Removed by Filter: 89
   Buffers: shared hit=1086 read=2551, temp read=844 written=1670
   ->  Limit (actual rows=100 loops=1)
         ->  Sort (actual rows=100 loops=1)
               Sort Method: top-N heapsort  Memory: 36kB
               ->  HashAggregate (actual rows=83888 loops=1)
                     Batches: 9  Memory Usage: 8273kB  Disk Usage: 7552kB
                     ->  Hash Join (actual rows=158740 loops=1)
                           ->  Bitmap Heap Scan on orders o (actual rows=158740 loops=1)
                           ->  Hash (actual rows=100000 loops=1)
                                 ->  Seq Scan on customers c (actual rows=100000 loops=1)
 Execution Time: 163.935 ms
```

`Filter: region = 'Ege'` **`Limit`'in üstünde**: önce tüm Türkiye'nin ilk 100'ü bulunuyor, sonra içinden Ege'liler (11 tane) süzülüyor. Sonuç yanlış. Filtre içeri inemiyor, çünkü inseydi sorgunun anlamı değişirdi (planner bu dönüşümü yapmaz). Her çağrıda 158.740 sipariş join'leniyor, 83.888 grup hesaplanıyor ve `work_mem` yetmediği için hash aggregate diske taşıyor (`Batches: 9, Disk Usage: 7552kB`). Saniyede 20 istek × 164 ms ≈ 3,3 CPU saniyesi/saniye: tek başına 3 çekirdek.

**2–3.** Bölge başına sıralama window function ile, `LIMIT` yerine `rank_in_region <= 100`:

```sql
CREATE MATERIALIZED VIEW mv_top_customers_30d AS
SELECT id, name, region, revenue_30d, rank_in_region
FROM (
    SELECT c.id, c.name, c.region, sum(o.amount) AS revenue_30d,
           row_number() OVER (PARTITION BY c.region ORDER BY sum(o.amount) DESC, c.id) AS rank_in_region
    FROM orders o JOIN customers c ON c.id = o.customer_id
    WHERE o.status = 'PAID' AND o.created_at >= timestamptz '2026-11-24 00:00+03'
    GROUP BY c.id, c.name, c.region
) t
WHERE rank_in_region <= 100;

CREATE UNIQUE INDEX mv_top_customers_30d_uq ON mv_top_customers_30d (id);                       -- CONCURRENTLY için
CREATE INDEX mv_top_customers_30d_region_idx ON mv_top_customers_30d (region, rank_in_region);  -- ekran için
```

Sonraki plan:

```
 Sort (actual rows=100 loops=1)
   Buffers: shared hit=2 read=3
   ->  Bitmap Heap Scan on mv_top_customers_30d (actual rows=100 loops=1)
         ->  Bitmap Index Scan on mv_top_customers_30d_region_idx (actual rows=100 loops=1)
               Index Cond: (region = 'Ege'::text)
 Execution Time: 0.048 ms
```

**164 ms → 0,05 ms**, 11 yanlış satır → her bölge için doğru 100 satır (7 bölge × 100 = 700 satır). `ORDER BY ..., c.id`: eşit cirolu müşterilerde sıralama deterministik olsun. Yoksa her refresh'te rank'ler yer değiştirir, CONCURRENTLY diff'i boşuna satır günceller.

Refresh (`CALL refresh_matview('mv_top_customers_30d')`, CONCURRENTLY + advisory lock + log): **220 ms**. 5 dakikada bir rahat. Not: tanımda tarih sabit (`2026-11-24`). Gerçekte `now() - interval '30 days'` yazarsın: matview tanımında `now()` kullanmak serbest, her refresh'te yeniden değerlendirilir ("kayan pencere"). Ama bu yüzden her refresh'te çok satır değişir; 3.3'teki uyarı burada da geçerli (700 satırda önemsiz).

**4.** `matview_refresh_log` (`refresh_matview` prosedürü, refresh ile aynı transaction'da yazıyor): `now() - max(finished_at)`. Alarm eşiği 10 dakika (2 × periyot). Ekranda "son güncelleme" olarak da göster.

</details>
