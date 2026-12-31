# Ders 16 — Locking: tablo ve satır kilitleri, lock kuyruğu, deadlock, `SKIP LOCKED`, timeout'lar

> ⏱️ Süre: ~30 dk (20 dk okuma + 10 dk demo)  
> 🎯 Hedef: Bir ifadenin hangi kilidi aldığını, kilidin **nerede durduğunu** (pg_locks mu, tuple header mı) ve kimin kimi beklettiğini **iki sorguda** bulabilmek. "1 ms süren" bir `ALTER TABLE`'ın neden prod'u durdurduğunu anlamak. Deadlock'u okuyup kalıcı olarak önlemek. `SKIP LOCKED` ile doğru bir iş kuyruğu kurmak. Her bağlantıya emniyet kemeri (`lock_timeout`, `idle_in_transaction_session_timeout`) takmak.

Ders 15'te izolasyonu gördük: **ne göreceğine** snapshot karar veriyor. Bu ders öteki yarı: **ne zaman bekleyeceğine** kilitler karar veriyor. MVCC sayesinde okuyan yazanı, yazan okuyanı beklemez. Ama yazan yazanı bekler, DDL de herkesi bekler (ve herkes DDL'i bekler).

**Prod'da ne patlar?**

- Gece deploy'unda Flyway `ALTER TABLE orders ADD COLUMN note text` çalıştırıyor. Bu ALTER normalde 1 ms sürer. Ama 40 dakikadır açık bir rapor transaction'ı tabloyu okuyor. ALTER bekliyor, **arkasındaki bütün SELECT/INSERT'ler de ALTER'ı bekliyor**. Hikari havuzu 30 sn'de doluyor, health check düşüyor, pod'lar restart ediliyor (3. bölüm, gerçek ölçüm).
- Transfer endpoint'i `from` hesabını önce, `to` hesabını sonra güncelliyor. Kampanya günü ters yönde eşzamanlı transferler deadlock üretiyor. Her deadlock tespiti `deadlock_timeout` (1 sn) bekliyor. 8 istemcide throughput **1.520 tps'ten 105 tps'e** düşüyor (5. bölüm).
- İş kuyruğu `SELECT ... FOR UPDATE LIMIT 1` ile iş çekiyor. 8 worker var ama aynı anda **tek bir worker** çalışabiliyor: 92 tps. `SKIP LOCKED` ile 732 tps (6. bölüm).
- Müşteri tablosunda e-posta değiştiren admin ekranı, sipariş alan endpoint'le kilitleşiyor. Sebep: FK'nin parent satıra koyduğu görünmez `FOR KEY SHARE` kilidi (4. bölüm).
- Biri IDE'de `BEGIN; UPDATE ...` yazıp öğle yemeğine gidiyor. Satır kilitli, VACUUM o satırları temizleyemiyor, API isteği sonsuza kadar bekliyor. `idle_in_transaction_session_timeout` olsaydı 60 sn'de biterdi.

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/16-locking-deadlock-skip-locked
psql -h localhost -U postgres -d dersler -f 01-setup.sql            # ~2 sn
psql -h localhost -U postgres -d dersler -f 02-lock-modlari.sql     # pg_locks, pgrowlocks, bekleme
psql -h localhost -U postgres -d dersler -f 03-lock-kuyrugu.sql     # ALTER TABLE kuyruğu (~5 sn)
psql -h localhost -U postgres -d dersler -f 04-fk-kilitleri.sql     # FK ve FOR KEY SHARE
psql -h localhost -U postgres -d dersler -f 05-deadlock.sql         # deadlock üret, oku, önle
PSQL_CONN="-h localhost -U postgres" ./06-pgbench-deadlock.sh       # 2 × 15 sn
psql -h localhost -U postgres -d dersler -f 07-skip-locked.sql      # kuyruk, NOWAIT, partial index
PSQL_CONN="-h localhost -U postgres" ./08-pgbench-kuyruk.sh         # 2 × 10 sn
psql -h localhost -U postgres -d dersler -f 09-timeout-advisory.sql # timeout'lar, advisory lock
# alıştırma: 10-alistirma.sql, çözüm: 11-alistirma-cozum.sql
```

| Tablo | Satır | Not |
|---|---|---|
| `ders16.accounts` | 100.000 (8 MB) | Transfer / deadlock |
| `ders16.customers` | 50.000 (8 MB) | Parent, `email UNIQUE` |
| `ders16.orders` | 500.000 (44 MB) | Child, `customer_id REFERENCES customers` |
| `ders16.jobs` | 200.000 (23 MB) | Kuyruk: 180.000 `done`, 20.000 `pending` |

Ders 15'teki gibi ikinci, üçüncü, dördüncü oturumları `dblink` ile açıyorum (`dblink_send_query` = arka planda çalışan, bekleyebilen oturum). Her bağlantıya `application_name` verdim ki `pg_stat_activity`'de kim kim belli olsun. Satır kilitlerini görmek için `pgrowlocks` contrib eklentisi kullanılıyor.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `wal_level=logical`, `log_lock_waits=on`, `max_parallel_workers_per_gather=0`) gerçekten çalıştırılarak alındı, okunurluk için kısaltıldı. Docker daemon'u ortamda çalışmadığı için repodaki `postgres:17` compose'u yerine `initdb` + `pg_ctl` ile kurduğum PG 16'yı kullandım. Bu dersteki kilit davranışlarının hepsi PG 17'de aynı. PG 17'ye özgü `transaction_timeout` sadece anlatılıyor, demo edilmedi. tps değerleri makineye göre değişir; oranlar ve hata kodları değişmez.

---

## 1. Zihin modeli: iki ayrı kilit dünyası

### 1.1 Tablo (relation) kilitleri: 8 mod, hepsi `pg_locks`'ta

Her ifade dokunduğu tabloya **ve index'lerine** bir tablo kilidi alır. Transaction bitene kadar bırakmaz.

| Mod | Kim alır | Neyle çakışır (özet) |
|---|---|---|
| `ACCESS SHARE` | `SELECT` | Sadece `ACCESS EXCLUSIVE` |
| `ROW SHARE` | `SELECT ... FOR UPDATE/SHARE` | `EXCLUSIVE`, `ACCESS EXCLUSIVE` |
| `ROW EXCLUSIVE` | `INSERT`, `UPDATE`, `DELETE`, `MERGE` | `SHARE` ve üstü |
| `SHARE UPDATE EXCLUSIVE` | `VACUUM`, `ANALYZE`, `CREATE INDEX CONCURRENTLY`, bazı `ALTER TABLE` (ör. `VALIDATE CONSTRAINT`, `SET STATISTICS`) | Kendisi ve üstü (iki VACUUM aynı tabloda çalışmaz) |
| `SHARE` | `CREATE INDEX` (CONCURRENTLY olmadan) | `ROW EXCLUSIVE`: **yazmaları durdurur** |
| `SHARE ROW EXCLUSIVE` | `CREATE TRIGGER`, `ADD FOREIGN KEY` (iki taraf) | Yazmalar |
| `EXCLUSIVE` | `REFRESH MATERIALIZED VIEW CONCURRENTLY` | Okumalar hariç her şey |
| `ACCESS EXCLUSIVE` | Çoğu `ALTER TABLE`, `DROP`, `TRUNCATE`, `VACUUM FULL`, `CLUSTER`, `LOCK TABLE` | **Her şey, SELECT dahil** |

Ezberlemen gereken üç satır: **SELECT sadece ACCESS EXCLUSIVE ile çakışır**, **normal `CREATE INDEX` yazmaları durdurur**, **`ALTER TABLE` çoğu zaman ACCESS EXCLUSIVE'dir** (ne kadar hızlı olursa olsun).

`02-lock-modlari.sql`, 1.1: bir `SELECT` ve bir `UPDATE` sonrası kendi kilitlerim:

```
   locktype    |     nesne     |       mode       | granted
---------------+---------------+------------------+---------
 relation      | accounts      | AccessShareLock  | t        <- SELECT
 relation      | accounts      | RowExclusiveLock | t        <- UPDATE
 relation      | accounts_pkey | AccessShareLock  | t        <- index'ler de kilitlenir
 relation      | accounts_pkey | RowExclusiveLock | t
 relation      | pg_locks      | AccessShareLock  | t        <- bu sorgunun kendisi
 transactionid | ∅             | ExclusiveLock    | t        <- ilk yazmada xid alındı, kendi xid'ime exclusive kilit
```

Dikkat: **`id = 1` satırının kilidi burada yok.**

### 1.2 Satır kilitleri: tuple header'da, `pg_locks`'ta değil

PostgreSQL milyonlarca satır kilidini RAM'de tutmaz. Kilitleyen transaction'ın xid'ini satırın **`xmax`** alanına ve infomask bit'lerine yazar (Ders 1'deki tuple header). Yani satır kilidi diske yazılan bir şey. Bu yüzden lock escalation yok: 10 milyon satırı `FOR UPDATE` ile kilitlemek, 10 milyon xmax yazmak (ve WAL üretmek) demek ama shared memory'yi tüketmez.

Dört satır kilidi modu (`02-lock-modlari.sql`, 1.2: B kilitliyor, A `pgrowlocks` ile bakıyor):

```
 locked_row | multi |         modes
------------+-------+-----------------------
 (0,10)     | f     | {"For Key Share"}       <- SELECT ... FOR KEY SHARE  (FK kontrolü bunu alır)
 (0,11)     | f     | {"For Share"}           <- SELECT ... FOR SHARE
 (0,12)     | f     | {"For No Key Update"}   <- SELECT ... FOR NO KEY UPDATE
 (0,13)     | f     | {"For Update"}          <- SELECT ... FOR UPDATE
 (0,14)     | f     | {"No Key Update"}       <- UPDATE, key olmayan kolon
 (0,15)     | f     | {Update}                <- UPDATE, PK/unique kolon değişti
 (0,16)     | f     | {Update}                <- DELETE
```

Çakışma matrisi (✗ = bekler):

| İstenen ↓ / Tutulan → | FOR KEY SHARE | FOR SHARE | FOR NO KEY UPDATE | FOR UPDATE |
|---|---|---|---|---|
| FOR KEY SHARE | | | | ✗ |
| FOR SHARE | | | ✗ | ✗ |
| FOR NO KEY UPDATE | | ✗ | ✗ | ✗ |
| FOR UPDATE | ✗ | ✗ | ✗ | ✗ |

Ezber: **normal bir `UPDATE` = `FOR NO KEY UPDATE`**. `FOR UPDATE` sadece key (PK ya da unique index kolonu) gerçekten değişiyorsa veya `DELETE`'te alınır. Birden fazla transaction aynı satırı paylaşımlı kilitlerse (`multi = t`), xmax'a tek xid sığmadığı için **MultiXact** oluşur. Sıcak bir parent satırına saniyede binlerce FK insert'i MultiXact SLRU'sunu zorlayabilir (Ders 17'de wraparound tarafını göreceğiz).

> ⚠️ `pgrowlocks` tabloyu **baştan sona okur**. 500 GB'lık tabloda çalıştırma. Prod'da satır kilidi beklemesini `pg_locks` + `pg_stat_activity` ile bulursun (sıradaki bölüm).

### 1.3 Satır kilidini bekleyen ne bekler? Transaction'ın kendisini

`02-lock-modlari.sql`, 1.3: B `id=1`'i güncelledi, commit etmedi. C de `id=1`'i güncellemeye çalışıyor:

```
  pid  |   app    |        state        | wait_event_type |  wait_event   | bekledigi
-------+----------+---------------------+-----------------+---------------+-----------
 11423 | oturum_b | idle in transaction | Client          | ClientRead    | {}
 11424 | oturum_c | active              | Lock            | transactionid | {11423}

   app    |   locktype    |  nesne   | page | tuple | xid |     mode      | granted
----------+---------------+----------+------+-------+-----+---------------+---------
 oturum_b | transactionid | ∅        |    ∅ |     ∅ | 761 | ExclusiveLock | t
 oturum_c | transactionid | ∅        |    ∅ |     ∅ | 761 | ShareLock     | f   <- B'nin xid'ini bekliyor
 oturum_c | transactionid | ∅        |    ∅ |     ∅ | 762 | ExclusiveLock | t
 oturum_c | tuple         | accounts |    0 |     1 |   ∅ | ExclusiveLock | t   <- sıradaki ilk bekleyen benim
```

Okuma şekli:

1. C, satırın xmax'ında 761'i gördü. 761 hâlâ çalışıyor. C, **761 numaralı transaction'ın bitmesini** bekliyor (`transactionid ShareLock, granted = f`). Satır kilidi beklemesi `pg_locks`'ta böyle görünür: satır olarak değil, **xid** olarak.
2. `tuple` kilidi, aynı satırı bekleyen birden fazla oturum varsa sırayı korumak için. İlk bekleyen tuple kilidini alır, diğerleri tuple kilidini bekler.
3. **`pg_blocking_pids(pid)`** bütün bu karmaşayı tek çağrıda çözer. Prod'da her zaman bunu kullan.
4. B'nin durumu `idle in transaction`: sorgu çalıştırmıyor ama transaction'ı açık. Kilitlerin en büyük kaynağı budur: uygulama transaction içinde HTTP çağrısı yapıyor, Kafka'ya yazıyor ya da debugger'da duruyor.

---

## 2. Lock kuyruğu: "1 ms'lik ALTER" prod'u nasıl durdurur

Kural: **PostgreSQL'in tablo kilidi kuyruğu FIFO'dur.** Bekleyen bir `ACCESS EXCLUSIVE` isteği varsa, mevcut kilitlerle uyumlu olsa bile **sonra gelen herkes onun arkasına girer**. Yoksa DDL hiçbir zaman sıra bulamazdı (starvation).

`03-lock-kuyrugu.sql`: B (rapor) transaction'ı açık bırakılmış bir okuma. C (migration) `ADD COLUMN` istiyor. D ve E sıradan API sorguları.

```
  pid  |     app     |        state        |      bekleme      | engelleyen | tx_sn | sorgu
-------+-------------+---------------------+-------------------+------------+-------+-----------------------------------------------
 11464 | rapor_b     | idle in transaction | Client:ClientRead | {}         |   0.7 | SELECT count(*) FROM ders16.orders WHERE cust
 11465 | migration_c | active              | Lock:relation     | {11464}    |   0.7 | ALTER TABLE ders16.orders ADD COLUMN note text
 11466 | api_d       | active              | Lock:relation     | {11465}    |   0.5 | SELECT amount FROM ders16.orders WHERE id = 5
 11467 | api_e       | active              | Lock:relation     | {11465}    |   0.5 | INSERT INTO ders16.orders VALUES (900001, ...

     app     | tablo  |        mode         | granted
-------------+--------+---------------------+---------
 rapor_b     | orders | AccessShareLock     | t
 migration_c | orders | AccessExclusiveLock | f
 api_d       | orders | AccessShareLock     | f      <- B'nin kilidiyle uyumlu, ama ALTER'ın arkasında
 api_e       | orders | RowExclusiveLock    | f
```

Dikkat: D'nin engelleyeni **B değil, C** (`{11465}`). Basit bir `SELECT ... WHERE id = 5` bile bekliyor. Prod'da bu kuyruk saniyede yüzlerce istekle büyür. Hikari'nin 10 bağlantısı 10 bekleyen sorguyla dolar, `connectionTimeout` (30 sn) sonra uygulama `SQLTransientConnectionException` fırlatmaya başlar. Dışarıdan bakan kişi "DB çöktü" der. Oysa DB boşta, herkes birbirini bekliyor.

**Kurtarma:** kuyruğun başındaki ALTER'ı iptal et (`pg_cancel_backend`). Kuyruk anında boşalır: D `856.08` döndü, E `INSERT 0 1` yaptı. Kök neden (B) için `pg_terminate_backend` kullan.

**Önleme: migration'larda her zaman `lock_timeout`**

```
SET lock_timeout = '2s';
ALTER TABLE ders16.orders ADD COLUMN note text;
ERROR:  canceling statement due to lock timeout          -- SQLSTATE 55P03
Time: 2000.445 ms
```

ALTER kilidi 2 sn içinde alamazsa vazgeçer. API sorguları **en fazla 2 sn** bekler, sonsuza kadar değil. Sonra tekrar denersin. `03-lock-kuyrugu.sql` 2.7'de DO bloğu içinde `EXCEPTION WHEN lock_not_available` ile artan beklemeli tekrar deneme var:

```
NOTICE:  deneme 1 : kilit alınamadı, tekrar
NOTICE:  ALTER 2 . denemede başarılı
```

> Her `BEGIN ... EXCEPTION` bloğu bir subtransaction'dır. Başarısız deneme kendi kilit isteğini geri alır, dışarıdaki transaction yaşar. Gerçek hayatta tekrar denemeyi çoğu zaman deploy script'inde (migration'ı yeniden çalıştırarak) yaparsın. Ama mantık aynı: **kısa lock_timeout + tekrar dene**, asla "sonsuz bekle".

Hangi DDL ne kilitler? Senior seviyesinde bilmen gereken kısa liste (ayrıntısı Ders 20'de):

| İşlem | Kilit | Tabloyu yeniden yazar mı? |
|---|---|---|
| `ADD COLUMN` (default yok ya da sabit default, PG11+) | ACCESS EXCLUSIVE, anlık | Hayır |
| `ADD COLUMN ... DEFAULT random()` (volatile) | ACCESS EXCLUSIVE, **uzun** | Evet |
| `ALTER COLUMN TYPE` (çoğu tip) | ACCESS EXCLUSIVE, **uzun** | Evet |
| `SET NOT NULL` | ACCESS EXCLUSIVE + tam tarama (PG12+: geçerli bir `CHECK (x IS NOT NULL)` varsa taramaz) | Hayır |
| `ADD CONSTRAINT ... NOT VALID` → `VALIDATE CONSTRAINT` | kısa ACCESS EXCLUSIVE → SHARE UPDATE EXCLUSIVE | Hayır |
| `CREATE INDEX` / `CREATE INDEX CONCURRENTLY` | SHARE (yazma durur) / SHARE UPDATE EXCLUSIVE | Hayır |

---

## 3. Foreign key'in görünmez kilidi

Child tabloya satır eklediğinde PostgreSQL, parent satırın sen commit edene kadar silinmemesini garanti etmek zorunda. Bunu parent satırına **`FOR KEY SHARE`** koyarak yapar. `04-fk-kilitleri.sql`:

```
-- B: INSERT INTO orders (..., customer_id = 42, ...)  -- transaction açık
 locked_row |       modes
------------+-------------------
 (0,42)     | {"For Key Share"}        <- customers satırı, B hiç dokunmadığı halde kilitli
```

A, aynı müşteri satırına `lock_timeout = 500ms` ile şunları deniyor:

| A'nın ifadesi | Aldığı kilit | Sonuç |
|---|---|---|
| `UPDATE customers SET last_seen = now(), name = 'Yeni Ad'` | FOR NO KEY UPDATE | ✅ 0.98 ms |
| `UPDATE customers SET email = email` (unique ama değer aynı) | FOR NO KEY UPDATE | ✅ 0.47 ms |
| `UPDATE customers SET email = 'yeni42@...'` | FOR UPDATE (key değişti) | ❌ 500 ms → `lock timeout` |
| `DELETE FROM customers WHERE id = 42` | FOR UPDATE | ❌ 500 ms |
| `SELECT ... FOR UPDATE` | FOR UPDATE | ❌ 500 ms |
| `SELECT ... FOR NO KEY UPDATE` | FOR NO KEY UPDATE | ✅ 0.79 ms |

Çıkarımlar:

- PostgreSQL "key değişti mi" kararını **gerçek değere** bakarak verir. Hibernate'in varsayılan "bütün kolonları SET et" UPDATE'i, unique kolonun değeri aynı kaldığı sürece FK insert'leriyle çakışmaz.
- **`SELECT ... FOR UPDATE` çoğu zaman gereğinden güçlü.** Satırı sadece güncelleyeceksen (silmeyecek, key'ini değiştirmeyeceksen) `FOR NO KEY UPDATE` yeterli ve FK insert'lerini bloklamaz. JPA'nın `PESSIMISTIC_WRITE`'ı Hibernate sürümüne ve dialect'e göre `for update` ya da `for no key update` üretebilir: SQL logunda kontrol et.
- Child'da FK kolonuna index yoksa (`orders_customer_idx`), parent'tan `DELETE` her seferinde child'ı seq scan eder ve bu süre boyunca kilitler tutulur. FK kolonuna index koymak hem performans hem kilit meselesi.

---

## 4. Deadlock: üret, oku, önle

### 4.1 Üret ve oku

Deadlock = döngüsel bekleme. A 1'i tutuyor 2'yi bekliyor, B 2'yi tutuyor 1'i bekliyor. PostgreSQL bunu kendisi çözer: bir kilidi `deadlock_timeout` (varsayılan **1 sn**) kadar bekleyen oturum, bekleme grafiğinde döngü arar. Bulursa **kendini** kurban eder (`40P01`).

`05-deadlock.sql` (A'ya `deadlock_timeout = 200ms` verdim ki kurban A olsun):

```
psql:05-deadlock.sql:18: ERROR:  deadlock detected
DETAIL:  Process 11535 waits for ShareLock on transaction 795; blocked by process 11536.
Process 11536 waits for ShareLock on transaction 794; blocked by process 11535.
HINT:  See server log for query details.
CONTEXT:  while updating tuple (0,2) in relation "accounts"
```

Sunucu logunda **iki tarafın sorguları** da var (istemciye sadece kendi sorgusu gider):

```
ERROR:  deadlock detected
DETAIL:  Process 11535 waits for ShareLock on transaction 795; blocked by process 11536.
        Process 11536 waits for ShareLock on transaction 794; blocked by process 11535.
        Process 11535: UPDATE accounts SET balance = balance + 50 WHERE id = 2;
        Process 11536: UPDATE ders16.accounts SET balance = balance + 70 WHERE id = 1
```

Sonuç: `pg_stat_database.deadlocks` 1 arttı. A'nın transaction'ı tamamen geri alındı. B'nin transferi uygulandı (`1 → 10070`, `2 → 9930`). **Veri bozulmaz, bir istek kaybolur.** Uygulama `40P01`'i yakalayıp transaction'ı baştan tekrar denemeli (Ders 15'teki retry katmanı aynen geçerli).

### 4.2 Önle: kilitleri her zaman aynı sırada al

```sql
BEGIN;
SELECT id FROM accounts WHERE id IN (:from, :to) ORDER BY id FOR NO KEY UPDATE;  -- önce küçük id
UPDATE accounts SET balance = balance - :amt WHERE id = :from;
UPDATE accounts SET balance = balance + :amt WHERE id = :to;
COMMIT;
```

Transfer hangi yönde olursa olsun herkes önce küçük id'yi kilitler, döngü kurulamaz. `06-pgbench-deadlock.sh`: 8 istemci, 20 sıcak hesap, rastgele yönler, 15 sn:

```
=== transfer-naive.sql (8 istemci, 15 sn, --max-tries=1) ===
number of transactions actually processed: 1651
number of failed transactions: 20 (1.197%)
number of deadlock failures: 20 (1.197%)
latency average = 75.162 ms (including failures)
tps = 105.162598
pg_stat_database.deadlocks artışı: 22

=== transfer-ordered.sql (8 istemci, 15 sn, --max-tries=1) ===
number of transactions actually processed: 22809
number of failed transactions: 0 (0.000%)
latency average = 5.262 ms
tps = 1520.350460
pg_stat_database.deadlocks artışı: 0

toplam bakiye (1..20): 200000.00
```

Asıl ders şu: deadlock oranı "sadece %1.2" ama **throughput 14 kat düştü**. Çünkü her deadlock, tespit edilene kadar 1 sn boyunca iki satırı kilitli tutuyor ve o satırları isteyen diğer 6 istemci de bekliyor. "Arada bir deadlock oluyor, retry hallediyor" diyerek geçiştirme. Deadlock, retry ile değil **kilit sırasıyla** çözülür. Retry sadece güvenlik ağı. (pgbench'in saydığı 20 ile sayaçtaki 22 arasındaki fark, süre biterken iptal edilen transaction'lardan geliyor.)

Diğer önleme yolları:

- **Transaction'ı kısa tut.** Kilit tutulan süre ne kadar kısaysa çakışma penceresi o kadar dar.
- **Çok satırlı UPDATE'te sıra garantisi yok.** `UPDATE ... WHERE id IN (...)` satırları planın döndürdüğü sırada kilitler. İki batch farklı planla çalışırsa deadlock olur. Sırayı CTE'de `ORDER BY id FOR NO KEY UPDATE` ile sabitle (`05-deadlock.sql`, 4.3).
- **Batch job'ları id sırasıyla ve küçük parçalarla** çalıştır (ör. 1.000'lik chunk + commit).
- `deadlock_timeout`'u düşürme. Düşürmek deadlock'u önlemez, sadece her kilit beklemesinde pahalı döngü kontrolünü daha sık çalıştırır. `log_lock_waits = on` yap: `deadlock_timeout`'tan uzun her bekleme loglanır (`process 11507 still waiting for ShareLock on transaction 793 after 1000.104 ms`).

---

## 5. `FOR UPDATE SKIP LOCKED`: kuyruk tablosunun doğru hali

Kuyruk problemi: N worker, aynı tablodan **birbirinin işini almadan** iş çekecek.

- `FOR UPDATE`: herkes aynı ilk satırı ister, biri alır, diğerleri **onun commit'ini bekler**. Worker sayısı arttıkça hiçbir şey hızlanmaz.
- `FOR UPDATE NOWAIT`: kilitli satırla karşılaşınca hemen `55P03` hatası. Kuyruk için kullanışsız, "satır meşgulse kullanıcıya hemen söyle" senaryoları için iyi.
- **`FOR UPDATE SKIP LOCKED`**: kilitli satırları **atlar**, sonraki kilitlenebilir satırları döndürür. Kuyruk için tasarlanmış.

`07-skip-locked.sql`: B 10 iş aldı (`180001..180011`), commit etmedi. A aynı sorguyu çalıştırıyor:

```
-- SKIP LOCKED:  180012, 180013, ..., 180022    <- B'ninkileri atladı, beklemedi
-- NOWAIT:       ERROR:  could not obtain lock on row in relation "jobs"
```

### 5.1 Claim sorgusunun planı: index olmadan

```
 Limit (actual rows=10 loops=1)
   Buffers: shared hit=2735
   ->  LockRows (actual rows=10 loops=1)
         ->  Index Scan using jobs_pkey on jobs (actual rows=10 loops=1)
               Filter: ((status = 'pending'::text) AND (queue = 'invoice'::text))
               Rows Removed by Filter: 180001          <- 180.000 'done' satırın üstünden geçti
               Buffers: shared hit=2715
 Execution Time: 12.782 ms
```

Kuyruk tablolarının klasik hastalığı: tamamlanmış işler tabloda kalır, her claim onların üstünden yürür. 8 worker × saniyede 100 claim = saniyede 2 milyon buffer okuma.

### 5.2 Partial index ile

```sql
CREATE INDEX jobs_pending_idx ON jobs (queue, id) WHERE status = 'pending';
-- pk: 4408 kB, partial: 632 kB
```

```
 Limit (actual rows=10 loops=1)
   Buffers: shared hit=21 read=2
   ->  LockRows (actual rows=10 loops=1)
         ->  Index Scan using jobs_pending_idx on jobs (actual rows=10 loops=1)
               Index Cond: (queue = 'invoice'::text)
               Buffers: shared hit=1 read=2
 Execution Time: 0.034 ms
```

2.735 buffer → 23 buffer, 12.8 ms → 0.03 ms. Ders 4'teki partial index'in en doğal kullanım yeri burası: index sadece **bekleyen** işleri tutar, iş `done` olunca index'ten çıkar.

### 5.3 Yük altında: `08-pgbench-kuyruk.sh`

8 worker, her iş 10 ms, kilit iş boyunca tutuluyor:

```
=== claim-for-update.sql (8 worker, 10 sn, her iş 10 ms) ===
number of transactions actually processed: 931
tps = 92.390698
islenen is: 931, tekrar islenen: 0, worker basina min/max: 1/248

=== claim-skip-locked.sql (8 worker, 10 sn, her iş 10 ms) ===
number of transactions actually processed: 7325
tps = 732.391533
islenen is: 7325, tekrar islenen: 0, worker basina min/max: 915/917
```

- `FOR UPDATE`: 8 worker fiilen **tek worker** gibi çalıştı (~1 / 10.8 ms = 92 tps). Üstelik adaletsiz: bir worker 248 iş yaptı, biri sadece 1.
- `SKIP LOCKED`: 8 kat throughput, worker'lar arasında eşit dağılım.
- İkisinde de **hiçbir iş iki kez işlenmedi.** `FOR UPDATE`'te bekleyen worker, kilit bırakılınca READ COMMITTED'ın yeniden değerlendirmesiyle (Ders 15) satırın artık `done` olduğunu görür ve sıradaki satıra geçer. Doğru ama seri.

### 5.4 Kuyruk tasarımında senior detaylar

1. **İşi kilidi tutarak mı yapacaksın, lease ile mi?** Yukarıdaki demo kilidi iş boyunca tutuyor: basit ama iş 2 dakika sürerse 2 dakikalık açık transaction + tutulan Hikari bağlantısı demek. Uzun işlerde: kısa transaction'da `status='running', lease_until = now() + 5 dk` yap ve **commit et**. İşi transaction dışında yap. Sonunda `WHERE locked_by = :me` ile `done` yap. Ölen worker'ın işini bir reaper geri alsın. Alıştırma bunu kuruyor.
2. **Kuyruk tablosu çok hızlı dead tuple üretir.** Her claim + complete en az iki UPDATE. Bu tablolarda autovacuum'u agresif ayarla (Ders 17). `done` satırları ayrı bir arşive taşı ya da partition'la (Ders 14).
3. **`SKIP LOCKED` tutarlı bir görüntü vermez.** Sadece kuyruk/iş dağıtımı için kullan. "Kaç bekleyen iş var" raporu için kullanma: kilitli satırları saymaz.
4. Sıralama garantisi "yaklaşık"tır. Kesin FIFO ya da partition başına sıra gerekiyorsa (ör. aynı siparişin olayları) bu, kuyruk değil log problemidir: Kafka + partition key (Ders 26).

---

## 6. Timeout'lar: her bağlantıya emniyet kemeri

`09-timeout-advisory.sql`:

| Ayar | Ne yapar | Hata | Önerilen |
|---|---|---|---|
| `lock_timeout` | **Tek bir** kilit beklemesi bu süreyi aşarsa ifadeyi iptal eder | `55P03` canceling statement due to lock timeout | OLTP: 2–5 sn, migration: 1–3 sn + retry |
| `statement_timeout` | İfadenin toplam süresi | `57014` canceling statement due to statement timeout | OLTP: 5–30 sn. Rapor/batch rolünde ayrı değer |
| `idle_in_transaction_session_timeout` | Transaction açıkken boşta kalan oturumu **sonlandırır** (bağlantı kapanır) | `25P03` FATAL: terminating connection due to idle-in-transaction timeout | 30–120 sn |
| `transaction_timeout` (PG17+) | Transaction'ın toplam süresi | FATAL, bağlantı kapanır | Dikkatli: uzun batch'leri öldürür |
| `deadlock_timeout` | Deadlock kontrolüne kadar bekleme | — | 1 sn'de bırak, `log_lock_waits = on` |

Gerçek çıktılar:

```
SET lock_timeout = '200ms'; SET statement_timeout = '5s';
UPDATE accounts SET balance = balance + 1 WHERE id = 3;   -- B kilitli tutuyor
ERROR:  canceling statement due to lock timeout
CONTEXT:  while updating tuple (746,111) in relation "accounts"
Time: 200.959 ms

-- B: SET idle_in_transaction_session_timeout = '500ms'; BEGIN; UPDATE ...; (800 ms bekle)
 zombi_b_hala_var
------------------
                0
ERROR:  FATAL:  terminating connection due to idle-in-transaction timeout
```

Notlar:

- `lock_timeout` toplam değil, **kilit başına**. 3 satırı sırayla bekleyen bir ifade 3 × lock_timeout kadar sürebilir. Üst sınır için `statement_timeout` da koy.
- Bu ayarları **rol ya da veritabanı seviyesinde** ver: `ALTER ROLE app_user SET lock_timeout = '5s';`. Böylece IDE'den bağlanan da, yeni yazılan servis de emniyet kemerini takmış olur. Migration rolüne farklı değer verebilirsin.
- `idle_in_transaction_session_timeout` bağlantıyı **öldürür**. Hikari bunu bir sonraki kullanımda fark eder ve bağlantıyı atar. Uygulama "transaction içinde 60 sn boşta kalmak" gibi bir şeyi zaten yapmamalı. Yapıyorsa bu bir bug'dır.

---

## 7. Advisory lock: uygulamanın kendi kilidi

Satıra ya da tabloya bağlı olmayan, **senin seçtiğin bir sayıya** kilit. Klasik kullanım: 5 pod'da çalışan `@Scheduled` gece job'ının sadece bir kez çalışması.

```
BEGIN;
SELECT pg_try_advisory_xact_lock(hashtext('gece-fatura-job'));   -- pod A: t
-- pod B aynı anda:                                               -- pod B: f (beklemez)
 locktype | classid |   objid    |     mode      | granted
----------+---------+------------+---------------+---------
 advisory |       0 | 2024395780 | ExclusiveLock | t
COMMIT;                                                           -- kilit kendiliğinden bırakıldı
-- pod B tekrar dener:                                            -- t
```

- **`_xact_` versiyonunu tercih et.** Transaction bitince kendiliğinden bırakılır, unlock unutulamaz.
- Session-level `pg_advisory_lock` bağlantı kapanana kadar kalır. Hikari bağlantıyı havuza geri verdiğinde **kilit hâlâ o bağlantıdadır**. Bir sonraki ödünç alan, haberi olmadan o kilidi taşır. PgBouncer transaction mode'da session-level advisory lock tamamen anlamsızdır (Ders 18).
- `pg_try_*` beklemez, `pg_advisory_xact_lock` bekler. Scheduler için `try`, "aynı müşteri için aynı anda tek işlem" gibi serileştirme için bekleyen versiyon (ama `lock_timeout` ile).
- Flyway da birden fazla instance aynı anda migrate etmesin diye PostgreSQL'de advisory lock kullanır. Deploy'da pod'lardan biri migration'da takılırsa diğerleri bu kilitte bekler.

---

## 8. Sık yapılan hatalar ve anti-patternler

1. **Migration'da `lock_timeout` yok.** Tek başına en sık prod kesintisi sebebi. Her migration dosyasının başında `SET lock_timeout = '...'` olsun ya da Flyway `init-sqls` ile gelsin.
2. **Transaction içinde dış çağrı** (HTTP, Kafka publish, S3 upload, e-posta). Kilit ve bağlantı, karşı servisin gecikmesi kadar tutulur. Dış çağrıyı transaction'dan çıkar, gerekirse outbox kullan (Ders 26).
3. **"Deadlock nadir, retry yeter."** Retry güvenlik ağıdır. Kilit sırası çözümdür. Throughput etkisini 5. bölümde gördün.
4. **`FOR UPDATE` her yerde.** Satırın key'ini değiştirmiyorsan `FOR NO KEY UPDATE` yeter ve FK insert'lerini bloklamaz.
5. **`LOCK TABLE ... IN ACCESS EXCLUSIVE MODE`** ile "güvenli olsun" demek. Bütün okumaları durdurur. Neredeyse hiç gerekmez.
6. **Kuyrukta `FOR UPDATE` (SKIP LOCKED olmadan) ya da `status` için index yok.** 8 worker'dan 1'inin performansını alırsın.
7. **`SKIP LOCKED` ile rapor/sayım.** Kilitli satırlar sessizce eksik çıkar.
8. **Session-level advisory lock + connection pool.** Kilit havuzdaki bağlantıda unutulur.
9. **`pg_terminate_backend` ile ilk bulduğun bekleyeni öldürmek.** Kuyruğun **başındakini** (engelleyeni) bul. `pg_blocking_pids` ağacının kökü.
10. **FK kolonunda index yok.** Parent'tan silme ve key güncellemesi child'ı tarar, kilitler uzun tutulur.

---

## 9. Spring Boot tarafı

Örnek proje: [`examples/16-locking-deadlock-skip-locked`](../../examples/16-locking-deadlock-skip-locked) (JdbcTemplate + Flyway + Testcontainers).

### 9.1 Bağlantı seviyesinde emniyet kemeri (HikariCP)

```yaml
spring:
  datasource:
    hikari:
      data-source-properties:
        # pgjdbc "options" startup parametresi: her yeni fiziksel bağlantıda geçerli
        options: "-c lock_timeout=5s -c idle_in_transaction_session_timeout=60s"
  flyway:
    init-sqls: SET lock_timeout = '3s'     # migration DDL'leri kilit için en fazla 3 sn beklesin
```

PgBouncer transaction mode'da startup `options` iletilmeyebilir. O zaman `ALTER ROLE app_user SET ...` en sağlam yol.

### 9.2 Use-case'e özel timeout: `SET LOCAL`

```java
@Transactional
public void transfer(long from, long to, BigDecimal amount) {
    jdbc.execute("SET LOCAL lock_timeout = '2s'");      // sadece bu transaction; havuza sızmaz
    jdbc.queryForList("SELECT id FROM accounts WHERE id IN (?, ?) ORDER BY id FOR NO KEY UPDATE",
            Long.class, from, to);                       // sıralı kilit: deadlock yok
    jdbc.update("UPDATE accounts SET balance = balance - ? WHERE id = ?", amount, from);
    jdbc.update("UPDATE accounts SET balance = balance + ? WHERE id = ?", amount, to);
}
```

`SET` (LOCAL olmadan) kullanırsan ayar bağlantıda kalır ve havuzdan o bağlantıyı alan **başka bir istek** de onu taşır. Her zaman `SET LOCAL`.

### 9.3 JPA / Hibernate

```java
public interface JobRepository extends JpaRepository<Job, Long> {

    // PESSIMISTIC_WRITE + lock.timeout = -2  ->  Hibernate: "... for update skip locked"
    @Lock(LockModeType.PESSIMISTIC_WRITE)
    @QueryHints(@QueryHint(name = "jakarta.persistence.lock.timeout", value = "-2"))
    @Query("select j from Job j where j.status = 'pending' and j.queue = :queue order by j.id")
    List<Job> claim(String queue, Limit limit);

    // lock.timeout = 0  ->  "... for update nowait"  (55P03 -> PessimisticLockException / LockTimeoutException)
    @Lock(LockModeType.PESSIMISTIC_WRITE)
    @QueryHints(@QueryHint(name = "jakarta.persistence.lock.timeout", value = "0"))
    Optional<Job> findWithLockById(Long id);
}
```

- `-2` (`LockOptions.SKIP_LOCKED`) ve `0` (`NOWAIT`) Hibernate'in PostgreSQL'de SQL'e çevirebildiği değerler. PostgreSQL'de `FOR UPDATE WAIT n` sözdizimi **yok**, pozitif milisaniye değerine güvenme: `SET LOCAL lock_timeout` kullan.
- `PESSIMISTIC_WRITE`'ın ürettiği SQL'i (`for update` / `for no key update`) `spring.jpa.show-sql` ya da `org.hibernate.SQL` logunda doğrula.
- Kullanıcının "düşünme süresi" olan akışlarda (form aç, 2 dk sonra kaydet) pessimistic lock değil **`@Version` ile optimistic locking** kullan. Kilit yok, çakışmada `OptimisticLockException` → kullanıcıya "kayıt değişti" mesajı.
- `40P01` (deadlock) Spring'de `CannotAcquireLockException` / `PessimisticLockingFailureException` olarak gelir, ikisi de `ConcurrencyFailureException` altındadır. Retry'ı Ders 15'teki gibi `@Transactional` metodun **dışındaki** bir bean'de yap.
- `spring.jpa.open-in-view=false`. Açıkken view render süresi boyunca bağlantı tutulur. Kilit transaction bitince bırakılır ama bağlantı havuzu yine tükenir (Ders 19).

### 9.4 Lease'li worker (örnek projedeki `JobWorker`)

```java
public int pollOnce(String queue, Consumer<ClaimedJob> handler) {
    List<ClaimedJob> jobs = tx.execute(s -> jdbc.query(CLAIM_SQL, mapper, queue, batchSize, workerId, lease.toSeconds()));
    // claim commit edildi: kilit yok, transaction yok, bağlantı havuzda
    for (ClaimedJob job : jobs) {
        handler.accept(job);
        jdbc.update("UPDATE jobs SET status='done' ... WHERE id = ? AND status='running' AND locked_by = ?",
                job.id(), workerId);   // 0 dönerse lease'i kaybettik: iş başka worker'da, sonuç idempotent olmalı
    }
    return jobs.size();
}
```

### 9.5 Flyway migration şablonu

```sql
-- V42__orders_add_note.sql
SET lock_timeout = '3s';            -- init-sqls yoksa her dosyanın başına
ALTER TABLE orders ADD COLUMN note text;
```

`CREATE INDEX CONCURRENTLY` transaction içinde çalışmaz. Ayrı bir migration dosyasında, Flyway'in script config'iyle (`V43__idx.sql.conf` içinde `executeInTransaction=false`) çalıştır (Ders 6 ve Ders 20).

---

## 10. Prod kontrol listesi

- [ ] Uygulama rolünde `lock_timeout` (2–5 sn), `statement_timeout`, `idle_in_transaction_session_timeout` (30–120 sn) tanımlı (`ALTER ROLE ... SET`)
- [ ] Bütün migration'lar `lock_timeout` ile çalışıyor; deploy script'i `55P03`'te tekrar deniyor
- [ ] Deploy öncesi uzun transaction kontrolü: `SELECT pid, now() - xact_start, state, query FROM pg_stat_activity WHERE xact_start < now() - interval '1 min'`
- [ ] `log_lock_waits = on`, `deadlock_timeout = 1s`; log'larda `deadlock detected` ve `still waiting for` için alarm
- [ ] `pg_stat_database.deadlocks` artışı izleniyor (Prometheus `postgres_exporter`). Sıfırdan farklıysa kilit sırası incelemesi açılıyor
- [ ] `pg_stat_activity`'de `wait_event_type = 'Lock'` olan oturum sayısı ve en uzun bekleme süresi için alarm (ör. > 10 sn)
- [ ] Blocking tree sorgusu (`03-lock-kuyrugu.sql` 2.4) runbook'ta. Kökü bulup önce `pg_cancel_backend`, gerekirse `pg_terminate_backend`
- [ ] Çok satır kilitleyen kodda kilitler deterministik sırada (`ORDER BY id FOR ...`)
- [ ] Kuyruk tablolarında `SKIP LOCKED` + `status` için partial index + agresif autovacuum
- [ ] Transaction içinde dış servis çağrısı yok (code review maddesi)
- [ ] FK kolonlarında index var
- [ ] Scheduler kilitleri `pg_try_advisory_xact_lock` ya da ShedLock ile; session-level advisory lock + pool yok

---

## 11. Mini quiz

1. `SELECT` hangi tablo kilidini alır ve bu kilit hangi modla çakışır? Basit bir `SELECT`'in bir `ALTER TABLE` yüzünden beklemesi nasıl mümkün olur? Arada uzun bir okuma transaction'ı varken sırayı anlat.
2. B'nin kilitlediği satırı bekleyen C, `pg_locks`'ta hangi `locktype` ile ve neyi bekliyor görünür? Satırın kendisi neden `pg_locks`'ta yok?
3. `orders.customer_id → customers.id` FK'si var. B, müşteri 42 için sipariş ekleyip transaction'ı açık tutuyor. A'nın şu ifadelerinden hangileri bekler? (a) `UPDATE customers SET name = 'x' WHERE id = 42` (b) `UPDATE customers SET email = 'yeni@x' WHERE id = 42` (c) `SELECT ... WHERE id = 42 FOR UPDATE` (d) `SELECT ... WHERE id = 42 FOR NO KEY UPDATE`
4. Deadlock oranı %1.2 olan bir sistemde throughput neden 14 kat düşebilir? Kalıcı çözüm nedir?
5. `FOR UPDATE NOWAIT` ile `FOR UPDATE SKIP LOCKED` arasındaki fark nedir? İş kuyruğu için hangisi, "bu kayıt şu an başkası tarafından düzenleniyor" uyarısı için hangisi?

## 12. Alıştırma

`10-alistirma.sql`: lease'li iş kuyruğu. Claim kısa transaction'da `SKIP LOCKED` ile `running + lease_until` yazıp commit etsin. `complete` sadece işin sahibi worker'dan kabul edilsin. Reaper lease'i dolmuş işleri üstel backoff ile geri versin, 3. denemeden sonra `dead` yapsın. Claim ve reaper için partial index'leri tasarla, `EXPLAIN (ANALYZE, BUFFERS)` ile kanıtla. Çözüm `11-alistirma-cozum.sql`'de, Java karşılığı örnek projede (`JobQueueDao`, `JobWorker`).

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. `ACCESS SHARE` alır ve sadece `ACCESS EXCLUSIVE` ile çakışır. Tablo kilidi kuyruğu FIFO'dur. Uzun okuma transaction'ı (R) `ACCESS SHARE` tutarken `ALTER TABLE` `ACCESS EXCLUSIVE` ister ve bekler. Sonra gelen `SELECT`'in istediği `ACCESS SHARE`, R'ninkiyle uyumludur ama kuyrukta bekleyen ALTER'la çakışır. Bu yüzden ALTER'ın arkasına girer. Sonuç: R bitene ya da ALTER vazgeçene kadar tablo fiilen kilitli. Çözüm: ALTER'da `lock_timeout` ve tekrar deneme, uzun transaction'ları önlemek.
2. `locktype = 'transactionid'`, `mode = ShareLock`, `granted = false`, `transactionid` = B'nin xid'i. C satırın xmax'ında B'nin xid'ini görür ve **B'nin transaction'ının bitmesini** bekler. Aynı satırı bekleyen ilk oturum ayrıca bir `tuple` kilidi tutar. Satır kilitleri shared memory'de değil, tuple header'da (xmax + infomask) saklanır. Bu sayede sınırsız sayıda satır kilitlenebilir ve lock escalation olmaz.
3. FK insert'i parent'a `FOR KEY SHARE` koyar. (a) beklemez, `FOR NO KEY UPDATE` ile uyumludur. (b) bekler: unique kolon gerçekten değiştiği için `FOR UPDATE` gerekir. (c) bekler: `FOR UPDATE`, `FOR KEY SHARE` ile çakışır. (d) beklemez.
4. Her deadlock, `deadlock_timeout` (1 sn) dolana kadar tespit edilmez. Bu sürede iki taraf da kilitlerini tutar, o satırları isteyen diğer istemciler de arkalarında birikir. Ortalama gecikme 5 ms'den 75 ms'ye çıkar. Kalıcı çözüm: kilitleri her yerde aynı deterministik sırayla almak (`ORDER BY id FOR NO KEY UPDATE`) ve transaction'ları kısa tutmak. Retry sadece güvenlik ağıdır.
5. `NOWAIT` kilitli bir satırla karşılaşınca hemen `55P03` hatası verir. `SKIP LOCKED` kilitli satırları atlar ve kilitlenebilen satırları döndürür. Kuyruk için `SKIP LOCKED`. "Başkası düzenliyor" uyarısı için `NOWAIT` (ya da kısa `lock_timeout`). Kullanıcı düşünme süresi varsa genelde `@Version` ile optimistic locking daha iyidir.

</details>

<details>
<summary><b>Alıştırma çözümü (özet ve gerçek çıktı)</b></summary>

Tam çözüm: [`11-alistirma-cozum.sql`](11-alistirma-cozum.sql). Ana parçalar:

```sql
CREATE INDEX jobs_claim_idx  ON jobs (queue, run_after, id) WHERE status = 'pending';
CREATE INDEX jobs_reaper_idx ON jobs (lease_until)          WHERE status = 'running';

-- claim: kısa transaction
WITH c AS (
  SELECT id FROM jobs
  WHERE status = 'pending' AND queue = $1 AND run_after <= now()
  ORDER BY run_after, id LIMIT $3
  FOR UPDATE SKIP LOCKED
)
UPDATE jobs j SET status = 'running', locked_by = $2,
       lease_until = now() + interval '5 minutes', attempts = j.attempts + 1
FROM c WHERE j.id = c.id RETURNING j.*;

-- complete: zombi worker koruması
UPDATE jobs SET status = 'done', done_at = now(), lease_until = NULL
WHERE id = $1 AND status = 'running' AND locked_by = $2;

-- reaper: üstel backoff + dead
... SET status = CASE WHEN attempts >= 3 THEN 'dead' ELSE 'pending' END,
        run_after = now() + interval '30 seconds' * power(2, attempts) ...
```

Gerçek çıktı (200.000 satır):

```
 w1: 180001, 180002, 180003     w2: 180004, 180005, 180006      <- çakışma yok
 w1_bitirdi: t    w1_baskasinin_isini_bitiremez: f
 reap(): geri_alinan = 3, olen = 0      -> 180004..180006 pending, attempts=1, run_after gelecekte

Plan: claim
 Limit (actual rows=10)  Buffers: shared hit=19
   ->  LockRows
         ->  Index Scan using jobs_claim_idx on jobs
               Index Cond: ((queue = 'invoice'::text) AND (run_after <= now()))
Plan: reaper
 LockRows (actual rows=0)  Buffers: shared hit=3
   ->  Index Scan using jobs_reaper_idx on jobs
         Index Cond: (lease_until < now())
```

Neden böyle?

- `ORDER BY run_after, id` ile index sırası `(queue, run_after, id)` aynı olduğu için sort yok, `LIMIT` ilk 10 satırda durur.
- Reaper da `SKIP LOCKED` kullanır: iki pod'da aynı anda çalışan reaper'lar birbirini beklemez. O an claim/complete edilmekte olan satıra da dokunmaz.
- `ALTER TABLE ... ADD COLUMN ... DEFAULT now()` tabloyu yeniden yazmaz. `now()` stable'dır, değer bir kez hesaplanıp katalogda tutulur. Yine de ACCESS EXCLUSIVE ister, o yüzden `lock_timeout` ile.
- Lease'i kaybetmiş worker'ın işi iki kez yapılmış olabilir (at-least-once). Handler'ı idempotent yaz. Kesin "exactly once" için işin yan etkisini aynı transaction'da DB'ye yazman gerekir.

</details>
