# Ders 14 — Partitioning II (operasyon): yaşam döngüsü, pg_partman, DETACH CONCURRENTLY, index'ler, büyük tabloyu taşımak

> ⏱️ Süre: ~30 dk (20 dk okuma + 10 dk demo)  
> 🎯 Hedef: Partition'lı bir tabloyu prod'da **kesintisiz** yönetmek. Her DDL'in parent'ta hangi lock'u aldığını bilmek. Yeni ayı ATTACH ile açmak, eski ayı CONCURRENTLY ile atmak, dolu tabloya yazmaları durdurmadan index eklemek, 459 MB'lık partition'sız tabloyu **15 ms'lik** bir geçişle partition'lı yapmak. Bunları Spring Boot'ta güvenle otomatikleştirmek.

Ders 13'te partition'ın **neden** ve **nasıl** budandığını gördük. Bu ders operasyonla ilgili: partition'lı tablo yıllarca yaşar. Her ay bir partition açılır, biri atılır, arada index eklenir. Bu işlerin her biri bir DDL ve her DDL bir lock alır. Prod'da patlayan şey neredeyse hiçbir zaman sorgu değil, **yanlış lock'u yanlış anda alan bir bakım komutudur**.

**Prod'da ne patlar?**

- Gece retention job'u `DETACH PARTITION` çalıştırıyor. O sırada 6 dakikalık bir rapor sorgusu tabloyu okuyor. DETACH ACCESS EXCLUSIVE için kuyruğa giriyor, arkasına **bütün** uygulama sorguları diziliyor. Ocak'la hiç ilgisi olmayan 1 ms'lik bir sorgu bu derste **4 saniye** bekledi (3.1). Prod'da bu 6 dakikalık kesinti demek.
- `DETACH ... CONCURRENTLY` deploy timeout'una takılıp yarıda kesiliyor. Partition "detach pending" durumunda kalıyor: o ayın satırları **sorgulardan kayboluyor**, o aya insert'ler hata veriyor, bir sonraki retention çalışması da "already pending detach" ile patlıyor (3.2).
- Dolu tabloya Flyway ile `CREATE INDEX ON events (...)` ekleniyor. 13 partition'ın hepsinde SHARE lock: index bitene kadar **bütün yazmalar** duruyor (4.1).
- `pg_partman` kuruldu, DEFAULT partition'ı açık. Uygulama yanlış saat dilimiyle "gelecek yıl" tarihli satır yazıyor, satırlar sessizce DEFAULT'a doluyor. Aylar sonra o ayın partition'ı açılamıyor (5.4). Ayrıca DEFAULT varken `DETACH CONCURRENTLY` **hiç çalışmıyor** (5.5).
- 500 GB'lık tabloyu partition'a geçirmek için "yeni tabloya `INSERT ... SELECT`" planlanıyor: günlerce süren kopya, iki katı disk, devasa WAL, replica lag. Halbuki eski tabloyu **ilk partition** olarak bağlamak milisaniyeler sürer (6).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/14-partitioning-operasyon
psql -h localhost -U postgres -d dersler -f 01-setup.sql            # ~50 sn
psql -h localhost -U postgres -d dersler -f 02-attach.sql           # bilerek hata veren bir komut var
PSQL="psql -h localhost -U postgres -d dersler" ./03-detach-concurrently.sh   # 3 oturumlu lock demosu, ~20 sn
psql -h localhost -U postgres -d dersler -f 04-index-rollout.sql    # \gexec kullanır
psql -h localhost -U postgres -d dersler -f 05-pg-partman.sql       # pg_partman eklentisi gerekir (5.0)
psql -h localhost -U postgres -d dersler -f 06-legacy-migration.sql
# alıştırma: 07-alistirma.sql, çözüm: 08-alistirma-cozum.sql
```

| Tablo | Satır | Not |
|---|---|---|
| `ders14.events` | 2.628.000 | Aylık `RANGE (created_at)`, 2026'nın 12 ayı (~42 MB/partition). PK `(id, created_at)` |
| `ders14.orders` | 3.153.000 (459 MB, index'lerle) | **Partition'sız**, 3 yıllık. 6. bölümde kesintisiz partition'a taşınır |
| `ders14.page_views` | 525.001 | `pg_partman` yönetiminde (5. bölüm) |

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `shared_buffers=128MB`, `max_parallel_workers_per_gather=0`, `track_io_timing=on`, `wal_level=logical`) gerçekten çalıştırılarak alındı, okunurluk için kısaltıldı. Docker daemon'u ortamda çalışmadığı için repodaki `postgres:17` compose'u yerine `initdb` + `pg_ctl` ile kurduğum PG 16'yı kullandım. `pg_partman` 5.0.1'i Ubuntu paketinden (`postgresql-16-partman`) kurdum. Kullandığım her özellik (DETACH CONCURRENTLY: PG14+, ATTACH'in SHARE UPDATE EXCLUSIVE'i: PG12+) PG 17'de aynı. Süreler makineye göre değişir; lock modları, DEBUG mesajları ve plan şekilleri değişmez.
>
> ⚠️ Resmî `postgres:17` imajında **pg_partman yok**. 5. bölümü çalıştırmak için ya `postgresql-17-partman` paketli kendi imajını kur ya da çıktıları okuyarak geç.

---

## 1. Zihin modeli: her partition DDL'i bir lock'tur

Partition'lı tabloda iki tür nesne var: **parent** (bütün uygulama sorgularının girdiği kapı) ve **partition** (çoğu zaman o an kimsenin kullanmadığı tek bir ay). Kural basit: **parent'ta ACCESS EXCLUSIVE alan her komut, o anki en uzun sorgu kadar bütün tabloyu durdurabilir.** Komut lock'u beklerken arkasına gelen sıradan SELECT'ler de onun arkasında kuyruğa girer (Ders 16).

Bu derste `pg_locks` ile ölçtüğüm tablo:

| Komut | Parent'ta | Partition'da | Okuma/yazma bekler mi? |
|---|---|---|---|
| `CREATE TABLE x PARTITION OF p ...` | **AccessExclusive** | (yeni) | **Evet**, kısa ama kuyruk riski |
| `ALTER TABLE p ATTACH PARTITION x ...` | ShareUpdateExclusive | AccessExclusive (+ doğrulama taraması) | Hayır (parent'ta) |
| `ALTER TABLE p DETACH PARTITION x` | **AccessExclusive** | AccessExclusive | **Evet** |
| `ALTER TABLE p DETACH PARTITION x CONCURRENTLY` | ShareUpdateExclusive (+ eski snapshot'ları bekler) | | Hayır |
| `CREATE INDEX ON p (...)` | Share (parent + **her** partition) | Share | Yazmalar **evet** |
| `CREATE INDEX ... ON ONLY p` + her partition'da `CREATE INDEX CONCURRENTLY` + `ALTER INDEX ... ATTACH PARTITION` | anlık | ShareUpdateExclusive | Hayır |
| `ALTER TABLE ... ADD CONSTRAINT ... CHECK (...) NOT VALID` | AccessExclusive, anlık (tarama yok) | | Çok kısa |
| `ALTER TABLE ... VALIDATE CONSTRAINT` | ShareUpdateExclusive (tarar) | | Hayır |

Bu dersin bütün teknikleri bu tablodan çıkar: **parent'ı AccessExclusive'den uzak tut, tarama gereken işi ShareUpdateExclusive altında yap, AccessExclusive gerekiyorsa sadece katalog değiştiren milisaniyelik adıma indir ve `lock_timeout` ile koru.**

---

## 2. Yeni partition: `ATTACH` ve CHECK hilesi (`02-attach.sql`)

### 2.1 Üç deneme, aynı tablo

Ocak 2027'yi **ayrı tablo** olarak açıp doldurdum (223.200 satır, 17 MB), sonra üç şekilde bağladım:

```sql
CREATE TABLE events_2027_01 (LIKE events INCLUDING DEFAULTS INCLUDING CONSTRAINTS);
INSERT INTO events_2027_01 SELECT ...;      -- bulk load, parent'a hiç dokunmadan
ALTER TABLE events ATTACH PARTITION events_2027_01
  FOR VALUES FROM ('2027-01-01 00:00+00') TO ('2027-02-01 00:00+00');
```

| Deneme | Hazırlık | ATTACH süresi | DEBUG1 ne diyor |
|---|---|---|---|
| (a) | Hiçbir şey | **190 ms** | 3 index kuruluyor + tablo taranıyor |
| (b) | 3 index önceden kuruldu, PK için **UNIQUE index** | **81 ms** | `building index "events_2027_01_pkey"` + `verifying table "events_2027_01"` |
| (c) | (b) + UNIQUE index'i `PRIMARY KEY USING INDEX` ile constraint'e çevir + sınırla birebir CHECK | **0,9 ms** | `partition constraint for table "events_2027_01" is implied by existing constraints` |

```sql
-- (c)'nin hazırlığı
ALTER TABLE events_2027_01 ADD CONSTRAINT events_2027_01_pkey PRIMARY KEY USING INDEX events_2027_01_pk_idx;
ALTER TABLE events_2027_01 ADD CONSTRAINT events_2027_01_bound
  CHECK (created_at >= '2027-01-01 00:00+00' AND created_at < '2027-02-01 00:00+00');
SET client_min_messages = debug1;    -- ATTACH'in ne yaptığını görmenin tek yolu
ALTER TABLE events ATTACH PARTITION events_2027_01 FOR VALUES FROM (...) TO (...);
-- DEBUG:  partition constraint for table "events_2027_01" is implied by existing constraints
ALTER TABLE events_2027_01 DROP CONSTRAINT events_2027_01_bound;   -- artık gereksiz
```

Nasıl okunur:

- ATTACH, satırların sınıra uyduğunu **tarayarak** doğrular. Partition'da aynı aralığı garanti eden geçerli bir CHECK varsa taramayı atlar. DEBUG1 mesajı bunu kanıtlar. 17 MB'ta fark 80 ms. 50 GB'lık bir ayda dakikalardır. Üstelik bu süre boyunca partition'da AccessExclusive tutulur.
- **Tuzak (b):** PK için hazırladığım UNIQUE **index** yetmedi. Parent'ın PK'si bir *constraint*. ATTACH, partition'da eşleşen bir PRIMARY KEY ya da UNIQUE **constraint** arar. Bulamayınca bir tane daha kurdu (`building index "events_2027_01_pkey"`). Ders 6'daki gibi: önce `CREATE UNIQUE INDEX CONCURRENTLY`, sonra `ADD CONSTRAINT ... USING INDEX`.
- Hazır index'ler (`created_at`, `customer_id`) parent index'lerine **bağlandı**, yenisi kurulmadı:

```
        partition_index         |    parent_index
--------------------------------+---------------------
 events_2027_01_created_at_idx  | events_created_idx
 events_2027_01_customer_id_idx | events_customer_idx
 events_2027_01_pkey            | events_pkey
```

### 2.2 Lock'lar: ATTACH vs `CREATE TABLE ... PARTITION OF` vs DETACH

```
-- ATTACH (transaction içinde, commit'ten önce pg_locks)
    relname     |           mode
----------------+--------------------------
 events         | ShareUpdateExclusiveLock     ← okuma/yazma ile çakışmaz
 events_2027_01 | AccessExclusiveLock

-- CREATE TABLE events_2027_02 PARTITION OF events ...
 events         | AccessExclusiveLock          ← her şeyle çakışır

-- ALTER TABLE events DETACH PARTITION events_2026_01
 events         | AccessExclusiveLock
 events_2026_01 | AccessExclusiveLock
```

Sonuç: **İleriye partition açan job, `CREATE TABLE ... PARTITION OF` yerine "ayrı tablo + ATTACH" kullanmalı.** Ders 13'ün örnek projesi `PARTITION OF` + `lock_timeout` kullanıyordu. Bu dersin projesi ATTACH'e geçiyor ve testte farkı kanıtlıyor: uzun bir okuma açıkken ATTACH beklemeden geçiyor, `PARTITION OF` `55P03 lock_not_available` alıyor (7.3).

### 2.3 DEFAULT partition ATTACH'i de etkiler

DEFAULT partition varsa ATTACH, yeni aralığa ait bir satır olmadığını doğrulamak için **DEFAULT'u da tarar**. Orada o aralıktan satır varsa reddeder:

```
ALTER TABLE events ATTACH PARTITION events_2027_02 FOR VALUES FROM ('2027-02-01 ...') TO ('2027-03-01 ...');
ERROR:  updated partition constraint for default partition "events_default" would be violated by some row
```

Düzeltme, tek transaction'da: satırları DEFAULT'tan yeni tabloya taşı, sonra bağla (`DELETE ... RETURNING` → `INSERT`). 200.000 satırda taşıma 561 ms, ATTACH 144 ms sürdü. Bu sürede DEFAULT partition kilitli. **En iyi DEFAULT, olmayan ya da hep boş kalan DEFAULT'tur.** DEFAULT'u bir alarm kutusu gibi kullan: satır sayısı > 0 ise alarm ver (8. bölümdeki sağlık sorgusu).

---

## 3. Eski partition: `DETACH ... CONCURRENTLY` (`03-detach-concurrently.sh`)

### 3.1 Lock kuyruğu, canlı

Script üç oturum açıyor: **A** uzun bir okuma (açık transaction, 6 sn), **B** DETACH, **C** sıradan bir uygulama sorgusu (Aralık'ın ilk 10 dakikası, normalde ~1 ms). Ölçüm 3. saniyede `pg_stat_activity` + `pg_blocking_pids()`:

```
=================== ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_01
 pid  |                    query                     |  wtype  | wait_event | blocked_by | sn
------+----------------------------------------------+---------+------------+------------+-----
 9386 | BEGIN; SELECT count(*) FROM ders14.events ...| Timeout | PgSleep    | {}         | 3.0
 9391 | ALTER TABLE ders14.events DETACH PARTITION ..| Lock    | relation   | {9386}     | 2.0
 9396 | SELECT count(*) FROM ders14.events WHERE ... | Lock    | relation   | {9391}     | 1.0   ← C, B'nin arkasında
C (uygulama sorgusu) bitti: 4.04 sn
B (detach) bitti: 5.05 sn

=================== ... DETACH PARTITION ders14.events_2026_01 CONCURRENTLY
C (uygulama sorgusu) bitti: 0.039 sn                                                           ← beklemedi
 9411 | BEGIN; SELECT count(*) FROM ders14.events ...| Timeout | PgSleep    | {}         | 3.0
 9416 | ALTER TABLE ... DETACH PARTITION ...         | Lock    | virtualxid | {9411}     | 2.0
B (detach) bitti: 5.04 sn
```

Nasıl okunur:

- Düz DETACH: C'nin `blocked_by` değeri **A değil B**. C, A ile hiç çakışmıyordu. Ama ACCESS EXCLUSIVE bekleyen B kuyrukta önünde duruyordu. Bütün uygulama sorgusu trafiği böyle yığılır. Connection pool dolar, timeout'lar başlar.
- CONCURRENTLY: B yine A'yı bekliyor, ama `wait_event = virtualxid` ile. Bu "eski snapshot'ların bitmesini bekliyorum" demek, tablo lock'u kuyruğu değil. C 39 ms'de geçti.
- Toplam süre değişmedi (5 sn), çünkü DETACH yine A'nın bitmesini bekliyor. Değişen, beklerken **kimseyi durdurmaması**.

İş bitince ayrılan tabloya PG otomatik olarak sınırı koruyan bir CHECK ekler. Yanlışlıkla ayırdıysan geri bağlamak taramasız olur (32 ms):

```
 events_2026_01_created_at_check | CHECK (((created_at IS NOT NULL) AND (created_at >= '2026-01-01 00:00:00+00'::timestamp with time zone)
                                 |        AND (created_at < '2026-02-01 00:00:00+00'::timestamp with time zone)))
```

### 3.2 Yarıda kalan CONCURRENTLY: "detach pending"

CONCURRENTLY iki transaction'dan oluşur. Birincisi partition'ı "ayrılıyor" diye işaretler ve commit eder. İkincisi eski snapshot'ları bekler ve işi bitirir. İkinci aşamada iptal edersen (burada `statement_timeout=2s`) partition yarı yolda kalır:

```
ERROR:  canceling statement due to statement timeout

       partition       | inhdetachpending
-----------------------+------------------
 ders14.events_2026_01 | t

 ocak_satirlari_gorunuyor_mu
-----------------------------
                           0                     ← 222.300 satır yeni sorgulara görünmez oldu

INSERT INTO ders14.events VALUES (-1, '2026-01-05 00:00+00', ...);
ERROR:  no partition of relation "events" found for row

ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_03 CONCURRENTLY;
ERROR:  partition "events_2026_01" already pending detach in partitioned table "ders14.events"
HINT:  Use ALTER TABLE ... DETACH PARTITION ... FINALIZE to complete the pending detach operation.
```

Çözüm: `ALTER TABLE events DETACH PARTITION events_2026_01 FINALIZE`. **Retention job'unun ilk adımı her zaman "pending var mı, varsa FINALIZE" olmalı.** Pending'i izle: `SELECT ... FROM pg_inherits WHERE inhdetachpending`.

### 3.3 CONCURRENTLY'nin kuralları

- **Transaction bloğu içinde çalışmaz** (`25001 active_sql_transaction`). `@Transactional` metodun içinden, Flyway'in varsayılan transaction'lı migration'ından ya da `psql -c "SET ...; ALTER ..."` gibi çok komutlu bir stringten çağırırsan bu hatayı alırsın. Session ayarı gerekiyorsa `PGOPTIONS="-c statement_timeout=..."` ya da ayrı komutlar kullan.
- **DEFAULT partition varken çalışmaz:** `ERROR: cannot detach partitions concurrently when a default partition exists` (5.5).
- Bir parent'ta aynı anda tek pending detach olabilir.
- Ayrıldıktan sonra tablo hâlâ diskte. Arşivle (`pg_dump -t`, `COPY TO`) ve sonra `DROP TABLE`. Ayrılmış tabloyu artık kimse kullanmadığı için DROP'un AccessExclusive'i kimseyi beklemez.

---

## 4. Dolu partition'lı tabloya index eklemek (`04-index-rollout.sql`)

### 4.1 Kestirmeler

```
CREATE INDEX CONCURRENTLY events_type_created_idx ON events (event_type, created_at);
ERROR:  cannot create index on partitioned table "events" concurrently

BEGIN; CREATE INDEX events_type_created_idx ON events (event_type, created_at);   -- 2.303 ms
   mode    | tablo_sayisi
-----------+--------------
 ShareLock |           15        ← parent + 14 partition: index bitene kadar INSERT/UPDATE/DELETE bekler
ROLLBACK;
```

Burada 2,3 sn sürdü. 2 TB'lık bir tabloda bu süre saatlerle ölçülür ve o süre boyunca hiçbir yazma yapılamaz.

### 4.2 Doğru yol: ON ONLY + CONCURRENTLY + ATTACH

```sql
-- 1) Parent'ta kabuk index: sadece katalog, anında. Geçersiz başlar.
CREATE INDEX events_type_created_idx ON ONLY events (event_type, created_at);
--  events_type_created_idx | indisvalid = f

-- 2) Her partition'da CONCURRENTLY (\gexec ile tek tek; DO bloğu içinde çalışmaz)
CREATE INDEX CONCURRENTLY IF NOT EXISTS events_2026_01_type_created_idx ON ders14.events_2026_01 (event_type, created_at);
...                                                                  -- her biri 190-250 ms

-- 3) Bağla
ALTER INDEX events_type_created_idx ATTACH PARTITION events_2026_01_type_created_idx;
```

Bağlama ilerledikçe:

```
       indexrelid        | indisvalid | bagli
-------------------------+------------+-------
 events_type_created_idx | f          |     6       ← yarısı bağlı: parent hâlâ geçersiz
 events_type_created_idx | t          |    14       ← sonuncusu bağlanınca kendiliğinden geçerli
```

- Toplam süre düz yoldan **daha uzun** (CONCURRENTLY tabloyu iki kez tarar). Ama hiçbir anda yazmalar durmaz.
- Parent index geçersizken bile bağlı partition index'leri planner tarafından **kullanılır**. "Geçersiz" parent için geçerli, partition'lar için değil.
- Yarıda kesilen `CREATE INDEX CONCURRENTLY` geride **INVALID** bir index bırakır. Bu index yazma maliyeti ekler ama okumada kullanılmaz. Rollout sonrası kontrol: `SELECT ... FROM pg_index WHERE NOT indisvalid` boş olmalı. Değilse `DROP INDEX CONCURRENTLY` ile sil, sonra tekrar kur. Örnek projedeki `rolloutIndex` bunu otomatik yapıyor.
- Sonradan açılan partition index'i otomatik alır (`events_2027_03_event_type_created_at_idx`). Bu yüzden rollout sırasında aylık job'un çalışması sorun değil.

---

## 5. pg_partman 5.x (`05-pg-partman.sql`)

Ders 13'te partition açmayı uygulamaya yazdırdık. `pg_partman` aynı işi veritabanında yapan standart eklenti: ileriye partition açar (premake), retention uygular, DEFAULT'u izler, boşlukları doldurur.

### 5.1 Kurulum

```sql
CREATE SCHEMA partman;
CREATE EXTENSION pg_partman SCHEMA partman;          -- 5.0.1

CREATE TABLE page_views (
    id bigint GENERATED ALWAYS AS IDENTITY, viewed_at timestamptz NOT NULL,
    user_id int NOT NULL, url text NOT NULL,
    PRIMARY KEY (id, viewed_at)
) PARTITION BY RANGE (viewed_at);                    -- parent'ı sen açarsın (5.x sadece native partitioning)
CREATE INDEX ON page_views (user_id);

SELECT partman.create_parent(
    p_parent_table    => 'ders14.page_views',
    p_control         => 'viewed_at',
    p_interval        => '1 month',
    p_premake         => 3,                          -- bugünden 3 ay ileri
    p_start_partition => '2026-09-01');
```

```
       relname        |                                  sinir
----------------------+--------------------------------------------------------------------------
 page_views_default   | DEFAULT                                         ← varsayılan olarak açılır!
 page_views_p20260901 | FOR VALUES FROM ('2026-09-01 00:00:00+00') TO ('2026-10-01 00:00:00+00')
 ...
 page_views_p20270301 | FOR VALUES FROM ('2027-03-01 00:00:00+00') TO ('2027-04-01 00:00:00+00')
```

Bir de `template_ders14_page_views` tablosu oluşur. Parent'tan miras alınamayan özellikleri (ör. partition key'siz unique index, tablo ayarları) yeni partition'lara bu tablodan kopyalar.

### 5.2 Retention ve bakım

```sql
UPDATE partman.part_config
SET retention = '2 months', retention_keep_table = false, retention_keep_index = false
WHERE parent_table = 'ders14.page_views';

CALL partman.run_maintenance_proc();       -- her saat: pg_partman_bgw, pg_cron ya da uygulama scheduler'ı
```

Bugün 2026-12-29: Eylül partition'ı (üst sınırı 2026-10-01, yani 2 aydan eski) silindi. Ekim kaldı.

- `run_maintenance_proc()` **procedure**'dür ve her parent'tan sonra commit eder. `run_maintenance()` fonksiyonu ise bütün işi tek transaction'da yapar. İkincisini kullanma.
- `retention_keep_table = true` (varsayılan) tabloyu silmez, sadece ayırır. Prod'da önce böyle başla, arşiv akışın oturunca `false` yap.
- Bakımı çalıştıracak bir şey **şart**: `shared_preload_libraries = 'pg_partman_bgw'` + `pg_partman_bgw.dbname` + `pg_partman_bgw.interval`, ya da `pg_cron` ile `CALL partman.run_maintenance_proc()`. Kimse çağırmazsa premake biter ve Ders 13'teki "1 Ocak 00:00" olayı yaşanır.

### 5.3 pg_partman hangi lock'ları alır? (kaynak koddan)

5.0.1'in SQL'ini okudum: yeni partition'ları `CREATE TABLE` + `ATTACH PARTITION` ile açıyor (2. bölümdeki iyi yol: parent'ta ShareUpdateExclusive). Retention'da ise düz `DETACH PARTITION` kullanıyor, yani parent'ta **AccessExclusive**. Bir fonksiyon içinden çalıştığı için CONCURRENTLY kullanamaz. Bu yüzden retention'ın uzun raporlarla çakışmayacağı bir saatte çalışması ve partman'i çağıran oturumda `lock_timeout` ayarlı olması gerekir.

### 5.4 DEFAULT partition'a sızan veri

```sql
INSERT INTO page_views ... '2027-06-10' ...;          -- henüz partition'ı olmayan bir ay
SELECT * FROM partman.check_default(p_exact_count => true);
       default_table       | count
---------------------------+-------
 ders14.page_views_default |   500                  ← ALARM: 0 olmalı

CALL partman.partition_data_proc('ders14.page_views');   -- satırları uygun partition'a taşır
-- NOTICE:  Total rows moved: 500
```

Taşıma sadece **2027-06**'yı açtı. 2027-04 ve 2027-05 yok: arada bir **boşluk** kaldı. O aylara gelen veri yine DEFAULT'a düşer. `SELECT partman.partition_gap_fill('ders14.page_views')` 2 partition açtı. `check_default()`'u alarma bağla.

### 5.5 DEFAULT partition ve CONCURRENTLY birbirini dışlar

```
ALTER TABLE ders14.page_views DETACH PARTITION ders14.page_views_p20261001 CONCURRENTLY;
ERROR:  cannot detach partitions concurrently when a default partition exists
```

Karar ver: DEFAULT (veri asla reddedilmez ama sessizce birikebilir) mi, CONCURRENTLY retention mı? Zaman serisi tablolarında ben `p_default_table => false` + premake alarmını tercih ederim. Hatalı tarihli satır uygulamada patlasın, ben görürüm.

---

## 6. Mevcut büyük tabloyu partition'a taşımak (`06-legacy-migration.sql`)

`orders`: 3.153.000 satır, 459 MB, 2024'ten beri tek tablo, PK `(id)`. Hedef: aylık partition, kesintisiz.

### 6.1 Seçenekler

| Yol | Kesinti | Disk/WAL | Ne zaman |
|---|---|---|---|
| **A. Eski tablo = ilk partition** (bu bölüm) | Milisaniyeler | Neredeyse sıfır | Neredeyse her zaman ilk tercih |
| B. Yeni partition'lı tablo + batch kopya + trigger/dual write + rename | Kısa (switch anı) | 2x disk, tablo kadar WAL | Eski veriyi de aylık partition'larda istiyorsan |
| C. Logical replication ile yeni tabloya (Ders 24) | Kısa | 2x disk | Aynı anda sürüm yükseltme / sunucu taşıma |
| D. `INSERT INTO new SELECT * FROM old` bakım penceresinde | Saatler | 2x | Küçük tablo, kabul edilebilir kesinti |

### 6.2 Naif ATTACH ne kadar kilitlerdi?

```
BEGIN; ALTER TABLE orders RENAME TO orders_legacy; ... ;
ALTER TABLE orders ATTACH PARTITION orders_legacy FOR VALUES FROM (MINVALUE) TO ('2027-01-01 00:00+00');
 attach_sn = 1.21          -- PK index'i kurdu + 459 MB taradı, hepsi canlı tabloda AccessExclusive altında
ROLLBACK;
```

1,2 sn: veri RAM'de ve tablo küçük. 500 GB'lık bir tabloda bu süre dakikalar, belki saatler olur ve bu sürede `orders`'a kimse dokunamaz.

### 6.3 Doğru yol: işi ShareUpdateExclusive altına it, switch'i milisaniyeye indir

```sql
-- M1) Yazmalar sürerken: partition key'ini içeren unique index                     1.197 ms, yazma bloklamaz
CREATE UNIQUE INDEX CONCURRENTLY orders_id_created_key ON orders (id, created_at);

-- M2) Sınır CHECK'i: NOT VALID anında eklenir, VALIDATE tarar ama SHARE UPDATE EXCLUSIVE ile   184 ms
ALTER TABLE orders ADD CONSTRAINT orders_legacy_bound CHECK (created_at < '2027-01-01 00:00+00') NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT orders_legacy_bound;
--  orders | ShareUpdateExclusiveLock

-- M3) Switch: kısa, lock_timeout'lu tek transaction                                  14,5 ms
BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE orders RENAME TO orders_legacy;
ALTER TABLE orders_legacy DROP CONSTRAINT orders_pkey;                          -- (id) PK'si gider
ALTER TABLE orders_legacy ADD CONSTRAINT orders_legacy_id_created_key
  UNIQUE USING INDEX orders_id_created_key;                                     -- parent PK'sini karşılar
ALTER TABLE orders_legacy ALTER COLUMN id DROP IDENTITY;                        -- sequence parent'a geçecek
CREATE TABLE orders (... PRIMARY KEY (id, created_at)) PARTITION BY RANGE (created_at);
CREATE INDEX orders_p_created_idx  ON orders (created_at);                      -- parent boşken anında
CREATE INDEX orders_p_customer_idx ON orders (customer_id);
SELECT setval(pg_get_serial_sequence('ders14.orders', 'id'), (SELECT max(id) FROM orders_legacy));
ALTER TABLE orders ATTACH PARTITION orders_legacy FOR VALUES FROM (MINVALUE) TO ('2027-01-01 00:00+00');
CREATE TABLE orders_2027_01 PARTITION OF orders FOR VALUES FROM ('2027-01-01 00:00+00') TO ('2027-02-01 00:00+00');
-- ... 2027_02, 2027_03
COMMIT;                                                                         -- gecis_ms = 14.5
ALTER TABLE orders_legacy DROP CONSTRAINT orders_legacy_bound;
```

Sonuç:

```
         legacy_index         |     parent_index      | boyut
------------------------------+-----------------------+-------
 orders_created_idx           | orders_p_created_idx  | 68 MB     ← mevcut index'ler bağlandı, yeniden kurulmadı
 orders_customer_idx          | orders_p_customer_idx | 25 MB
 orders_legacy_id_created_key | orders_pkey           | 95 MB

INSERT INTO orders (created_at, ...) VALUES ('2026-12-29 18:00+00', ...), ('2027-01-02 09:00+00', ...)
RETURNING tableoid::regclass, id;
    tableoid    |   id
----------------+---------
 orders_legacy  | 3153001        ← sequence kaldığı yerden
 orders_2027_01 | 3153002
```

```
-- Ocak 2027 sorgusu: sadece küçük partition
 Aggregate (actual rows=1 loops=1)
   Buffers: shared hit=2
   ->  Bitmap Heap Scan on orders_2027_01 orders (actual rows=1 loops=1)
         ->  Bitmap Index Scan on orders_2027_01_created_at_idx

-- Haziran 2026 sorgusu: legacy'nin eski index'leri aynen çalışıyor
 Bitmap Heap Scan on orders_legacy orders
   ->  BitmapAnd
         ->  Bitmap Index Scan on orders_customer_idx
         ->  Bitmap Index Scan on orders_created_idx
```

Toplam iş: 1,2 sn index + 0,2 sn validate (ikisi de yazmaları durdurmadan) + **14,5 ms** gerçek kilit. 1,2 sn'lik naif yol 500 GB'ta saatler sürerdi. Bu yolun kilitli kısmı tablo boyutundan **bağımsız**.

### 6.4 Bu yolun dikkat isteyen noktaları

- **NOT VALID CHECK yeni satırları hemen denetler.** Sınırı geçen bir satır gelirse insert patlar. Alıştırmada bunu yaşadım: verinin son satırı tam `2027-01-01 00:00` idi ve VALIDATE `check constraint ... is violated by some row` ile reddetti. Aynı anda uygulamanın yazdığı `2027-01-03` tarihli satır da `new row ... violates check constraint` aldı. Kural: sınırı geçişten **sonraya**, uygulamanın o ana kadar yazacağı her şeyi kapsayacak kadar ileriye koy. Switch'i o tarihten önce yap.
- **PK değişiyor:** `(id)` → `(id, created_at)`. `orders(id)`'ye FK veren tablolar varsa önce onları `(order_id, order_created_at)`'e taşıman gerekir (Ders 13, 5). Ya da FK'yı kaldırıp bütünlüğü başka yoldan sağlarsın. Bu genelde işin en uzun kısmıdır. Takvimi ona göre planla.
- **Identity/sequence:** Legacy'nin identity'si silinince sequence'i de silinir. Parent'ın yeni identity'sine `setval` şart. `max(id)` index'ten okunur ve anında gelir. Switch AccessExclusive altında olduğu için araya insert giremez.
- **View, grant, trigger, publication:** `RENAME` sonrası view'lar ve trigger'lar **legacy'yi** göstermeye devam eder (OID'ye bağlıdırlar). View'ları yeniden oluştur, grant'leri parent'a ver. Tablo bir logical replication publication'ındaysa ya da Debezium onu izliyorsa yeni parent'ı ekle (`publish_via_partition_root`, Ders 24–25).
- **Legacy partition'ın geleceği:** Bölmeye çalışma (bölmek = yeniden yazmak). Retention'ı aşınca tek bir DETACH CONCURRENTLY + DROP ile gider. Arada eski kısmını batch DELETE ile inceltebilirsin (alıştırma D).
- Hibernate tarafında entity'nin `@Id`'si artık `(id, createdAt)` (Ders 13, 7.3). Sadece `id` ile `findById` çağırmak bütün partition'lara gider.

---

## 7. Spring Boot tarafı (`examples/14-partitioning-operasyon`)

### 7.1 Neden düz JDBC ve neden `@Transactional` değil?

DETACH CONCURRENTLY ve CREATE INDEX CONCURRENTLY **transaction bloğu içinde çalışamaz**. Spring'de en kolay yapılan hata, bakım servisine `@Transactional` koymak ya da onu `@Transactional` bir metodun içinden çağırmaktır. Bağlantı `autoCommit=false` olur ve komut `25001` ile patlar (testte kanıtlı). Bu yüzden `PartitionOps` düz JDBC kullanıyor: hangi adımın kendi transaction'ında, hangisinin autocommit çalıştığı kodda açıkça görünüyor.

```java
public DetachResult detachConcurrently(String parent, String partition, Duration maxWait) throws SQLException {
    try (Connection c = dataSource.getConnection()) {
        if (!c.getAutoCommit()) {
            throw new IllegalStateException("DETACH CONCURRENTLY autocommit bağlantı ister (@Transactional içinde çağırma)");
        }
        // ... pending ise önce FINALIZE
        try (Statement st = c.createStatement()) {
            st.execute("SET lock_timeout = '" + lockTimeout.toMillis() + "ms'");
            st.execute("SET statement_timeout = '" + maxWait.toMillis() + "ms'");
            st.execute("ALTER TABLE %s.%s DETACH PARTITION %s.%s CONCURRENTLY".formatted(schema, p, schema, part));
            return DetachResult.DETACHED;
        } catch (SQLException e) {
            if (isDetachPending(c, part)) return DetachResult.PENDING;   // 2. aşama iptal: sonra FINALIZE
            throw e;                                                     // hiçbir şey değişmedi
        } finally {
            resetSession(c);   // RESET lock_timeout / statement_timeout: bağlantı havuza temiz dönsün
        }
    }
}
```

> ⚠️ **Session ayarı sızıntısı:** Autocommit bağlantıda `SET` (LOCAL değil) bütün oturuma uygulanır. HikariCP bağlantıyı sıfırlamadan bir sonraki isteğe verir. `RESET` etmezsen rastgele bir HTTP isteği 5 dakikalık `statement_timeout` ile çalışır. Transaction içindeysen `SET LOCAL` kullan (`createMonthViaAttach` öyle yapıyor).

### 7.2 Job: sıra önemli

```java
@Scheduled(cron = "${ders14.partitions.maintenance-cron:0 20 * * * *}", zone = "UTC")
public void run() {
    ops.finalizePendingDetaches(parent, detachTimeout);       // 1) önceki turdan yarım kalan
    for (i = 0..monthsAhead) ops.createMonthViaAttach(parent, now.plusMonths(i));   // 2) ileriye, ATTACH ile
    ops.dropMonthsBefore(parent, now.minusMonths(retentionMonths), detachTimeout);  // 3) CONCURRENTLY + DROP
    if (ops.monthsCovered(parent, now) < 2) log.error("ALARM ...");                 // 4) metrik
}
```

- Her adım kendi try/catch'inde: lock alamayan adım diğerlerini engellemez. Saatte bir çalıştığı ve 3 ay ileri hazırlık yaptığı için tek bir başarısız tur sorun değil.
- Ay açma `pg_advisory_xact_lock` + "var mı" kontrolüyle idempotent. Birden fazla pod aynı anda çalışabilir.
- Retention DROP'tan önce arşivlemeli. Örnekte sadece yorum olarak var. Gerçekte S3'e `COPY` ya da `pg_dump -t` kullanılır.

### 7.3 Index rollout'u kod/Flyway ile yapmak

`ops.rolloutIndex("events", "type_created", "event_type, created_at", false)`:

1. `CREATE INDEX IF NOT EXISTS events_type_created_idx ON ONLY events (...)`
2. Her partition için: bağlıysa atla. INVALID artığı varsa `DROP INDEX CONCURRENTLY`. `CREATE INDEX CONCURRENTLY IF NOT EXISTS`, sonra `ALTER INDEX ... ATTACH PARTITION`.
3. Bir partition'da hata olursa (ör. UNIQUE ihlali) geride kalan INVALID index'i hemen temizler, devam eder, `RolloutResult.failed()`'a yazar. Parent geçersiz kalır. Veri düzeltilince aynı çağrı kaldığı yerden tamamlar (testte kanıtlı).

Flyway ile yapacaksan: her `CREATE INDEX CONCURRENTLY` ve `ALTER INDEX ... ATTACH PARTITION` için migration'ın yanına `V7__x.sql.conf` (içinde `executeInTransaction=false`) koy (Ders 3, 6). Partition listesi zamanla değiştiği için Flyway'de sabit liste yazmak kırılgandır. Ben bunu bir `JavaMigration` ya da ops job'u olarak yazmayı tercih ederim.

### 7.4 Testler

| Test | Kanıtladığı |
|---|---|
| `AttachTest` (4) | Uzun okuma açıkken `createMonthViaAttach` beklemeden geçiyor ve yeni partition 3 index'i otomatik alıyor. Aynı durumda `CREATE TABLE ... PARTITION OF` `55P03`. İdempotent, satır yeni partition'a gidiyor. `monthsCovered` 2027-02 boşluğunu görüyor |
| `DetachTest` (5) | Düz DETACH'in arkasında 1 ms'lik sorgu `57014` (1 sn timeout) alıyor. CONCURRENTLY'de aynı sorgu < 500 ms ve detach reader'ı bekliyor. Zaman aşımında `PENDING`: satırlar görünmez, insert `23514`, ikinci DETACH "already pending detach", `finalizePendingDetaches` toparlıyor. Transaction içinde `25001`. `dropMonthsBefore(2026-04)` sadece 3 ayı siliyor |
| `IndexRolloutTest` (4) | Düz `CREATE INDEX` 13 tabloda `ShareLock`. Rollout geçerli index üretiyor, ikinci çağrı yeni index kurmuyor ve plan yeni index'i kullanıyor. Mayıs'ta duplicate: parent INVALID, 11 bağlı, `invalidIndexCount = 1`. Düzeltince 12/12 ve geçerli. Rollout sonrası açılan ay index'i otomatik alıyor |
| `ApplicationStartupTest` (1) | Spring Boot + Flyway: açılışta (saat 2026-12-29) 2026-12 … 2027-03 ATTACH ile açılıyor |

> ⚠️ **Dürüst not:** `mvn -q verify` **çalıştırılamadı**. Ortamımda Maven Central'a erişim engelli (403) ve Docker daemon'u yok (Testcontainers çalışamaz).
>
> Yaptığım: Spring'siz üç test sınıfını (13 test) projedeki dosyalarla, Ubuntu paketlerindeki **JUnit Jupiter 5.10 + AssertJ 3.14 + pgjdbc 42.7.2** ile derledim. `DERS_PG_URL` ile PostgreSQL 16.16'ya karşı JUnit console launcher'la **üç kez koştum, üçünde de 13/13 geçti** (~8 sn). Testcontainers sınıfı yerine derleme için boş bir stub kullandım, çalışma anında hiç örneklenmedi. İlk koşuda 2 test **testin kendi hatası** yüzünden kırıldı. Biri `'2027-01-01'` literal'inin sunucunun İstanbul saat dilimiyle yorumlanmasıydı (Ders 13 alıştırma C'nin aynısı, kendi testimde!). Diğeri planner'ın yeni index yerine `created_at` index'ini seçmesiydi. İkisini de düzelttim. Ana sınıflar Spring annotation stub'larıyla Java 21'de derlendi. `ApplicationStartupTest` (Spring context + Flyway) **hiç koşmadı**. Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 8. Sık yapılan hatalar ve anti-patternler

1. **Retention'ı düz `DETACH` ile, lock_timeout'suz çalıştırmak.** En uzun sorgu kadar tüm tabloyu durdurur (3.1). CONCURRENTLY kullan. Kullanamıyorsan (DEFAULT var, partman) `lock_timeout` + raporların çalışmadığı bir saat seç.
2. **CONCURRENTLY'yi `@Transactional` içinden ya da Flyway'in transaction'lı migration'ından çağırmak.** `25001`.
3. **Pending detach'i izlememek.** Bir ayın verisi sessizce sorgulardan kaybolur. Job'un ilk adımı FINALIZE olmalı. `inhdetachpending` alarmı kur.
4. **Dolu tabloda parent'a düz `CREATE INDEX`.** Bütün partition'larda yazmalar durur. ON ONLY + CONCURRENTLY + ATTACH.
5. **Rollout sonrası INVALID index bırakmak.** Yazma maliyeti var, okumada faydası yok. `indisvalid = false` alarmı.
6. **İleriye `CREATE TABLE ... PARTITION OF` ile partition açmak.** Parent'ta AccessExclusive. "Ayrı tablo + ATTACH" ShareUpdateExclusive ile aynı işi görür.
7. **Büyük veriyle ATTACH ederken CHECK hazırlamamak.** Doğrulama taraması, AccessExclusive altında. PK için UNIQUE index yetmez, constraint gerekir (2.1-b).
8. **DEFAULT partition'ı çöp kutusu olarak kullanmak.** Satırlar birikir, o aralığın partition'ı açılamaz, ATTACH DEFAULT'u tarar, CONCURRENTLY çalışmaz.
9. **pg_partman kurup bakımı çalıştırmamak.** bgw/pg_cron yoksa premake biter. `run_maintenance()` yerine `run_maintenance_proc()` kullan.
10. **Büyük tabloyu `INSERT ... SELECT` ile taşımak.** Eski tabloyu ilk partition olarak bağla (6.3).
11. **NOT VALID CHECK'in sınırını "bugüne" koymak.** Yeni satırlar hemen denetlenir, uygulamanın insert'leri patlar (6.4).
12. **`SET` ile değiştirilen session ayarını havuza geri vermek.** `RESET` ya da `SET LOCAL` kullan.

---

## 9. Prod kontrol listesi

- [ ] İleriye partition açan job **ATTACH** kullanıyor, en az 2–3 ay önden gidiyor. `monthsCovered < 2` alarmı var.
- [ ] Retention: önce FINALIZE kontrolü, sonra `DETACH ... CONCURRENTLY` (autocommit bağlantı, `statement_timeout` sınırlı), sonra arşiv, en son `DROP`.
- [ ] Alarm: `pg_inherits.inhdetachpending = true` olan satır sayısı > 0.
- [ ] Alarm: `pg_index.indisvalid = false` olan index sayısı > 0.
- [ ] Alarm: DEFAULT partition satır sayısı > 0 (ya da hiç DEFAULT yok). pg_partman kullanıyorsan `partman.check_default()`.
- [ ] Yeni index'ler partition'lı tabloya her zaman ON ONLY + CONCURRENTLY + ATTACH ile ekleniyor. Flyway'de `executeInTransaction=false`.
- [ ] Parent'ta AccessExclusive alan her DDL `lock_timeout` (1–3 sn) ile ve tekrar denenecek şekilde çalışıyor.
- [ ] pg_partman: bakım bgw ya da pg_cron ile saatte bir çalışıyor. DEFAULT kararı bilinçli verildi (CONCURRENTLY ile çakışır). Retention önce `keep_table = true` ile başladı.
- [ ] Büyük tablo geçişi: unique index CONCURRENTLY → CHECK NOT VALID (sınır geleceğe) → VALIDATE → kısa switch transaction'ı. FK, view, grant, trigger, publication/Debezium listesi önceden çıkarıldı. Önce staging'de prod boyutunda prova yapıldı.
- [ ] Bakım bağlantıları `ApplicationName` ile işaretli (`pg_stat_activity`'de görünsün), session ayarları RESET ediliyor.

---

## 10. Mini quiz

1. Retention job'u gece 03:00'te `ALTER TABLE events DETACH PARTITION events_2025_12` çalıştırıyor. Lock alınamazsa diye `lock_timeout = '2s'` ekledin. Bu, uygulama sorgularının birikmesini tamamen önler mi? Ne kadar birikme olabilir? Neden CONCURRENTLY daha iyi?
2. Deploy sırasında pod öldürüldü. O an pod `DETACH ... CONCURRENTLY` çalıştırıyordu. Ertesi sabah "Kasım ayının raporları boş geliyor" diye ticket açılıyor. Ne olmuş olabilir? Nasıl teşhis eder, nasıl düzeltirsin?
3. 14 partition'lı tabloya `(tenant_id, created_at)` index'i eklemen gerekiyor. Adımları yaz. Ortada bir partition'da `CREATE INDEX CONCURRENTLY` hata verirse sistem hangi durumda kalır?
4. pg_partman kullanan bir tabloda retention'ı CONCURRENTLY ile yapmak istiyorsun. Ne engel olur? İki seçeneği karşılaştır.
5. 800 GB'lık `payments` tablosunu (PK `id`, `created_at NOT NULL`, iki tablo `payment_id` ile FK veriyor) aylık partition'a geçirmek için 6.3'teki yolu uygulayacaksın. Switch'ten **önce** çözmen gereken iki şey ne?

## Alıştırma

`07-alistirma.sql` partition'sız, 2 yıllık bir `audit_log` kurar (1.051.199 satır). Görevler:

- **A)** Tabloyu kesintisiz olarak aylık partition'a geçir: eski tablo legacy partition olsun (`MINVALUE .. 2027-01-01`), geçiş < 50 ms sürsün, ATTACH tarama yapmasın (DEBUG1 ile kanıtla), 2027'nin ilk 3 ayını aç, sequence kaldığı yerden devam etsin.
- **B)** `(actor_id, created_at)` index'ini legacy partition'a yazmaları durdurmadan ekle.
- **C)** Tek bir "partition sağlık" sorgusu yaz: şemadaki her partition'lı tablo için pending detach, INVALID index, DEFAULT satır sayısı, en son partition'ın üst sınırı.
- **D)** (düşün) 6 aylık retention isteniyor ama legacy partition 2 yılı tek parça tutuyor. Ne yaparsın?

---

<details>
<summary>📌 Quiz cevapları</summary>

1. **Tamamen önlemez.** DETACH lock'u beklediği 2 saniye boyunca kuyruğun başındadır ve arkasına gelen her sorgu en fazla 2 sn bekler. Sonra DETACH iptal olur ve kuyruk çözülür. Saniyede 2.000 sorgu alan bir sistemde bu, 4.000 sorgunun 2 sn gecikmesi demek. Pool dolabilir, p99 sıçrar. Job tekrar denedikçe olay tekrarlanır. CONCURRENTLY parent'ta ShareUpdateExclusive alır (okuma/yazma ile çakışmaz) ve eski snapshot'ları `virtualxid` beklemesiyle bekler. Bekleme süresince kimseyi durdurmaz (3.1: C sorgusu 4,04 sn yerine 0,039 sn).

2. Büyük ihtimalle CONCURRENTLY'nin 2. aşaması yarıda kaldı ve partition **detach pending** durumunda. Yeni sorgular o partition'ı görmez, rapor boş gelir. O aya insert'ler `no partition` hatası alır. Teşhis: `SELECT inhrelid::regclass FROM pg_inherits WHERE inhdetachpending;`. Düzeltme: amaç gerçekten Kasım'ı atmaksa `ALTER TABLE ... DETACH PARTITION ... FINALIZE`. Yanlışlıkla atıldıysa önce FINALIZE, sonra `ATTACH PARTITION`. Ayrılan tablonun otomatik CHECK'i sayesinde ATTACH taramasız olur. Önlem: job'un ilk adımı FINALIZE, `inhdetachpending` alarmı, bakım işini deploy'la öldürülmeyen bir yerde çalıştırmak (ya da graceful shutdown).

3. (1) `CREATE INDEX t_idx ON ONLY parent (tenant_id, created_at);` (anında, geçersiz). (2) Her partition için `CREATE INDEX CONCURRENTLY p_x_idx ON p_x (...)`. (3) Her biri için `ALTER INDEX t_idx ATTACH PARTITION p_x_idx`. Sonuncusu bağlanınca parent index geçerli olur. (4) `indisvalid = false` kontrolü. Ortada hata olursa: o partition'da **INVALID** bir index kalır (yazma maliyeti var, okumada kullanılmaz). Parent index geçersiz kalır. Diğer partition'ların bağlı index'leri çalışır ve kullanılır. Düzeltme: INVALID'i `DROP INDEX CONCURRENTLY` ile sil, sebebi gider (UNIQUE ihlali, deadlock, iptal), aynı partition için tekrar kur ve bağla.

4. pg_partman varsayılan olarak **DEFAULT partition** açar ve DEFAULT varken `DETACH CONCURRENTLY` çalışmaz (5.5). Ayrıca partman retention'ı bir fonksiyon içinden düz DETACH ile yapar (transaction içinde CONCURRENTLY olamaz). Seçenek A: partman'i sadece ileriye partition açmak için kullan (`p_default_table => false`, `retention = NULL`). Retention'ı kendi job'unla CONCURRENTLY yap. Bedel: DEFAULT olmadığı için hatalı tarihli satır insert hatası alır (bence iyi, çünkü sessiz değil), premake alarmı şart. Seçenek B: partman retention'ını olduğu gibi kullan, düz DETACH'in AccessExclusive'ini `lock_timeout` ile ve düşük trafik saatinde kabul et. DEFAULT'u `check_default()` ile izle.

5. (a) **FK'lar:** Parent'ın PK'si `(id, created_at)` olacak. `payment_id` ile `payments(id)`'ye giden FK'lar artık bir unique constraint'e dayanamaz. Referans veren iki tabloya `payment_created_at` eklenip backfill edilmeli ve FK `(payment_id, payment_created_at)`'e taşınmalı. Ya da FK kaldırılıp bütünlük başka yoldan sağlanmalı. Bu, switch'ten haftalar önce başlayan ayrı bir migration'dır. (b) **CHECK sınırı ve doğrulama:** `CHECK (created_at < 'X') NOT VALID` için X, switch tarihinden sonra seçilmeli (NOT VALID yeni satırları hemen denetler). 800 GB'ta `VALIDATE` saatler sürer. ShareUpdateExclusive autovacuum ve diğer DDL'lerle çakışır ama yazmaları bloklamaz. Bunun yanında unique `(id, created_at)` index'i CONCURRENTLY ile kurulmalı (disk: index boyutu kadar ek alan, tablonun tamamı kadar okuma). Ayrıca: view, trigger, grant, publication/Debezium konfigürasyonu, `max(id)` + identity devri.

</details>

<details>
<summary>🛠️ Alıştırma çözümü</summary>

Tam çözüm: `08-alistirma-cozum.sql`.

**A) Geçiş**

```sql
CREATE UNIQUE INDEX CONCURRENTLY audit_log_id_created_key ON audit_log (id, created_at);
ALTER TABLE audit_log ADD CONSTRAINT audit_log_legacy_bound CHECK (created_at < '2027-01-01 00:00+00') NOT VALID;
ALTER TABLE audit_log VALIDATE CONSTRAINT audit_log_legacy_bound;
BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE audit_log RENAME TO audit_log_legacy;
ALTER TABLE audit_log_legacy DROP CONSTRAINT audit_log_pkey;
ALTER TABLE audit_log_legacy ADD CONSTRAINT audit_log_legacy_id_created_key UNIQUE USING INDEX audit_log_id_created_key;
ALTER TABLE audit_log_legacy ALTER COLUMN id DROP IDENTITY;
CREATE TABLE audit_log (... PRIMARY KEY (id, created_at)) PARTITION BY RANGE (created_at);
CREATE INDEX audit_log_p_created_idx ON audit_log (created_at);
SELECT setval(pg_get_serial_sequence('ders14.audit_log', 'id'), (SELECT max(id) FROM audit_log_legacy));
ALTER TABLE audit_log ATTACH PARTITION audit_log_legacy FOR VALUES FROM (MINVALUE) TO ('2027-01-01 00:00+00');
-- DEBUG:  partition constraint for table "audit_log_legacy" is implied by existing constraints
CREATE TABLE audit_log_2027_01 PARTITION OF audit_log ...;   -- 02, 03
COMMIT;                                                      -- gecis_ms = 9.9
```

```
     tableoid      |   id
-------------------+---------
 audit_log_2027_01 | 1051200      ← sequence devam ediyor
```

İlk denememde veri `2027-01-01 00:00`'da bitiyordu (son satır tam sınırda). `VALIDATE` `check constraint "audit_log_legacy_bound" ... is violated by some row` ile reddetti. Geçiş transaction'ındaki ATTACH de `partition constraint ... is violated` verip her şeyi geri aldı. **Hiçbir şey bozulmadı**, adımlar tam da bunun için ayrı. Ama NOT VALID CHECK yerinde kaldığı için `2027-01-03` tarihli yeni bir insert `new row ... violates check constraint` aldı. Prod'da bu, uygulamanın yazamaması demek: sınırı geçiş tarihinden **ileriye** koy, başarısız bir denemeden sonra CHECK'i kaldırmayı unutma.

**B) Index** — ON ONLY + 4 partition'da CONCURRENTLY + ATTACH (en uzunu legacy: 565 ms) → `indisvalid = t`.

**C) Sağlık sorgusu** (çıktı, bu dersin bütün tabloları):

```
   tablo    | partition_sayisi | pending_detach | invalid_index | default_satir_tahmini |     son_ust_sinir
------------+------------------+----------------+---------------+-----------------------+------------------------
 audit_log  |                4 |              0 |             0 |                       | 2027-04-01 00:00:00+00
 events     |               15 |              0 |             0 |                       | 2027-04-01 00:00:00+00
 orders     |                4 |              0 |             0 |                       | 2027-04-01 00:00:00+00
 page_views |               10 |              0 |             0 |                     0 | 2027-07-01 00:00:00+00
```

Alarm kuralları: `pending_detach > 0`, `invalid_index > 0`, `default_satir_tahmini > 0` (kesin sayı için `count(*)` ya da `partman.check_default()`), `son_ust_sinir < now() + interval '2 months'`. `reltuples` bir tahmindir (ANALYZE/VACUUM'da güncellenir), `-1` ise hiç analiz edilmemiştir.

**D) Retention** — Legacy'yi bölme. Yeni veri aylık partition'lara akıyor. 2027-07'de legacy'nin tamamı 6 aydan eski olur ve tek bir `DETACH CONCURRENTLY` + `DROP` ile gider. O güne kadar eski ayları küçük batch'lerle silebilirsin:

```sql
DELETE FROM audit_log_legacy
WHERE ctid IN (SELECT ctid FROM audit_log_legacy WHERE created_at < '2025-02-01 00:00+00' LIMIT 5000);
-- DELETE 5000   (batch'ler arasında bekle, replica lag'i ve autovacuum'u izle; Ders 17)
```

Hukuki zorunluluk yüzünden bekleyemiyorsan: tutulacak dönemi (son 6 ay) batch'lerle yeni aylık partition'lara kopyala, legacy'yi ayır ve sil. Bu, 6.1'deki B yoludur. Daha fazla WAL ve iş demek.

</details>
