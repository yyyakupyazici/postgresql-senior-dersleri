# Ders 06 — Index bakımı: bloat, CONCURRENTLY, kullanılmayan ve duplicate index

> ⏱️ Süre: ~30 dk (18 dk okuma + 12 dk demo)  
> 🎯 Hedef: Şişmiş index'i **ölçerek** tanımak, canlı sistemi durdurmadan yeniden kurmak, yarım kalan işlemi temizlemek ve gereksiz index'i **güvenle** silmek.

Index kurmak işin yarısı. Index zamanla şişer, yarım kalır, yerine yenisi gelince unutulur ama her INSERT'te bedelini ödetmeye devam eder.

**Prod'da ne patlar?**

- Biri `REINDEX INDEX` çalıştırır, o index'i hiç kullanmayan sorgular bile donar (Bölüm 2.1).
- `CREATE INDEX CONCURRENTLY` saatlerce "çalışır". Sebep, bambaşka bir tabloyu okuyan unutulmuş bir transaction'dır (2.3).
- Migration "başarılı" görünür ama index `INVALID`'dir: sorgu onu kullanmaz, INSERT'ler beslemeye devam eder (Bölüm 3).
- `idx_scan = 0` diye index silinir. Meğer o index sadece replica'daki raporda kullanılıyormuş (Bölüm 4).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/06-index-bakimi-bloat-concurrently
psql -h localhost -U postgres -d dersler -f 01-setup.sql     # sonra sırayla 02, 03
./04-kilit-ve-bekleme.sh                                     # iki oturumlu demo, host'ta psql ister
psql -h localhost -U postgres -d dersler -f 05-invalid.sql   # sonra 06, 07
```

`ders06.orders`: 1.000.000 satır; `id` (PK), `customer_id` ve `updated_at` index'li.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.15, `initdb` + `pg_ctl`, `wal_level=logical`, `track_io_timing=on`, `shared_buffers=128MB`) gerçekten çalıştırılarak alındı; okunurluk için bazı satır ve kolonları kısalttım. Ortamda Docker çalışmadığı için `postgres:17` imajını kullanamadım. Sende süreler değişir. `03`, `04` ve `05`'teki `ERROR` satırları **bilerek** üretiliyor.
>
> Tabloda `autovacuum_enabled = off` var: sadece çıktılar tekrarlanabilsin diye. Prod'da yapma.

---

## 1. Bloat: index neden şişer? (`02-bloat.sql`)

### 1.1 Oluşumu

B-tree sayfası dolunca **ikiye bölünür**. Satırlar silinince sayfalar geri **birleşmez**: PostgreSQL bir index sayfasını ancak **tamamen boşalınca** geri kazanır.

Tabloda her turda satırların farklı %20'sinde sadece `updated_at`'i güncelledim, her turdan sonra VACUUM çalıştırdım (4 tur):

| Index | Önce | Sonra | Doluluk |
|---|---|---|---|
| `orders_pkey` (id) | 21 MB | **43 MB** | %90 → %45 |
| `orders_updated_idx` | 21 MB | **43 MB** | %90 → %45 |
| `orders_customer_idx` | 7,6 MB | **15 MB** | %91 → %65 |

`id` ve `customer_id` hiç değişmedi, index'leri yine de iki katına çıktı. Ders 01'i hatırla: `updated_at` index'li olduğu için UPDATE **HOT olamaz**, yeni satır sürümü **bütün index'lere** yazılır. Sırf "lazım olur" diye `updated_at`'e atılan index'in gerçek bedeli budur.

### 1.2 VACUUM neyi yapar, neyi yapmaz?

Sonra eski 800.000 siparişin %90'ını sildim (her 10 satırdan 9'u) ve VACUUM çalıştırdım:

```
        index        | boyut | leaf_pages | silinmis | doluluk
---------------------+-------+------------+----------+---------
 orders_customer_idx | 15 MB |       1887 |        0 |   24.74
 orders_pkey         | 43 MB |       5465 |        0 |   12.86   ← sayfaların %87'si hava
 orders_updated_idx  | 43 MB |       3347 |     2192 |   20.82
```

- **Boyut değişmedi.** VACUUM ölü girdileri siler, dosyayı küçültmez.
- `orders_pkey`'de hiçbir sayfa tamamen boşalmadı (her sayfada canlı kalan %10 var), geri kazanılan sayfa **0**. `id` hep arttığı için o boşluklara yeni satır da gelmez: kalıcı israf.
- `orders_updated_idx`'te 2.192 sayfa tamamen boşaldı. Dosyada duruyorlar ama ileride **yeniden kullanılabilirler**.

Yani "eskiyi toptan sil" index'i sayfa sayfa boşaltır, "arada birer tane bırak" ise seyreltir. İkincisi REINDEX ister.

### 1.3 Nasıl ölçülür?

```sql
CREATE EXTENSION pgstattuple;
SELECT avg_leaf_density, deleted_pages, leaf_fragmentation FROM pgstatindex('orders_pkey');
```

| `avg_leaf_density` | Yorum |
|---|---|
| ~%90 | Yeni kurulmuş (B-tree varsayılan `fillfactor = 90`) |
| %65–75 | Rastgele yazılan index'in **normal** hâli. Dokunma. |
| < %50 ve index büyük | REINDEX adayı |
| < %30 | Muhtemelen toplu silme veya VACUUM'u engelleyen uzun transaction |

Eşikler kural değil, başlangıç noktasıdır. Ayrıca `pgstatindex` index'i **baştan sona okur**: 200 GB'lık index'te pahalıdır. Prod'da önce ucuz sinyale bak: `pg_relation_size(index) / reltuples` (satır başına byte) zamanla artıyor mu?

### 1.4 Sorguya etkisi: herkesin sandığı yerde değil

`REINDEX CONCURRENTLY` öncesi ve sonrası, aynı sorgular (`03-reindex.sql`):

| Sorgu | Önce | Sonra |
|---|---|---|
| `WHERE id = 500000` (tek satır) | **4 buffer**, 0,03 ms | **4 buffer**, 0,02 ms |
| `count(*) WHERE id BETWEEN 100000 AND 600000` | **2.739 buffer**, 26,5 ms | **143 buffer**, 6,2 ms |
| Üç index'in toplamı | ~101 MB | **~15 MB** |

Planı okurken dikkat: ikisi de aynı `Index Only Scan`, aynı 50.001 satır, `Heap Fetches: 0`. Fark sadece `Buffers` satırında görünür.

```
 önce:   Buffers: shared hit=34 read=2705 written=2616
 sonra:  Buffers: shared hit=143
```

**Sonuç:** Bloat nokta aramasını bozmaz (ağacın yüksekliği aynı). Aralık taramasını ve **cache'i** bozar: `shared_buffers`'ta tuttuğun sayfanın %87'si boşsa RAM'i boşa harcıyorsun. "Her gece REINDEX" refleksi ise nokta aramasında sıfır kazanç, bol WAL demektir.

---

## 2. CONCURRENTLY: kilitler ve beklemeler (`04-kilit-ve-bekleme.sh`)

### 2.1 Kim kimi bekletir?

| Komut | SELECT | INSERT/UPDATE/DELETE |
|---|---|---|
| `CREATE INDEX` | ✅ geçer | ❌ bekler (`ShareLock`) |
| `REINDEX INDEX` | ❌ **pratikte hepsi bekler** | ❌ bekler |
| `DROP INDEX` | ❌ bekler (`AccessExclusiveLock`, tabloda) | ❌ bekler |
| Üçünün `CONCURRENTLY` hâli | ✅ | ✅ |

İkinci satır çoğu kişiyi şaşırtır. `orders_updated_idx` REINDEX edilirken **PK ile** arama:

```
 orders_updated_idx | AccessExclusiveLock
 orders             | ShareLock

SELECT total FROM orders WHERE id = 500000;
ERROR:  canceling statement due to lock timeout
```

Planner bir sorguyu planlarken tablonun **bütün** index'lerini açar, kilitli olanda takılır.

### 2.2 CONCURRENTLY nasıl çalışır, bedeli ne?

```
1. Katalogda INVALID index oluştur   → yazanların bitmesini bekle
2. Tabloyu tara, index'i kur         → indisready = t (artık yazmalar buraya da gidiyor) → yine bekle
3. Tabloyu tekrar tara, arada kaçanları ekle → ESKİ SNAPSHOT'ları bekle → indisvalid = t
```

Bedelleri: iki tarama (normalinden uzun), transaction içinde çalışmaması, yarım kalabilmesi ve REINDEX'te **yeni kopya kadar ek disk**. Üç index'in yeniden kurulması burada 14 MB WAL üretti, yani aşağı yukarı yeni index'lerin boyutu. 100 GB'lık index'te bu, replica lag'i ve Debezium slot'unda tutulan WAL demektir (Ders 24–27). Tek tek ve sakin saatte yap.

### 2.3 Sonsuza kadar bekleyen CONCURRENTLY

`gece-raporu` oturumu **başka bir tabloyu** `REPEATABLE READ` ile okudu ve açık kaldı. `orders`'a index kurarken:

```sql
SELECT p.phase, w.application_name AS bekleyen, b.application_name AS bekleten, now() - b.xact_start AS yasi
FROM pg_stat_progress_create_index p
JOIN pg_stat_activity w ON w.pid = p.pid
LEFT JOIN pg_stat_activity b ON b.pid = p.current_locker_pid;
```

```
           phase           |    bekleyen    |  bekleten   |   yasi
---------------------------+----------------+-------------+----------
 waiting for old snapshots | index-kurulumu | gece-raporu | 00:00:04
```

Bu sırada INSERT'ler sorunsuz geçti (`INSERT 0 1`): bekleyen sadece sensin. İlk refleks index komutunu öldürmek olmasın, **bekleteni** bul.

⚠️ **Zaman aşımı tuzağı.** Bu bekleme bir kilit beklemesidir; hem `statement_timeout` hem `lock_timeout` onu keser ve geriye INVALID index bırakır. Demoda ikisi de oldu. `lock_timeout = 1s` normal DDL için harika, `CONCURRENTLY` için yanlıştır:

```sql
SET lock_timeout = 0;
SET statement_timeout = '2h';     -- ya da 0; ama bir insan izliyorsa
CREATE INDEX CONCURRENTLY ...;
```

---

## 3. Yarım kalan iş: INVALID index (`05-invalid.sql`)

Dört farklı şekilde yarım bıraktım:

```
          index           | yaziliyor | okunuyor |  boyut     (indisready / indisvalid)
--------------------------+-----------+----------+---------
 orders_customer_uq       | f         | f        | 0 bytes   ← UNIQUE ihlali
 orders_updated_idx_ccnew | f         | f        | 2600 kB   ← REINDEX kurulurken zaman aşımı
 orders_status_tmp        | t         | f        | 1928 kB   ← beklerken lock_timeout
 orders_total_idx         | t         | f        | 6168 kB   ← beklerken statement_timeout
```

Son ikisi en kötüsü: **yazmada var, okumada yok**. `WHERE total = 123.45` Seq Scan yaptı, ama 20.000 INSERT index'i 6168 kB'tan 7400 kB'a büyüttü. Hem bedel hem sıfır fayda.

**`IF NOT EXISTS` tuzağı:**

```
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_total_idx ON orders (total);
NOTICE:  relation "orders_total_idx" already exists, skipping
CREATE INDEX                    ← başarılı görünüyor, indisvalid hâlâ f
```

Bu yüzden migration'da `IF NOT EXISTS` değil, **önce DROP sonra CREATE** kullan (Bölüm 6.1). Bu, Ders 05'teki örnek projede kullandığım `IF NOT EXISTS` kalıbının düzeltilmiş hâlidir.

**REINDEX'ten kalanlar:**

| Son ek | Anlamı | Yapılacak |
|---|---|---|
| `_ccnew` | Yeni kopya yarım kaldı, **eskisi sağlam** ve kullanımda | `DROP INDEX CONCURRENTLY`, sonra tekrar dene |
| `_ccold` | Yeni kopya devrede, eskisi silinemedi | `DROP INDEX CONCURRENTLY`, tekrar gerekmez |

Silmeden önce `pg_stat_progress_create_index`'e bak: **hâlâ kurulmakta olan** index de INVALID görünür.

---

## 4. Kullanılmayan ve gereksiz index (`06-kullanilmayan-duplicate.sql`)

### 4.1 `idx_scan` yalan söylemez ama eksik söyler

Tabloya yıllar içinde birikmiş gibi 4 index daha ekledim, sayaçları sıfırladım ve 4 uygulama sorgusu çalıştırdım:

```
            index            | idx_scan |  boyut  | uniq | constraint_var
-----------------------------+----------+---------+------+----------------
 orders_pkey                 |        0 | 6600 kB | t    | t     ← !
 orders_customer_idx         |        0 | 4136 kB | f    | f
 orders_customer_idx2        |        0 | 3128 kB | f    | f
 orders_status_idx           |        0 | 2064 kB | f    | f
 orders_id_status_uq         |        1 | 9960 kB | t    | f
 orders_customer_created_idx |        2 | 9264 kB | f    | f
 orders_updated_idx          |        2 | 6296 kB | f    | f
```

**Sürpriz 1: PK'nın sayacı 0.** `WHERE id = 500000` çalıştırdım, planner aynı maliyetteki `(id, status)` index'ini seçti. PK yine de vazgeçilmez: tekilliği o sağlıyor. Gereksiz olan `orders_id_status_uq`, çünkü `id` zaten tekil.

**Sürpriz 2: sayaç, hiç sorgu çalışmadan arttı.** Tek yaptığım `EXPLAIN` idi (ANALYZE'sız) ve `orders_updated_idx` 2'den 3'e çıktı. Planner, istatistiğin dışında kalan değerlerde gerçek max'ı index'ten okuyor. Yani küçük ama sıfır olmayan `idx_scan` de "kullanılıyor" kanıtı değildir.

**Silmeden önce beş soru:**

1. `pg_stat_database.stats_reset` ne zaman? En az bir tam iş döngüsü (ay sonu raporu dahil) geçti mi?
2. **Replica'lara baktın mı?** Sayaçlar sunucuya özeldir, primary replica'daki okumayı bilmez.
3. UNIQUE, PK veya EXCLUDE mı? O zaman işi hız değil **kuraldır**.
4. Foreign key kolonunda mı? Parent'tan DELETE, child tabloyu bu index'le arar. Nadiren olur, olunca da index yoksa Seq Scan + uzun kilit.
5. PG16+ ise `last_idx_scan` ne diyor? "Hiç" ile "dün gece bir kez" çok farklıdır.

### 4.2 Duplicate ve prefix

```
 gereksiz_olabilir    |          kapsayan           | kazanc
----------------------+-----------------------------+---------
 orders_customer_idx  | orders_customer_created_idx | 4136 kB
 orders_customer_idx2 | orders_customer_created_idx | 3128 kB
```

`(customer_id, created_at)` varken `(customer_id)` genelde gereksizdir (Ders 03, leftmost prefix). "Genelde", çünkü kısa index daha küçüktür: burada 3–4 MB'a karşı 9 MB. Çok sık çalışan, sadece `customer_id` sayan bir sorgun varsa ölçmeden silme.

Sorgu expression, partial ve `INCLUDE`'lu index'leri bilerek atlar, `(x)` ile `(x DESC)` çiftini de yakalamaz. Onlara gözle bak.

### 4.3 Ne kazanırsın?

50.000 satırlık INSERT:

| | WAL | Süre |
|---|---|---|
| 7 index | 50,7 MB | 665 ms |
| 3 index (4 gereksizi silindi) | **25,5 MB** | **209 ms** |

### 4.4 Silme provası

```sql
BEGIN;
SET LOCAL lock_timeout = '1s';
DROP INDEX orders_customer_created_idx;
EXPLAIN SELECT count(*) FROM orders WHERE customer_id = 42;   -- Index Only Scan → Parallel Seq Scan, demek ki lazımmış
ROLLBACK;
```

DDL transactional olduğu için index geri gelir. ⚠️ Ama ROLLBACK'e kadar tablo **tamamen kilitlidir**: staging'de yap. Prod'da yapacaksan script olarak tek seferde gönder, elle yazarken çaya gitme. Gerçek silme: `DROP INDEX CONCURRENTLY`. Öncesinde `pg_get_indexdef()` çıktısını sakla, geri dönüş planın odur.

---

## 5. Sık yapılan hatalar

- **Cron ile her gece bütün index'leri REINDEX etmek.** Rastgele yazılan index birkaç günde %70'e döner. Elinde sadece WAL ve replica lag'i kalır.
- **Sebebi çözmeden REINDEX.** Bloat'ı üreten uzun transaction, geciken autovacuum ya da HOT'u bozan gereksiz index duruyorsa aynı yere dönersin (Ders 17).
- **REINDEX'in tabloyu da küçülteceğini sanmak.** Demoda 280.000 satır kalmasına rağmen heap 92 MB'ta kaldı. Tablo için `pg_repack` ya da `VACUUM FULL` (tam kilit!) gerekir.
- **`VACUUM FULL`'ü index bakımı sanmak.** Index'leri de yeniden kurar ama tabloyu okumaya bile kapatır.
- **CONCURRENTLY'yi ekrandan başlatıp laptop'u kapatmak.** Bağlantı kopması da INVALID bırakabilir.
- **Bozulma şüphesinde körlemesine REINDEX.** Önce `amcheck`: `SELECT bt_index_check('orders_pkey', heapallindexed => true);` (sessiz dönerse sorun bulmadı). İşletim sistemi/glibc yükseltmesinden sonra metin index'leri için özellikle önemli: sıralama kuralı değişmiş olabilir.

---

## 6. Spring Boot tarafı (`examples/06-index-bakimi-bloat-concurrently`)

### 6.1 Flyway: tekrar çalıştırılabilir migration

```sql
-- V2__orders_customer_created_idx.sql       (yanında .sql.conf: executeInTransaction=false)
DROP INDEX CONCURRENTLY IF EXISTS orders_customer_created_idx;
CREATE INDEX CONCURRENTLY orders_customer_created_idx ON orders (customer_id, created_at);
```

- Dosyada **sadece** index işi olsun. Transaction olmadığı için yarıda kalan kısım geri alınmaz.
- Yarıda kalırsa Flyway satırı *failed* işaretler: `flyway repair`, sonra tekrar `migrate`. Baştaki DROP kalıntıyı temizler.
- Flyway'in transaction seviyesindeki kilidi CONCURRENTLY'yi asılı bırakabilir: `flyway.postgresql.transactional.lock=false` (örnekte `FlywayConfig`).
- Büyük index'i uygulama açılışında kurma: pod, readiness süresi dolduğu için öldürülür ve geriye INVALID kalır. Ayrı bir job'da çalıştır.
- Eski index'i silen migration'ı (V3) **ayrı sürümde** çıkar: önce yenisinin kullanıldığını gör.

### 6.2 Koddan REINDEX

`IndexMaintenance.rebuild("orders_customer_created_idx", Duration.ofHours(1))`:

```java
if (TransactionSynchronizationManager.isActualTransactionActive())
    throw new IllegalStateException("REINDEX CONCURRENTLY @Transactional içinden çağrılamaz");
...
execute(con, "SET lock_timeout = 0");
execute(con, "SET statement_timeout = " + maxDuration.toMillis());
try {
    execute(con, "REINDEX INDEX CONCURRENTLY " + quoted);   // ad katalogdan, format('%I.%I') ile
} catch (SQLException failure) {
    // _ccnew kalıntısını DROP INDEX CONCURRENTLY ile temizle, hatayı yine de fırlat
}
```

- `pg_try_advisory_lock` ile aynı anda tek pod çalışır.
- Session ayarlarını `finally`'de **RESET** et; yoksa bağlantı HikariCP havuzuna `lock_timeout = 0` ile döner.
- PgBouncer **transaction** modunun arkasından çalıştırma: session ayarı ve session kilidi orada güvenli değildir (Ders 18).

### 6.3 CI bekçisi ve alarm

`IndexHealthTest.migrationsLeaveCleanIndexes()` tüm migration'lardan sonra INVALID ve gereksiz index olmadığını doğrular; duplicate index PR'da yakalanır. Aynı `IndexHealth` bean'ini prod'da bir metrik olarak yayınla: `invalid_index_count > 0` → alarm.

### 6.4 Örnek projenin durumu (dürüst not)

> ⚠️ `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı engelliyor (403), Docker da yok. Testlerin geçtiğini **iddia etmiyorum**.
> Yaptıklarım: (1) Üç Flyway dosyasındaki SQL'i PostgreSQL 16.15'te psql ile çalıştırdım. (2) `IndexHealth` ve `IndexMaintenance`'taki katalog sorgularını Java dosyasından çıkarıp parametreli olarak çalıştırdım; UNIQUE ihlali ve prefix index senaryolarında beklenen satırlar döndü. (3) Zaman aşımı senaryosunu psql ile tekrarladım: `_ccnew` kaldı, sorgu onu buldu, DROP temizledi. (4) REINDEX testinin verisiyle index 3,0 MB'tan 328 kB'a indi. (5) 7 Java dosyası sadece sözdizimi kontrolünden geçti, derlenmedi.
>
> Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 7. Prod kontrol listesi

- [ ] Alarm: `SELECT count(*) FROM pg_index WHERE NOT indisvalid` > 0 (kurulmakta olanlar hariç)
- [ ] Büyük index'lerde satır başına byte haftalık izleniyor mu?
- [ ] REINDEX öncesi: boş disk ≥ index'in boyutu, replica lag'i ve replication slot'ları sağlıklı mı?
- [ ] `CONCURRENTLY` öncesi: `pg_stat_activity`'de yaşlı `xact_start` var mı? Prepared transaction (`pg_prepared_xacts`) var mı?
- [ ] O oturumda `lock_timeout = 0`, `statement_timeout` bilinçli mi?
- [ ] Bitince `indisvalid = t` **doğrulandı** mı?
- [ ] Silme öncesi: `stats_reset` yaşı, tüm replica'lar, UNIQUE/FK rolü, `pg_get_indexdef` yedeği
- [ ] `idle_in_transaction_session_timeout` ayarlı mı? (bloat'ın ve bekleyen CONCURRENTLY'nin ortak sebebi)

---

## 8. Mini quiz

1. `orders_pkey`'in doluluğu %12,9. Yine de `WHERE id = ?` sorgusu REINDEX'ten hiç hızlanmadı. Neden? Peki REINDEX'ten kim kazanır?
2. `CREATE INDEX CONCURRENTLY` 3 saattir bitmiyor, CPU ve disk boş. Hangi iki view'a bakarsın, ne ararsın?
3. Migration `CREATE INDEX CONCURRENTLY IF NOT EXISTS` ile ikinci denemede "başarılı" oldu ama sorgu hâlâ Seq Scan. Ne oldu, nasıl düzeltirsin?
4. Bir index'in primary'de 90 gündür `idx_scan = 0`. Silmeden önce neleri kontrol edersin?
5. Sadece `updated_at` değişiyor, ama `customer_id` index'i de şişiyor. Neden? Ne değişirse şişmez?

### Alıştırma

`payment` tablosunda 8 index var:

```
payment_pkey          (id) PK                 payment_ref           (provider_ref)
payment_order         (order_id)              payment_failed        (created_at) WHERE status = 'FAILED'
payment_order_status  (order_id, status)      payment_created       (created_at)
payment_ref_uq        (provider_ref) UNIQUE   payment_created_desc  (created_at DESC)
```

Sorgular: `order_id = ?` · `order_id = ? AND status = ?` · `provider_ref = ?` · `ORDER BY created_at DESC LIMIT 10` · `status = 'FAILED' AND created_at >= ?`.

Hangilerini silersin? Bölüm 4'teki B ve C sorguları hangilerini **kaçırır**, neden? `07-alistirma-cozum.sql`'in ilk yarısıyla tabloyu kurup dene.

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. Nokta araması kök → ara → yaprak → heap yolunu izler; ağacın yüksekliği değişmediği için iki durumda da 4 buffer. Kazananlar: aralık ve tam index taramaları (2.739 → 143 buffer), `shared_buffers` (aynı veri daha az sayfada) ve index'i okuyan VACUUM ile yedek süresi.
2. `pg_stat_progress_create_index`: `phase` "waiting for ..." ise kurmuyor, bekliyordur; `current_locker_pid` bekleteni verir. `pg_stat_activity`: o pid'in `state`, `xact_start`, `application_name` ve `query`'si. Tipik suçlu: `idle in transaction` bir oturum, uzun rapor ya da `pg_dump`.
3. İlk deneme yarıda kalıp INVALID index bıraktı; `IF NOT EXISTS` sadece **ada** bakar. `pg_index.indisvalid`'i kontrol et, `DROP INDEX CONCURRENTLY` yapıp yeniden kur (veya `REINDEX INDEX CONCURRENTLY`). Migration'ı DROP + CREATE kalıbına çevir.
4. `stats_reset` tarihi; bütün replica'lardaki `idx_scan`; UNIQUE/PK/EXCLUDE olup olmadığı; foreign key desteği; ay/çeyrek sonu işleri. Sonra `pg_get_indexdef`'i saklayıp `DROP INDEX CONCURRENTLY`.
5. `updated_at` index'li olduğu için UPDATE HOT değildir; yeni satır sürümünün adresi bütün index'lere yazılır. `updated_at` index'i kaldırılırsa (ve sayfada yer varsa, gerekirse düşük tablo `fillfactor`'ı ile) UPDATE HOT olur, index'lere yeni girdi yazılmaz. PG16+'ta tek istisna: yalnızca BRIN'li kolonun değişmesi HOT'u engellemez.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>07-alistirma-cozum.sql</code>)</b></summary>

| Silinen | Boyut | Neden |
|---|---|---|
| `payment_order` | 9,9 MB | `payment_order_status`'ün baş kısmı |
| `payment_ref` | 28 MB | `payment_ref_uq` aynı kolonu zaten tutuyor. UNIQUE index normal aramaya da hizmet eder. |
| `payment_created_desc` | 11 MB | B-tree iki yöne de okunur |

Toplam index: **110 MB → 62 MB**. Beş sorgudan dördünü ölçtüm, hepsi index'te kaldı:

```
 order_id = 777                          Index Scan using payment_order_status           8 buffer
 provider_ref = md5('777')               Index Scan using payment_ref_uq                 4 buffer
 ORDER BY created_at DESC LIMIT 10       Index Scan Backward using payment_created       4 buffer
 status = 'FAILED' AND created_at >= ?   Index Scan using payment_failed                55 buffer
```

`payment_failed` kalsın: 72 kB'tır ve yalnızca 2.500 satırı tutar, bedeli yok denecek kadar azdır.

**Kaçırılanlar:**

- `payment_ref`: B sorgusu `indisunique`'e göre de grupladığı için çifti ayrı görür; C ise kapsayanın **daha uzun** olmasını şart koşar.
- `payment_created_desc`: yön bilgisi (`indoption`) farklıdır, ikisi de eşit saymaz.

Örnek projedeki `IndexHealth.redundant()` ilkini yakalayacak şekilde genişletildi (aynı tabloda `payment_order` ve `payment_ref`'i buldu). İkincisini o da kaçırır. Tek kolonda `ASC`/`DESC` fark etmez; ama `(a, b DESC)` ile `(a, b)` **farklıdır**, körlemesine silme (Ders 03).

</details>
