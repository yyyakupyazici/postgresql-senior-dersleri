# Ders 04 — Partial, Expression ve Unique Index'ler

> ⏱️ Süre: ~30 dk (17 dk okuma + 13 dk demo)  
> 🎯 Hedef: Tablonun tamamını değil **sorgunun ihtiyacını** indexlemek; iş kuralını unique index ile veritabanına yazdırmak; "index var ama kullanılmıyor" durumunun sebebini plana bakıp söyleyebilmek.

Ders 03'te kolon sırasını konuştuk. Bugün üç yeni soru var:

1. Sorgu hep **aynı dar kesime** mi bakıyor? (`status = 'PENDING'`) → **partial index**
2. Sorgu kolona değil **kolonun bir fonksiyonuna** mı bakıyor? (`lower(email)`) → **expression index**
3. Bu bir performans ihtiyacı mı, yoksa **asla bozulmaması gereken bir kural** mı? → **unique index**

**Prod'da ne patlar?**

- İş kuyruğu tablosu 200 milyon satıra ulaşır. Worker'ın aradığı 300 PENDING satır için onlarca GB'lık `status` index'i taşırsın.
- `findByEmailIgnoreCase` login'de her seferinde Seq Scan yapar, CPU %100 olur.
- "Önce var mı bak, yoksa ekle" kodu yüzünden bir müşterinin iki aktif aboneliği oluşur ve iki kez ücret çekilir.
- `ON CONFLICT` sorgusu testte geçer, prod'da aynı bağlantının **6. çalıştırmasında** hata vermeye başlar (Bölüm 3.4, gerçekten oluyor).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/04-partial-expression-unique-index
psql -h localhost -U postgres -d dersler -f 01-setup.sql     # sonra sırayla 02 → 05
```

`ders04` şeması: 1.000.000 `orders`, 300.000 `users`. Statü dağılımı gerçek hayattaki gibi çarpık:

```
  status   | count  | yuzde
-----------+--------+-------
 DELIVERED | 974000 | 97.40
 SHIPPED   |  20000 |  2.00
 PENDING   |   5000 |  0.50
 FAILED    |   1000 |  0.10
```

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.15, `initdb` + `pg_ctl`, `wal_level=logical`, `track_io_timing=on`, varsayılan `shared_buffers=128MB`) gerçekten çalıştırılarak alındı; okunurluk için bazı satırları (Planning, I/O Timings) kısalttım. `postgres:17` imajı ağ kısıtı nedeniyle indirilemedi. Sende süreler değişir; plan şekilleri ve buffer sayıları benzer çıkar. `03` ve `04`'teki `ERROR` satırları **bilerek** üretiliyor.

---

## 1. Partial index (`02-partial.sql`)

### 1.1 Küçük index, aynı iş

```sql
SELECT id, amount FROM orders WHERE status = 'PENDING' ORDER BY created_at LIMIT 20;

CREATE INDEX orders_status_created_full ON orders (status, created_at);              -- full
CREATE INDEX orders_pending_created     ON orders (created_at) WHERE status = 'PENDING'; -- partial
```

| | Buffer | Süre | Index boyutu |
|---|---|---|---|
| Index yok (Seq Scan + Sort) | 15.628 | 85,8 ms | – |
| Full `(status, created_at)` | 23 | 0,13 ms | **39 MB** (1.000.000 girdi) |
| Partial `(created_at) WHERE status='PENDING'` | 22 | 0,07 ms | **128 kB** (5.000 girdi) |

```
 Limit (actual time=0.020..0.051 rows=20 loops=1)
   Buffers: shared hit=20 read=2
   ->  Index Scan using orders_pending_created on orders (cost=0.28..232.95 rows=5467 ...)
```

**Nasıl okunur:** Planda `status` ile ilgili ne `Index Cond` ne `Filter` var. Index'teki her satır tanım gereği PENDING, yani koşul zaten ispatlı. `status`'u key'e koymana gerek yok; key'i sıralama için harca.

Okuma hızı neredeyse aynı. Kazanç başka yerde: **~308 kat küçük index** (4931 sayfa → 16 sayfa). Cache'te yer kaplamaz, VACUUM hızlı geçer ve DELIVERED satırlar index'e hiç yazılmaz. 100.000 satırlık aynı INSERT'ün WAL'ı:

```
 wal_full_index | wal_partial_index
----------------+-------------------
 25 MB          | 15 MB
```

### 1.2 Altın kural: planner predicate'i ispatlayabilmeli

Partial index ancak sorgunun `WHERE`'i index'in `WHERE`'ini **mantıken gerektiriyorsa** kullanılır. Planner'ın ispat yeteneği basittir: basit karşılaştırmaları, `IN` listelerini ve `IS NOT NULL`'ı anlar; ifadeleri yeniden yazmaz.

| Index predicate'i | Sorgu koşulu | Kullanılır mı? |
|---|---|---|
| `coupon_code IS NOT NULL` | `coupon_code = 'KUPON105'` | ✅ eşitlik NULL'ı dışlar |
| `amount > 400` | `amount > 450` | ✅ |
| `amount > 400` | `amount > 300` | ❌ 300–400 arası index'te yok |
| `status = 'PENDING'` | `status IN ('PENDING','FAILED')` | ❌ küme daha geniş |
| `status = 'PENDING'` | `upper(status) = 'PENDING'` | ❌ farklı ifade |
| `deleted_at IS NULL` | *(koşul yazılmamış)* | ❌ en sık yapılan hata |

### 1.3 Generic plan tuzağı: `status = $1`

Prepared statement için iki plan türü vardır. **Custom plan** her çalıştırmada parametrenin değerini bilerek yapılır. **Generic plan** bir kez, değeri bilmeden yapılır. Generic planda `$1`'in `'PENDING'` olduğu ispatlanamaz:

```
-- force_generic_plan ile EXECUTE q('PENDING')
 Limit (actual time=52.877..52.881 rows=20 loops=1)
   Buffers: shared hit=11223 read=4402                 ← 22 → 15.625 buffer
   ->  Sort
         ->  Seq Scan on orders (rows=250000) (actual rows=5000)
               Filter: (status = $1)                   ← değer yok, index elenir
```

Dürüst olalım: varsayılan `plan_cache_mode = auto` bu SELECT'te bizi korudu. 7 çalıştırmadan sonra:

```
 generic_plans | custom_plans
---------------+--------------
             0 |            7      ← generic plan çok pahalı göründüğü için seçilmedi
```

Yani risk "her zaman patlar" değil. Risk, `force_generic_plan` ayarlanan ya da generic maliyetin ucuz **tahmin edildiği** durumlardır. Partial index'in predicate'ini SQL'e **sabit** yazarsan risk tamamen kalkar.

### 1.4 Gizli bedel: predicate kolonu HOT'u engeller

Ders 01'den hatırla: HOT update, değişen kolon hiçbir index'te yoksa çalışır. **Predicate'te geçen kolon da "index'te" sayılır.** `job` tablosunda hiç PENDING satır yok, index bomboş:

```sql
UPDATE job SET attempts = attempts + 1 WHERE id % 10 = 0;   -- 2000 satır → 2000 HOT
UPDATE job SET status = 'ARCHIVED'     WHERE id % 10 = 5;   -- 2000 satır → 0 HOT
```
```
 n_tup_upd | n_tup_hot_upd
-----------+---------------
      4000 |          2000
```

İkinci UPDATE'te satırlar partial index'e hiç girmediği hâlde HOT olamadı; PK dahil diğer index'lere yeni girdi yazıldı. Kuyruk tablolarında bu genelde kabul edilir, ama `WHERE last_seen > ...` gibi sürekli değişen bir kolonu predicate'e koyma.

> `WHERE created_at > now() - interval '7 days'` predicate'i **yazılamaz**: `now()` IMMUTABLE değildir. "Son 7 gün" için düz `(created_at)` index'i veya partition (Ders 13) gerekir.

---

## 2. Expression index (`03-expression.sql`)

### 2.1 `lower(email)`

```sql
CREATE INDEX users_email_plain ON users (email);
SELECT id, full_name FROM users WHERE lower(email) = 'user4711@example.com';
```
```
 Seq Scan on users (cost=... rows=1500) (actual time=1.293..67.064 rows=1 loops=1)
   Filter: (lower(email) = 'user4711@example.com'::text)
   Rows Removed by Filter: 299999
   Buffers: shared hit=2831
```

Index `email` değerlerine göre sıralı; `lower(email)` başka bir değer. Çözüm, ifadenin kendisini indexlemek:

```sql
CREATE INDEX users_email_lower ON users (lower(email));
ANALYZE users;      -- ← unutma!
```

**Neden ANALYZE?** `CREATE INDEX` ifadenin istatistiğini toplamaz. Aynı sorgunun tahmini:

```
 ANALYZE öncesi: Bitmap Heap Scan (cost=44.05..2507.63 rows=1500) (actual rows=1)   ← sabit %0,5 tahmini
 ANALYZE sonrası: Index Scan      (cost=0.42..8.44     rows=1)    (actual rows=1)   ← 67 ms → 0,035 ms
```

1500 kat yanlış tahmin burada zararsız. Ama bu sorgu bir JOIN'in parçasıysa planner yanlış join algoritması seçer (Ders 07–08). Güzel yan etki: expression index kendi istatistiğini taşır (`pg_stats`'ta index adıyla görünür).

### 2.2 İfade birebir aynı olmalı

`lower(trim(email))` ve `upper(email)` bu index'i **kullanamaz**, ikisi de Seq Scan. Bunu aklında tut, Spring Data bölümünde canımızı yakacak.

### 2.3 IMMUTABLE şartı ve tarih tuzağı

```sql
CREATE INDEX ON orders ((created_at::date));
-- ERROR:  functions in index expression must be marked IMMUTABLE
```

`timestamptz → date` sonucu oturumun `TimeZone` ayarına bağlıdır. Aynı satır İstanbul'da 10 Mayıs, UTC'de 9 Mayıs olabilir. Zaman dilimini sabitlersen olur; ama çoğu zaman daha iyi yol **sorguyu aralığa çevirmektir**:

| Yöntem | Buffer | Index | Esneklik |
|---|---|---|---|
| `((created_at AT TIME ZONE 'Europe/Istanbul')::date)` | 60 | 7 MB | sadece o ifade |
| `(created_at)` + `>= gün AND < gün+1` | 67 | 21 MB | her aralık, ORDER BY, saatlik rapor |

(Gün index'i küçük, çünkü günde 3.456 satır aynı anahtarı paylaşıyor ve B-tree deduplication devreye giriyor.)

> ⚠️ Hatayı susturmak için kendi fonksiyonunu yalandan `IMMUTABLE` işaretleme. Fonksiyonun sonucu değişirse index sessizce **yanlış sonuç** döndürür. PostgreSQL seni uyarmaz.

### 2.4 JSONB'de tek alan

```sql
CREATE INDEX orders_tracking ON orders ((payload->>'trackingNo'));
```

152 ms / 15.625 buffer → **0,03 ms / 4 buffer**. Tek bir alanda eşitlik arıyorsan bütün dokümana GIN index atmaktan daha küçük ve nettir. Genel JSONB araması Ders 05 ve 28'de.

### 2.5 `LIKE 'abc%'` ve `text_pattern_ops`

`lower(email)` index'i varken `lower(email) LIKE 'user4711%'` yine Seq Scan (62,9 ms). Sebep: veritabanının collation'ı `C` değilse sözlük sırası ile byte sırası farklıdır ve normal B-tree prefix aramasını karşılayamaz.

```sql
CREATE INDEX users_email_lower_pat ON users (lower(email) text_pattern_ops);
```
```
 Index Scan using users_email_lower_pat on users (actual time=0.029..0.034 rows=11 loops=1)
   Index Cond: ((lower(email) ~>=~ 'user4711'::text) AND (lower(email) ~<~ 'user4712'::text))
```

Bu index `=` aramasını da karşılar, `ORDER BY lower(email)`'ı karşılamaz. `LIKE '%abc'` için çözüm bu değil, `pg_trgm` + GIN (Ders 05).

### 2.6 Index-only scan sürprizi

`SELECT lower(email) ... WHERE lower(email) = ...` sorgusunda değer zaten index'te, ama planner index-only scan **yapmadı**. Sorguda geçen ham `email` kolonunun index'te bulunmasını istiyor. `INCLUDE (email)` ekleyince `Index Only Scan, Heap Fetches: 0` oldu.

---

## 3. Unique index: iş kuralını veritabanına yazdır (`04-unique.sql`)

### 3.1 "Önce kontrol et, sonra ekle" neden çalışmaz

`06-race.pgbench`: 16 eşzamanlı istemci, 8.000 deneme, 2.000 müşteri. Soldaki yöntem "aktif aboneliği var mı? yoksa ekle", sağdaki partial unique index:

```
      yontem       | musteri | aktif_satir | kurali_bozulan
-------------------+---------+-------------+----------------
 check-then-insert |    1959 |        1970 |             11     ← 11 müşteriye çift abonelik
 partial unique    |    1959 |        1959 |              0
```

`READ COMMITTED`'da iki transaction da `count = 0` görür, ikisi de ekler. `@Transactional` **bunu engellemez**. Bu sayı her çalıştırmada değişir; lokalde hiç görmeyip prod'da görmen de mümkün. Unique index ise commit edilmemiş rakip satırı görüp bekler, kuralı garanti eder.

### 3.2 Partial + unique = koşullu iş kuralı

```sql
-- Müşteri başına tek AKTİF abonelik; iptal edilenler sınırsız
CREATE UNIQUE INDEX subscription_one_active ON subscription (customer_id) WHERE status = 'ACTIVE';

-- Üçü bir arada: expression + partial + unique. Soft delete + harf duyarsız e-posta
CREATE UNIQUE INDEX users_email_active_uq ON users (lower(email)) WHERE deleted_at IS NULL;
```

```
INSERT ... 'USER1@example.com'    → ERROR: duplicate key ... Key (lower(email))=(user1@example.com) already exists.
INSERT ... 'user10@example.com'   → OK (user10 silinmiş, adres yeniden alınabilir)
UPDATE ... SET deleted_at = NULL WHERE id = 10   → ERROR: adres artık başkasında
```

Son satıra dikkat: "silinen kullanıcıyı geri al" özelliğin varsa bu hatayı ele almalısın.

Aynı index login sorgusunu da karşılar (4 buffer), **`deleted_at IS NULL` koşulunu yazarsan**. Yazmazsan Seq Scan.

### 3.3 NULL'lar birbirine eşit değildir

```sql
CREATE UNIQUE INDEX price_uq ON price (product_id, region);   -- region NULL = varsayılan fiyat
INSERT INTO price VALUES (1, NULL, 100);
INSERT INTO price VALUES (1, NULL, 200);    -- kabul edilir! iki varsayılan fiyatın oldu
```

PG15+ çözümü: `CREATE UNIQUE INDEX ... (product_id, region) NULLS NOT DISTINCT`. Daha eski sürümde `(product_id) WHERE region IS NULL` şeklinde ikinci bir partial unique index.

### 3.4 ON CONFLICT ve partial index

Hedef partial index ise predicate'i de yazmak zorundasın:

```sql
INSERT INTO subscription (customer_id, plan, status) VALUES (1, 'TEAM', 'ACTIVE')
ON CONFLICT (customer_id) WHERE status = 'ACTIVE'      -- bu WHERE olmazsa hata
DO UPDATE SET plan = EXCLUDED.plan;
```

Şimdi dersin en sinsi hatası. Predicate'i **parametre** yaparsan (`WHERE status = $3`):

```
EXECUTE oc(5, 'P1', 'ACTIVE');   → INSERT 0 1
...                                             (5 kez sorunsuz)
EXECUTE oc(5, 'P6', 'ACTIVE');   → ERROR: there is no unique or exclusion constraint
                                          matching the ON CONFLICT specification
 generic_plans | custom_plans
---------------+--------------
             0 |            5
```

İlk 5 çalıştırma custom plan, PostgreSQL değeri biliyor. 6.'da generic plan deneniyor, `$3 = 'ACTIVE'` ispatlanamıyor ve planlama **hata veriyor** (1.3'teki gibi yavaşlamıyor, patlıyor). Unit test sorguyu bir kez çalıştırdığı için yakalamaz. pgjdbc'de sayaç, sürücü sunucu tarafı prepared statement'a geçtikten sonra (`prepareThreshold`, varsayılan 5) başlar; yani hata uygulamada her bağlantının 10. çalıştırması civarında beklenir (bu son cümle davranıştan çıkarım, Java'dan ölçmedim).

### 3.5 DO NOTHING mi, hatayı yakalamak mı?

Idempotent consumer'da (Ders 26) aynı event 10.000 kez gelirse:

```
 relname | n_live_tup | n_dead_tup | heap_bytes
---------+------------+------------+------------
 inbox_a |          1 |      10000 |     368640     ← INSERT + unique_violation yakala
 inbox_b |          1 |          0 |       8192     ← ON CONFLICT DO NOTHING
```

Hata yolunda satır önce heap'e yazılır, sonra index reddeder: her deneme bir ölü satır. Tekrar bekleniyorsa `ON CONFLICT`, tekrar istisnaysa exception kullan.

### 3.6 Canlı tabloya unique eklemek

```sql
CREATE UNIQUE INDEX CONCURRENTLY orders_id_customer_uq ON orders (customer_id, id);
ALTER TABLE orders ADD CONSTRAINT orders_customer_id_uq UNIQUE USING INDEX orders_id_customer_uq;
```

Uzun süren kısım yazmaları engellemez, `ALTER` sadece katalog değişikliğidir (yine de kısa bir `ACCESS EXCLUSIVE` kilit alır; `lock_timeout` ile çalıştır, Ders 16). Partial ya da expression index **constraint olamaz** (`Cannot create a primary key or unique constraint using such an index`); index olarak kalır, aynı korumayı verir.

Tabloda mükerrer veri varsa CONCURRENTLY hata verir ve arkasında çöp bırakır:

```
 indexrelid | indisvalid | indisready
------------+------------+------------
 dup_uq     | f          | f            → DROP INDEX CONCURRENTLY dup_uq; veriyi temizle; tekrar dene
```

---

## 4. Hangi sorguya hangi index? (`05-hangi-index.sql`)

Aynı sorgu, dört tasarım: *"1–200 arası müşterilerin teslim edilmemiş siparişleri"* (`customer_id BETWEEN 1 AND 200 AND status <> 'DELIVERED'`, 42 satır).

| Index | Plan | Buffer | Süre | Boyut |
|---|---|---|---|---|
| `(status)` | Seq Scan (index işe yaramadı) | 15.625 | 78,5 ms | 6,9 MB |
| `(customer_id)` | Bitmap, 1992 satır okunup atıldı | 1.928 | 4,8 ms | 9 MB |
| `(customer_id, status)` | Bitmap, yine 1992 satır atıldı | 1.928 | 2,8 ms | 10 MB |
| `(customer_id) WHERE status <> 'DELIVERED'` | Bitmap, atılan satır yok | **44** | **0,1 ms** | **576 kB** |

Üçüncü satır öğretici: `<>` bir B-tree operatörü değildir, `Index Cond` olamaz. `status` index'te durduğu hâlde heap'te filtrelendi. 2,8 ile 4,8 ms arasındaki fark cache'ten; buffer sayıları aynı. (Bu yüzden süreye değil buffer'a bakıyoruz.) Partial index ise `<>` koşulunu **tanımına gömdü**.

**Karar akışı:**

```
Kural asla bozulmamalı mı? ── evet ─→ UNIQUE (koşulluysa partial, harf duyarsızsa expression)
        │ hayır
WHERE'de kolona fonksiyon uygulanmış mı? ── evet ─→ önce sorguyu düzelt (aralığa çevir);
        │ hayır                                      olmuyorsa expression index + ANALYZE
Sorgu hep aynı sabit, dar kesime mi bakıyor (kabaca < %10)? ── evet ─→ partial index
        │ hayır
Normal composite / covering index (Ders 03)
```

---

## 5. Sık yapılan hatalar

- **Her statü için ayrı partial index.** 6 statü = 6 index. Sorgular tüm statülere eşit dağılıyorsa tek `(status, created_at)` daha iyidir. Partial, nadir ve sıcak kesim içindir.
- **Çoğunluğu indexleyen partial.** `WHERE status = 'DELIVERED'` satırların %97'sini tutar, kazancı yok.
- **Sadece sorguyu değil index'i unutmak.** Kod `IN ('PENDING','RETRY')` oldu, index `= 'PENDING'` kaldı → sessizce Seq Scan. Predicate kodla birlikte değişmeli.
- **Expression index sonrası ANALYZE yapmamak.** Migration'ın son adımı olsun.
- **Tekilliği sadece Java'da kontrol etmek.** `existsBy...` kullanıcıya güzel mesaj vermek içindir, garanti değildir.
- **`idx_scan = 0` diye unique index silmek.** Düz INSERT'teki tekillik kontrolü `idx_scan`'i artırmaz (denedim; `ON CONFLICT` artırıyor). Hiç taranmamış görünen index kuralını koruyor olabilir (Ders 06).

---

## 6. Spring Boot tarafı (`examples/04-partial-expression-unique-index`)

### 6.1 `findByEmailIgnoreCase` → `upper()`

Spring Data, `IgnoreCase` için `upper(email) = upper(?)` üretir. Index'in `lower(email)` ise işe yaramaz:

```
-- lower(au.email) = lower($1)   → Index Scan using app_user_email_active_uq,   4 buffer,  0,04 ms
-- upper(au.email) = upper($1)   → Seq Scan on app_user,                      944 buffer, 20 ms (100k satır)
```

İki seçenek: index'i `upper(email)` üzerine kur ya da sorguyu açık yaz. Ben ikinciyi seçtim, çünkü niyet kodda görünüyor:

```java
@Query("select u from AppUser u where lower(u.email) = lower(:email)")
Optional<AppUser> findActiveByEmail(@Param("email") String email);
```

### 6.2 Soft delete: `@SQLRestriction`

```java
@Entity
@SQLRestriction("deleted_at is null")   // eski adı @Where
public class AppUser { ... }
```

Her sorguya predicate'i **sabit metin** olarak ekler, partial index'le birebir eşleşir. Ama native query'lere eklenmez; orada elle yaz.

### 6.3 Sabiti parametre yapma

```java
// ✅ 'PENDING' SQL'de sabit, LIMIT parametre
"SELECT id FROM orders WHERE status = 'PENDING' ORDER BY created_at, id LIMIT ?"
```

Partial index'in predicate'i ve `ON CONFLICT ... WHERE` için kural budur. Bu güvenlik ilkesini çiğnemek değil: sabit, kullanıcı girdisi değil. JPQL'de de enum'ı parametre yerine literal yazabilirsin.

### 6.4 Unique hatasını iş diline çevir

```java
try {
    return users.saveAndFlush(new AppUser(email, fullName));
} catch (DataIntegrityViolationException e) {
    if (e.getCause() instanceof ConstraintViolationException cve
            && "app_user_email_active_uq".equals(cve.getConstraintName())) {
        throw new EmailAlreadyUsedException(email, e);      // → HTTP 409
    }
    throw e;
}
```

- **`saveAndFlush`**: `IDENTITY` dışındaki id stratejilerinde `save` INSERT'ü commit'e erteler, hata `catch`'in dışında patlar.
- **Aynı transaction'da devam edemezsin.** Hatadan sonraki her ifade `current transaction is aborted, commands ignored until end of transaction block` verir. Devam etmen gerekiyorsa `ON CONFLICT` kullan.
- **Index adına bak**, her bütünlük hatasını "e-posta dolu" sayma. Bu yüzden index adı artık bir API'dir; Flyway'de açıkça ver.

### 6.5 Örnek projenin durumu (dürüst not)

> ⚠️ `mvn -q verify` **çalıştırılamadı**: çalışma ortamımın ağ kuralı Maven Central'ı ve Docker Hub'ı engelliyor (403). Testlerin geçtiğini **iddia etmiyorum**.
> Yaptıklarım: (1) Flyway migration'larını PostgreSQL 16.15'te çalıştırdım, üç index de `indisvalid = t`. (2) Testlerin seed verisini yükleyip testlerdeki SQL'leri psql'de (`\bind` ile parametreli) çalıştırdım: kuyruk sorgusu 3 buffer; `lower` 4, `upper` 944 buffer; `ON CONFLICT` ilk seferde insert, ikincide update; 16 eşzamanlı istemciyle 800 denemede tek ACTIVE satır. `lower`/`upper` sorguları Hibernate çıktısı değil, onun biçiminde elle yazdığım SQL'ler. (3) Java kaynakları derlenemedi, sadece sözdizimi kontrolünden geçti (14 dosya, 0 hata).
>
> Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 7. Prod kontrol listesi

- [ ] Kuyruk/iş tablolarında sıcak kesim (`PENDING`, `RETRY`) için partial index var mı, `(status)` gibi dev index'ler gereksiz mi?
- [ ] Partial index'in predicate'i sorgularda **aynı biçimde ve sabit olarak** geçiyor mu?
- [ ] `ON CONFLICT ... WHERE` predicate'inde parametre yok mu?
- [ ] Predicate'te çok sık güncellenen kolon yok mu (HOT kaybı)?
- [ ] Expression index migration'ından sonra `ANALYZE` çalışıyor mu?
- [ ] `...IgnoreCase` metotlarının ürettiği fonksiyon ile index ifadesi aynı mı?
- [ ] "En fazla bir tane" diyen her iş kuralının arkasında unique index var mı?
- [ ] Nullable kolon içeren unique index'lerde NULL davranışı bilinçli seçildi mi (`NULLS NOT DISTINCT`)?
- [ ] Unique index eklemeden önce mükerrer taraması yapıldı mı? Sonrasında `indisvalid = false` kalan var mı?

---

## 8. Mini quiz

1. `CREATE INDEX ... ON orders (created_at) WHERE status = 'PENDING'` varken `WHERE status = ?` sorgusu bazen hızlı, `plan_cache_mode = force_generic_plan` ile yavaş. Neden? En sağlam çözüm ne?
2. `UPDATE job SET status = 'ARCHIVED'` yapılan satırlar partial index'te (`WHERE status = 'PENDING'`) hiç yer almıyor. Yine de HOT update olmadı. Neden?
3. `@Transactional` metotta `existsByCustomerIdAndStatus(...)` sonra `save(...)` var. İki aktif abonelik nasıl oluşur? İzolasyon seviyesi READ COMMITTED.
4. `lower(email)` index'ini yeni oluşturdun; plan index'i kullanıyor ama `rows=1500` tahmin ediyor, gerçekte 1 satır. Ne eksik ve nerede zarar verir?
5. `UNIQUE (product_id, region)` varken `(1, NULL)` iki kez eklenebiliyor. İki farklı çözüm söyle.

### Alıştırma

`ders04.orders` üzerinde:

1. **Operasyon ekranı:** `SELECT id, customer_id, amount FROM orders WHERE status IN ('PENDING','FAILED') ORDER BY created_at LIMIT 50;` Tek index ile Sort'suz hâle getir, önce/sonra buffer'ı yaz. Bu index `status = 'PENDING'` sorgusunda da kullanılır mı? Tahmin et, sonra doğrula.
2. **Kupon kuralı:** Bir müşteri aynı kuponu bir kez kullanabilir; `FAILED` siparişler sayılmaz. Kuralı index olarak yaz ve `CONCURRENTLY` ile oluştur. (İpucu: ilk denemede başarılı olmayacak. Neden, ve geride ne kaldı?)

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. Custom plan parametrenin değerini bilir ve `status = 'PENDING'` predicate'ini ispatlar. Generic plan değeri bilmez, ispatlayamaz, partial index elenir. En sağlam çözüm `status = 'PENDING'`'i SQL'e sabit yazmak. (`plan_cache_mode = force_custom_plan` da işe yarar, ama her çalıştırmada planlama maliyeti getirir ve ayara bağımlısın.)
2. PostgreSQL HOT kararını verirken index'lerin key, INCLUDE, ifade ve **predicate** kolonlarının hepsine bakar. `status` predicate'te geçtiği için değişmesi yeterlidir; satırın index'e girip girmediğine bakılmaz.
3. İki istek aynı anda `exists` çalıştırır; ikisi de diğerinin henüz commit edilmemiş satırını görmez, `false` alır ve ekler. `@Transactional` READ COMMITTED'da bunu engellemez. Çözüm: `UNIQUE (customer_id) WHERE status = 'ACTIVE'` + `ON CONFLICT` ya da hatayı yakalamak.
4. `ANALYZE` eksik. `CREATE INDEX` ifade istatistiği toplamaz, planner sabit %0,5 (300.000 × 0,005 = 1500) varsayar. Tek tabloda zararsızdır; JOIN'de yanlış join türüne ve yanlış sıraya yol açar.
5. (a) PG15+: `NULLS NOT DISTINCT`. (b) `(product_id) WHERE region IS NULL` üzerinde ikinci bir partial unique index. (Üçüncü yol: `region`'ı `NOT NULL DEFAULT 'DEFAULT'` yapıp NULL'dan kurtulmak.)

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>07-alistirma-cozum.sql</code>)</b></summary>

**1. Operasyon ekranı**

```sql
CREATE INDEX CONCURRENTLY orders_attention ON orders (created_at) WHERE status IN ('PENDING','FAILED');
ANALYZE orders;
```

| | Plan | Buffer | Süre |
|---|---|---|---|
| Önce (01–05'ten sonraki index'lerle) | Bitmap Heap Scan (`orders_open_customer`) + Sort | 15.699 | 55,4 ms |
| Sonra | Index Scan `orders_attention`, Sort yok | **43** | 0,36 ms |

Index 152 kB. "Önce" planı ilginç: planner `IN ('PENDING','FAILED')`'in `<> 'DELIVERED'`'ı gerektirdiğini ispatlayıp 05'teki partial index'i kullandı; ama 26.000 satır 15.625 sayfaya dağıldığı için fiilen tüm tabloyu okudu. **"Index kullanılıyor" ≠ "hızlı".**

`status = 'PENDING'` sorgusu da bu index'i **kullanır**, çünkü PENDING kümenin elemanıdır. FAILED'lar `Filter` ile atılır (`Rows Removed by Filter: 10`, 52 buffer). Yani ayrı bir PENDING index'i gereksizdir. Tersi doğru değil: PENDING index'i `IN (...)` sorgusunu karşılayamaz.

**2. Kupon kuralı**

```sql
CREATE UNIQUE INDEX CONCURRENTLY orders_coupon_once ON orders (customer_id, coupon_code)
    WHERE coupon_code IS NOT NULL AND status <> 'FAILED';
-- ERROR:  could not create unique index "orders_coupon_once"
-- DETAIL:  Key (customer_id, coupon_code)=(12194, KUPON1705) is duplicated.
```

Veride 8 mükerrer satır var ve geride `indisvalid = f` bir index kaldı. Sıra: `DROP INDEX CONCURRENTLY` → mükerrerleri `row_number()` ile bul → temizle → yeniden oluştur. Sonuç `indisvalid = t`, 328 kB.

Demo ilk kullanım dışındakilerde `coupon_code`'u NULL yapıyor. Gerçek hayatta bu bir **iş kararıdır** (indirim geri mi alınacak?), script'le sessizce yapılmaz. Ayrıca temizlikle index'in oluşması arasında yeni mükerrer gelebilir; o durumda hata alır, aynı adımları tekrarlarsın.

`coupon_code IS NOT NULL` tekillik için şart değil (NULL'lar zaten çakışmaz), ama index'i 1 milyon yerine ~10 bin girdide tutar.

</details>

---

**Sonraki ders:** 05 — GIN, GiST, BRIN, hash index: ne zaman hangisi (JSONB, full-text, zaman serisi)
