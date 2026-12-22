# Ders 09 — SQL performans anti-patternleri: OFFSET, kolonda fonksiyon, OR/IN, SELECT *, N+1

> ⏱️ Süre: ~30 dk (18 dk okuma + 12 dk demo)  
> 🎯 Hedef: Kod review'da "bu sorgu prod'da büyüyünce patlar" diyebilmek ve her birinin düzeltilmiş halini yazabilmek.

İlk 8 derste index'leri, planner'ı ve join'leri öğrendik. Bugünkü sorguların ortak noktası şu: **index var, ama sorgu onu kullanamayacak şekilde yazılmış.** Bunların hiçbiri test ortamında görünmez, hepsi veri büyüdükçe ortaya çıkar.

**Prod'da ne patlar?**

- Admin panelinde "son sayfa"ya tıklayan biri her tıkta 1 milyon satır okutuyor: ilk sayfa 0,1 ms, son sayfa 290 ms (soğuk cache'te 3,8 saniye). Bkz. 1.1.
- `WHERE created_at::date = ?` raporu 1,5 ms yerine 106 ms sürüyor. Expression index açmaya kalkınca da `IMMUTABLE` hatası alıyorsun (2.1).
- Arama kutusu "e-posta **veya** sipariş no" diye yazılmış, 1 ms yerine 824 ms (3.2).
- `(:status IS NULL OR status = :status)` sorgusu generic plana geçtiği gün 0,04 ms'den 200–300 ms'ye çıkıyor (3.4).
- Müşteri listesi ekranı 100 müşteri için 101 sorgu atıyor; pg_stat_statements'ta her biri masum görünüyor (4.2).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/09-sql-performans-anti-patternleri
psql -h localhost -U postgres -d dersler -f 01-setup.sql    # sonra sırayla 02 ... 06
```

`ders09.customers`: 100.000 satır. `ders09.orders`: 1.000.000 satır (261 MB), müşteri başına 10 sipariş, tabloya dağınık. `created_at` saniye hassasiyetinde ve **her değer iki satırda tekrar ediyor**; sıralamada eşitlik olunca ne olduğunu görmek için. `details` kolonu ~200 bayt, "SELECT * ile taşınan yük" rolünde.

Index'ler: `(created_at DESC, id DESC)`, `(customer_id, created_at DESC) INCLUDE (status, total)`, `status <> 'DONE'` için partial.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, 2 CPU, PostgreSQL 16.15, `shared_buffers=128MB`) gerçekten çalıştırılarak alındı; okunurluk için satırları kısalttım. Docker Hub'a erişim olmadığı için `postgres:17` imajını kullanamadım. Süreler tek ölçümdür, ikinci turda %10–30 oynayabilir; buffer sayıları neredeyse sabittir. Planlar sade kalsın diye paralellik kapalı.

---

## 1. OFFSET yerine keyset pagination (`02-offset-keyset.sql`)

### 1.1 OFFSET atladığı her satırı okur

`ORDER BY created_at DESC, id DESC LIMIT 20` ve index tam bu sırada:

| Sayfa | OFFSET | Index'ten okunan satır | Buffer | Süre |
|---|---|---|---|---|
| 1 | 0 | 20 | 6 | 0,11 ms |
| 501 | 10.000 | 10.020 | 376 | 3,4 ms |
| 50.000 (son) | 999.980 | **1.000.000** | **37.168** | 290 ms (ilk çalıştırmada 3.807 ms) |

```
 Limit (actual time=276.381..276.385 rows=20 loops=1)
   ->  Index Scan using orders_created_id_idx on orders (actual time=0.060..237.774 rows=1000000 loops=1)
         Buffers: shared hit=2266 read=34902
```

**Nasıl okunur?** `Limit` 20 satır döndürdü, ama altındaki düğüm `rows=1000000` üretti. OFFSET "atla" değil, **"oku ve çöpe at"** demek. Maliyet sayfa numarasıyla doğrusal artar. Sorunu genelde kullanıcılar değil, sayfaları sırayla gezen botlar, export job'ları ve "son sayfa" butonu yaratır.

### 1.2 Keyset (seek method)

Sayfa numarası yerine **bir önceki sayfanın son satırını** hatırla:

```sql
SELECT id, customer_id, status, total, created_at
FROM orders
WHERE (created_at, id) < (:son_created_at, :son_id)
ORDER BY created_at DESC, id DESC
LIMIT 20;
```

```
 Limit (actual time=0.005..0.009 rows=20 loops=1)
   ->  Index Scan using orders_created_id_idx on orders (actual rows=20 loops=1)
         Index Cond: (ROW(created_at, id) < ROW('2025-12-31 21:05:00+00', 21))
         Buffers: shared hit=4
 Execution Time: 0.033 ms
```

Son sayfa: 37.168 buffer yerine **4 buffer**. Hangi sayfada olursan ol maliyet aynı.

Keyset'in üç kuralı var:

1. **Sıralama benzersiz olmalı.** `created_at` tek başına yetmez, tie-breaker olarak `id` ekle. Demoda (C bölümü) sadece `created_at` ile imleç tutunca 2. satırın "ikizi" (`id=999998`, aynı saniye) hiçbir sayfaya gelmedi. **Sessiz veri kaybı**: hata yok, satır yok.
2. **Index sıralamayla birebir aynı olmalı:** `(created_at DESC, id DESC)`. Yönler karışıksa (`created_at DESC, id ASC`) satır karşılaştırması çalışmaz; ya yönleri eşitle ya da açık koşul yaz.
3. **Satır karşılaştırması kullan.** Aynı mantığı `created_at < X OR (created_at = X AND id < Y)` diye açık yazınca sonuç doğru, ama plan değişiyor (ortadaki bir sayfada, D bölümü):

| Yazım | Plan | Buffer | Süre |
|---|---|---|---|
| `(created_at, id) < (X, Y)` | `Index Cond`: tek aralık | 4 | 0,05 ms |
| `created_at < X OR (...)` | `Filter`, `Rows Removed by Filter: 500000` | 1.930 | 29 ms |

Planner OR'lu ifadeyi index aralığına çeviremedi: index'i baştan okuyup 500.000 satırı filtreyle eledi.

### 1.3 OFFSET'in ikinci sorunu: kayan veri

Kullanıcı 1. sayfadayken yeni bir sipariş gelirse her şey bir satır kayar (E bölümü):

```
sayfa 1 (OFFSET 0): 1000000, 999999, 999998, 999997, 999996
-- araya yeni sipariş girer
sayfa 2 (OFFSET 5): 999996, 999995, ...        ← 999996 iki kez görüldü
```

Silinen satır olursa tersi olur: bir satır hiç görünmez. Keyset'te imleç bir **değere** bağlı olduğu için ikisi de olmaz. Sonsuz kaydırma (infinite scroll), mobil API ve "tümünü dışa aktar" job'larında keyset bu yüzden tek doğru cevap.

### 1.4 "Toplam X sayfa" bedava değil

`SELECT count(*) FROM orders`: 1 M satırlık index-only scan, 2.752 buffer, **135 ms**. Bu, her sayfa isteğinde tekrar çalışıyor. Seçenekler:

- `LIMIT size + 1` iste: 21. satır geldiyse "sonraki sayfa var". Örnek projede böyle (`OrderListing.page`).
- Yaklaşık sayı yeterliyse `pg_class.reltuples` (filtresiz) ya da `EXPLAIN` tahmini.
- Spring Data'da `Page<T>` her seferinde count sorgusu atar. `Slice<T>` ya da `Window<T>` (Spring Data 3.1+ `ScrollPosition.keyset()`) atmaz.

**Keyset'in bedeli:** "Sayfa 37'ye atla" yapamazsın. Çoğu ürün buna ihtiyaç duymaz; duyuyorsa OFFSET'i makul bir üst sınırla (ör. ilk 100 sayfa) kısıtla.

---

## 2. Kolona fonksiyon uygulamak (`03-kolonda-fonksiyon.sql`)

Kural kısa: **index, kolonun kendisi üzerindedir.** `f(kolon) = sabit` yazınca index `f(kolon)` için bir şey bilmez. Sabiti dönüştür, kolonu çıplak bırak. (İngilizce kaynaklarda buna "sargable" koşul denir.)

### 2.1 Tarih filtreleri

Bir günün siparişleri (5.760 satır):

| Koşul | Plan | Buffer | Süre |
|---|---|---|---|
| `created_at::date = '2026-03-01'` | Index'in tamamı + Filter, 994.240 satır elendi | 3.849 | 106 ms |
| `date_trunc('day', created_at) = ...` | aynı | 3.849 | 133 ms |
| `extract(month ...) = 3 AND extract(year ...) = 2026` | aynı | 3.849 | 196 ms |
| `created_at >= '2026-03-01' AND created_at < '2026-03-02'` | `Index Cond` | **29** | **1,5 ms** |

**Nasıl okunur?** İlk üç planda index'in adı geçiyor ama koşul `Filter` satırında: index sadece "tabloyu sırayla okumak" için kullanıldı. Asıl göstergeler `Index Cond` satırının olmaması ve yüksek `Rows Removed by Filter`.

Aralığı **yarı açık** yaz: `>= başlangıç AND < bitiş`. `BETWEEN '00:00:00' AND '23:59:59'` son saniyenin mikrosaniyelerini kaçırır.

**"Expression index açarım" tuzağı:**

```
CREATE INDEX ON orders ((created_at::date));
ERROR:  functions in index expression must be marked IMMUTABLE
```

`timestamptz → date` dönüşümü **oturumun saat dilimine** bağlı. İstanbul'daki uygulama ile UTC'deki rapor aracı aynı satır için farklı gün görür. Saat dilimini sabitleyerek açılabilir (`((created_at AT TIME ZONE 'Europe/Istanbul')::date)`, 1,8 ms), ama sorgunun da harfi harfine aynı ifadeyi yazması gerekir ve tabloya bir index daha eklenmiş olur. Aralık sorgusu zaten aynı hızda çalışıyorken buna gerek yok.

💡 Gün sınırını **uygulamada** hesapla (`LocalDate.atStartOfDay(zone)`), DB oturumunun `TimeZone` ayarına bırakma. Örnek projede `DayRange`.

### 2.2 Diğer klasikler

| Anti-pattern | Buffer / süre | Düzeltilmiş | Buffer / süre |
|---|---|---|---|
| `lower(email) = '...'` (index `email` üzerinde) | Seq Scan, 1.030 / 30 ms | `lower(email)` üzerine unique index (Ders 04) ya da veriyi küçük harfle sakla | 4 / 0,04 ms |
| `id + 0 = 500000` | Seq Scan, 33.334 / 113 ms | `id = 500000` | 3 / 0,03 ms |
| `created_at + interval '7 days' > now() - '180 days'` | Seq Scan, 249 ms | `created_at > now() - '187 days'` | Bitmap, 6,7 ms |
| `coalesce(status, 'DONE') = 'FAILED'` (kolon `NOT NULL`) | 46.097 buffer, 86 ms | `status = 'FAILED'` | 5 buffer, **0,14 ms** |
| `id::text = '500000'` | 2.750 buffer, 105 ms | `id = '500000'` (tipsiz literal kolonun tipine çevrilir) | 4 buffer, 0,03 ms |

`coalesce` örneği özellikle sinsi: koşul `status = 'FAILED'` olunca `WHERE status <> 'DONE'` partial index'i devreye girdi. `coalesce` ile yazınca planner bu eşleşmeyi kuramadı. Bu kalıp genelde "null olabilir mi bilmiyorum, garanti olsun" refleksinden doğar.

Son satır Ders 08'deki tip uyuşmazlığının tekrarı: dönüşüm **kolona** uygulanırsa index ölür. Java'da `Long` kolona `String` ya da `BigDecimal` parametre geçmek aynı sonucu verir.

---

## 3. OR, IN ve "opsiyonel filtre" (`04-or-in-opsiyonel-filtre.sql`)

### 3.1 Aynı tabloda OR: çoğu zaman sorun yok

`customer_id = 4242 OR status = 'FAILED'`: iki koşulun da index'i var, planner `BitmapOr` ile birleştirdi (1.018 buffer, 7 ms). OR **kendi başına** kötü değil. Sorun, dallardan birinin index'i olmadığında ya da dallar farklı tablolarda olduğunda başlar.

### 3.2 İki tabloya yayılan OR

Arama kutusu: "e-posta ya da sipariş numarası":

```sql
SELECT o.id, o.status, c.email
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE c.email = 'Musteri4242@Ornek.com' OR o.id = 777777;
```

```
 Hash Join (actual time=84.322..823.448 rows=11 loops=1)
   Join Filter: ((c.email = '...') OR (o.id = 777777))
   Rows Removed by Join Filter: 999989
   ->  Seq Scan on orders o (actual rows=1000000 loops=1)
   ->  Hash ... Seq Scan on customers c (actual rows=100000 loops=1)
 Execution Time: 823.672 ms
```

Koşul iki tablonun kolonlarını birden kullandığı için hiçbir tabloya önceden uygulanamıyor. Önce 1 milyon satırlık join yapılıyor, sonra 11'i hariç hepsi atılıyor. Çözüm: her dal kendi index'ini kullansın.

```sql
SELECT ... WHERE c.email = '...'
UNION
SELECT ... WHERE o.id = 777777;
```

İki ayrı `Nested Loop`, 24 buffer, **1,1 ms** (750 kat). İki dal aynı satırı döndürebiliyorsa `UNION`, döndüremiyorsa `UNION ALL` (tekrar ayıklama maliyeti yok).

### 3.3 `IN (...)` ve `= ANY(array)`

Plan açısından aynı şey; PostgreSQL `IN (1,2,3)`'ü `= ANY('{1,2,3}')`'e çeviriyor. Fark izleme ve sürücü tarafında. 1'den 50'ye kadar farklı uzunlukta listeyle 50'şer sorgu:

```
    yazim     | farkli_sorgu | cagri
 = ANY(array) |            1 |    50
 IN (...)     |           50 |    50
```

pg_stat_statements'ta (PG17 dahil) her liste uzunluğu **ayrı sorgu**. Gerçek bir sistemde bu, yavaş sorgu listesinin aynı sorgunun yüzlerce kopyasıyla dolması demek (Ders 10). Hibernate `IN (:ids)` ile her uzunluk için ayrı SQL üretir; hem plan cache'i hem de sürücünün prepared statement cache'i şişer. Ayrıca JDBC'de tek sorguda en fazla 32.767 bind parametre olabilir; 40.000 id'lik `IN` listesi **hata** verir. `= ANY(?)` tek parametre, tek sorgu metni. PG18 IN listelerini pg_stat_statements'ta birleştiriyor, ama sürücü tarafındaki sorunlar orada da sürüyor.

Hibernate tarafında `hibernate.query.in_clause_parameter_padding=true` liste uzunluklarını 2'nin kuvvetlerine yuvarlayarak farklı sorgu sayısını azaltır.

### 3.4 "Opsiyonel filtre" kalıbı: `(? IS NULL OR kolon = ?)`

Spring Data `@Query` içinde çok yaygın:

```sql
WHERE (:status IS NULL OR o.status = :status)
  AND (:customerId IS NULL OR o.customerId = :customerId)
```

Tek sorgu, her filtre kombinasyonunu karşılıyor; pratik görünüyor. Ölçelim (`ara(NULL, 4242)`: sadece müşteri filtresi):

| Plan türü | Plan | Buffer | Süre |
|---|---|---|---|
| Custom (değerler biliniyor) | `Index Scan using orders_customer_idx`, `Index Cond: (customer_id = 4242)` | 13 | **0,04 ms** |
| Generic (`force_generic_plan`) | `Index Scan using orders_created_id_idx` + `Filter`, 999.990 satır elendi | 37.168 | **200–314 ms** |

**Neden?** Custom planda PostgreSQL değerleri görüyor: `NULL IS NULL` → doğru, dal katlanıyor, geriye `customer_id = 4242` kalıyor. Generic plan ise **her** değer için doğru olmak zorunda; `$2 IS NULL` olabilir, yani `customer_id` index'ine güvenemez. Elinde sıralamaya uyan index'i baştan okuyup filtrelemekten başka yol kalmaz.

**Dürüst not:** `plan_cache_mode = auto` (varsayılan) ile denediğim iki senaryoda (8 seçici çağrı; 6 filtresiz + 1 seçici) PostgreSQL hep custom plan seçti (`generic_plans = 0`). Yani bu kalıp her sistemde kendiliğinden patlamaz. Ama:

- Planlama maliyetini düşürmek için `plan_cache_mode = force_generic_plan` açan ekipler var; o gün bütün bu sorgular tam taramaya döner.
- Auto mod, generic planın maliyet **tahmini** custom planların ortalamasına yakın çıktığında generic'e geçer. Tahmin yanlışsa (Ders 07) seçim de yanlış olur ve sorgu "bazen" yavaşlar.
- Tek sorgu metni bütün kombinasyonlar için aynı sıralama ve index stratejisini zorlar; kombinasyon arttıkça planner'ın işi zorlaşır.

PG16+ ile generic planı değer vermeden görebilirsin: `EXPLAIN (GENERIC_PLAN) SELECT ... WHERE ($1::text IS NULL OR status = $1) ...`.

**Doğrusu:** sadece dolu filtreler için koşul üret. 2 filtre = en fazla 4 farklı sorgu metni, her birinin kendi planı olur. JPA'da `Specification` / Criteria API, jOOQ'da `DSL.noCondition()`, JdbcTemplate'te küçük bir builder (örnek projede `OrderSearch.sqlFor`). Değerler yine bind parametre, string birleştirme yok.

---

## 4. SELECT * ve N+1 (`05-select-star-n-plus-1.sql`)

### 4.1 SELECT *: covering index'i boşa harcamak

2.000 müşterinin sipariş özeti (20.000 satır):

| | Plan | Buffer | Süre | Taşınan veri |
|---|---|---|---|---|
| `SELECT customer_id, created_at, status, total` | **Index Only Scan** | 927 | 4,3 ms | 1,0 MB |
| `SELECT *` | Bitmap Heap Scan, 20.000 heap sayfası | 20.123 | 117 ms | 5,1 MB |

Index'e `INCLUDE (status, total)` koymuştuk (Ders 03), ama `SELECT *` `details` kolonunu da istediği için her satırda tabloya gitmek zorunda. Sipariş tabloda dağınık, 20.000 satır = 20.000 farklı sayfa. İstemci tarafında 200.000 satırla `psql` ölçümü: 100 ms'ye karşı 374 ms. Fark ağda ve sürücüde.

`SELECT *`'ın gizli maliyetleri:

- **Index-only scan imkânsız** hale gelir.
- **TOAST:** 2 KB'tan büyük `text`/`jsonb` kolonlar ayrı tabloda tutulur. Seçmezsen hiç okunmaz; `SELECT *` her satır için açar.
- **Hash/sort belleği:** Ders 08'de gördük; geniş satır `work_mem`'i taşırır.
- **Şema değişikliği:** Tabloya kolon eklenince sorgunun döndürdüğü şey sessizce değişir.

JPA'da entity çekmek `SELECT *`'tır. Liste ekranı ve raporda DTO/record projection kullan (Ders 19).

### 4.2 N+1: pg_stat_statements'ta masum görünür

"100 müşteri ve siparişleri": 1 müşteri sorgusu + müşteri başına 1 sipariş sorgusu.

```
                        sorgu                               | calls | toplam_ms | rows
 SELECT id, status, total FROM ders09.orders WHERE customer_id = $1 |   100 |      4.64 | 1000
 SELECT customer_id, id, status, total FROM orders WHERE customer_id = ANY(...) |     1 |      2.52 | 1000
```

**Nasıl okunur?** Sunucu tarafında fark küçük: 4,6 ms'ye karşı 2,5 ms. Tek tek bakınca her sorgu 0,05 ms; hiçbir "yavaş sorgu" alarmı çalmaz. N+1'i pg_stat_statements'ta **yüksek `calls` ve çok düşük ortalama süre** olarak ararsın, özellikle `calls` sayısı bir başka sorgunun `rows` sayısıyla örtüşüyorsa.

Asıl bedel round-trip'te. Örnek projedeki kodla 100 müşteri, aynı makinede (localhost, `SELECT 1` round-trip'i 0,08–0,17 ms):

| | Sorgu sayısı | Medyan süre |
|---|---|---|
| N+1 | 100 | 6,9–7,4 ms |
| `= ANY(?)` ile tek sorgu | 1 | 2,4–2,5 ms |

Localhost'ta bile 3 kat. Prod'da uygulama ile DB arasında tipik 0,5–1 ms round-trip varsa N+1'e **50–100 ms** eklenir (hesap, ölçmedim). Üstüne her sorgu bir bağlantıyı daha uzun tutar, HikariCP havuzu daha erken tükenir (Ders 18).

Çözümler:

- **JdbcTemplate:** id listesini topla, `WHERE customer_id = ANY(?)` ile tek sorgu, gruplamayı uygulamada yap.
- **JPA/Hibernate:** `JOIN FETCH` / `@EntityGraph` (tek koleksiyon için), `@BatchSize` ya da `hibernate.default_batch_fetch_size` (lazy yüklemeyi `IN` ile toplu yapar). Ayrıntı Ders 19.
- **Testte yakala:** Sorgu sayısını sayan bir test (örnek projede `StatementCounter`, prod projelerde datasource-proxy ya da Hibernate statistics). N+1, kod review'da görünmez ama sayaç testinde anında kırmızı olur.

### 4.3 Kısaca diğerleri

- **Var mı yok mu için `count(*)`:** `SELECT count(*) > 0` bütün eşleşmeleri sayar. `SELECT EXISTS (SELECT 1 ...)` ilk satırda durur.
- **`ORDER BY random() LIMIT 1`:** bütün tabloyu okuyup sıralar. `TABLESAMPLE SYSTEM` ya da rastgele id aralığı kullan.
- **Baştan joker `LIKE '%abc'`:** B-tree kullanamaz. `pg_trgm` GIN index (Ders 05).
- **`NOT IN (SELECT ...)`, `JOIN + DISTINCT`:** Ders 08, Bölüm 5.

---

## 5. Spring Boot tarafı (`examples/09-sql-performans-anti-patternleri`)

### 5.1 Keyset sayfalama endpoint'i

```java
public Page page(String cursor, int size) {
    List<OrderRow> rows = (cursor == null)
            ? jdbc.query(COLUMNS + ORDER, MAPPER, size + 1)
            : jdbc.query(KEYSET_SQL, MAPPER, Timestamp.from(c.createdAt()), c.id(), size + 1);
    // size+1 satır geldiyse sonraki sayfa var; imleç = sayfanın son satırı
}
```

- İmleç (`OrderCursor`) istemciye **opak** bir Base64 string olarak gider: `?cursor=MTc2...`. İstemci içini bilmez; sıralamayı değiştirmek API'yi kırmaz.
- İmleç **mikrosaniye** hassasiyetinde. `Instant`'ı milisaniyeye yuvarlarsan PostgreSQL'deki değerle eşitlik bozulur ve satır atlanır ya da tekrar eder. Test bunu kontrol ediyor.
- Spring Data JPA kullanıyorsan aynı şey hazır var: `Window<T> findFirst20ByOrderByCreatedAtDescIdDesc(ScrollPosition position)` ve `ScrollPosition.keyset()`.

### 5.2 Opsiyonel filtre: dinamik SQL

`OrderSearch.sqlFor(filter, params)` sadece dolu filtreler için `WHERE` parçası üretir. Değerler `NamedParameterJdbcTemplate` ile bind edilir. Test, dört filtre kombinasyonunda catch-all sorgusuyla **aynı sonucu** döndürdüğünü ve catch-all sorgusunun generic planının `orders_customer_idx`'i kullanamadığını doğruluyor.

> JDBC'de `EXPLAIN (GENERIC_PLAN) ... $1` çalışmaz: pgjdbc `$1`'i bağlanacak parametre sanıyor ve `bind message supplies 0 parameters` hatası veriyor (bizzat denedim). `Plans.genericPlan` bu yüzden aynı bağlantıda `PREPARE` + `SET plan_cache_mode = force_generic_plan` + `EXPLAIN EXECUTE` kullanıyor.

### 5.3 N+1 bekçisi

```java
StatementCounter counter = new StatementCounter(dataSource);
CustomerOrders orders = new CustomerOrders(new JdbcTemplate(counter.dataSource()));
orders.nPlusOne(ids);   // counter.count() == 50
orders.batched(ids);    // counter.count() == 1
```

`= ANY(?)` için JdbcTemplate'e `Long[]` geçmek yeterli; pgjdbc bunu `bigint[]` olarak bağlar.

### 5.4 Testler ve örnek projenin durumu (dürüst not)

`AntiPatternTest` (Testcontainers, `postgres:17`): keyset ile 40.000 satırın her birinin **tam bir kez** ve doğru sırada gezildiği, araya kayıt girince OFFSET'in satır tekrarladığı ama keyset'in tekrarlamadığı, keyset planında `Sort` olmadığı, gün aralığının `::date` ile aynı sayıyı verip index kullandığı, opsiyonel filtre ve N+1 sayaç testleri.

> ⚠️ `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı ve Docker Hub'ı engelliyor (403). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Ana sınıfları (`Ders09Application` hariç) Ubuntu paketlerindeki Spring JDBC **4.3** ve pgjdbc 42.7.2 ile derledim; testlerdeki 8 senaryoyu aynı veriyle küçük bir deneme programında PostgreSQL 16.15'e karşı koştum. Üç turda da hepsi geçti. Bu deneme `GENERIC_PLAN` sorununu da yakaladı ve `Plans` sınıfını ona göre düzelttim.
>
> Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 6. Prod kontrol listesi

- [ ] Liste/scroll endpoint'leri ve export job'ları keyset mi kullanıyor? OFFSET varsa üst sınırı var mı?
- [ ] Keyset sıralamasında benzersiz bir tie-breaker (`id`) var mı, index aynı kolonlar ve yönlerle mi tanımlı?
- [ ] Her sayfa isteği `count(*)` atıyor mu? (`Page` yerine `Slice`/`Window`)
- [ ] `WHERE` içinde kolona uygulanmış fonksiyon, cast ya da aritmetik var mı? (`::date`, `lower()`, `date_trunc`, `coalesce`)
- [ ] Gün/ay sınırları uygulamada, yarı açık aralık olarak mı hesaplanıyor?
- [ ] Farklı tablolara yayılan `OR` koşulu var mı?
- [ ] `(:x IS NULL OR kolon = :x)` kalıbı var mı? `plan_cache_mode` ne?
- [ ] Büyük id listeleri `IN (...)` yerine `= ANY(?)` ile mi gidiyor?
- [ ] Liste ekranları projection mı kullanıyor, entity/`SELECT *` mı?
- [ ] Kritik akışlarda sorgu sayısını doğrulayan bir test var mı (N+1 bekçisi)?
- [ ] pg_stat_statements'ta yüksek `calls` + düşük ortalama süreli sorgular düzenli inceleniyor mu?

---

## 7. Mini quiz

1. `Limit (rows=20)` altında `Index Scan (rows=500020)` görüyorsun. Sorguda büyük ihtimalle ne var, maliyet nasıl düşer?
2. Keyset imlecin sadece `created_at` ise ve aynı milisaniyede iki sipariş varsa ne olur? Hata alır mısın?
3. `WHERE created_at::date = :gun` için `CREATE INDEX ON orders ((created_at::date))` neden hata verir? Ne yazmalısın?
4. `(:status IS NULL OR status = :status)` sorgusu testte hep hızlı. Hangi koşulda prod'da tam taramaya döner?
5. pg_stat_statements'ta 0,04 ms ortalamalı bir sorgu var, `calls` sayısı günde 80 milyon. Bu bir sorun mu, nasıl anlarsın?

### Alıştırma

"Mart ayının yeni siparişleri" admin ekranında 201. sayfa (`06-alistirma-cozum.sql`, ÇÖZÜM satırına kadar):

```sql
SELECT * FROM orders
WHERE to_char(created_at, 'YYYY-MM') = '2026-03'
  AND coalesce(status, '') = 'NEW'
ORDER BY created_at DESC
LIMIT 20 OFFSET 4000;
```

1. Planı oku. Kaç ayrı anti-pattern sayabiliyorsun?
2. Sorguyu bu dersteki kurallarla yeniden yaz ve buffer sayısını karşılaştır.
3. Bu sıralama neden aslında **yanlış** sonuç da verebilir?

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. `OFFSET 500000`. Index 500.020 satır üretti, `Limit` ilk 500.000'ini attı. Keyset'e geç: önceki sayfanın son `(created_at, id)` değeriyle `WHERE (created_at, id) < (?, ?)`. Maliyet sayfa numarasından bağımsız hale gelir.
2. Hata almazsın; o anın ikinci satırı **sessizce kaybolur**. Sayfa sınırı iki eş satırın arasına denk gelirse, `created_at < imleç` koşulu ikincisini de dışarıda bırakır. Tie-breaker olarak `id` ekle, imleç `(created_at, id)` olsun.
3. `timestamptz → date` dönüşümü oturumun `TimeZone` ayarına bağlı, yani `IMMUTABLE` değil. Index'e gerek yok: `created_at >= :gunBaslangic AND created_at < :ertesiGunBaslangic`, sınırları uygulamada saat dilimiyle hesapla.
4. Generic plan kullanıldığında: `plan_cache_mode = force_generic_plan` açıksa ya da auto mod (aynı prepared statement'ın 5. çalıştırmasından sonra) generic planın tahmini maliyetini yeterince ucuz bulursa. Generic plan `$1 IS NULL` dalını katlayamaz, filtre index'lerini kullanamaz. Çözüm: dinamik SQL ile sadece dolu filtreleri yazmak.
5. Büyük ihtimalle N+1. Tek çağrı ucuz ama günlük toplam ~53 dakika sunucu süresi demek, round-trip'leriyle uygulama tarafındaki gerçek bedel daha büyük. `calls` sayısını, aynı akıştaki "ebeveyn" sorgunun `rows` sayısıyla karşılaştır. Oran 1:1 civarındaysa döngü içinde sorgu atılıyordur. Kodda ilgili döngüyü ya da lazy ilişkiyi bul.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>06-alistirma-cozum.sql</code>)</b></summary>

**1.** Beş anti-pattern:

- `to_char(created_at, ...)`: kolonda fonksiyon.
- `coalesce(status, '')`: `NOT NULL` kolonda gereksiz, partial index eşleşmesini bozuyor.
- `SELECT *`: `details` dahil her şey.
- `OFFSET 4000`.
- `ORDER BY created_at` tie-breaker'sız.

Plan: Seq Scan, 982.323 satır elendi, 17.677 satır top-N sort'a girdi, **33.337 buffer, 138 ms**.

**2.**

```sql
SELECT id, customer_id, status, total, created_at FROM orders
WHERE created_at >= '2026-03-01 00:00+03' AND created_at < '2026-04-01 00:00+03'
  AND status = 'NEW'
  AND (created_at, id) < (:son_created_at, :son_id)
ORDER BY created_at DESC, id DESC
LIMIT 20;
```

`Index Scan using orders_created_id_idx`, üç koşul da `Index Cond`'da, **10 buffer, 0,08 ms**. Yaklaşık 3.300 kat daha az sayfa.

Bonus: `status = 'NEW'` filtresi `Rows Removed by Filter: 180` gösteriyor. `CREATE INDEX ... (created_at DESC, id DESC) WHERE status = 'NEW'` ile bu satırlar da kalkıyor (yine 10 buffer, 0,06 ms). Burada `NEW` satırların %10'u olduğu için kazanç küçük; durum ne kadar nadirse partial index o kadar değerli. Sırf bu ekran için index eklemeden önce yazma maliyetini düşün (Ders 06).

**3.** `created_at` benzersiz değil (her değer iki satırda). Eşit satırların sırası **garanti değil**: aynı sorgu iki kez çalıştığında, ya da plan değişince, OFFSET sınırındaki satır bir sayfadan ötekine geçebilir. Kullanıcı bir siparişi iki kez görür, bir başkasını hiç görmez. `ORDER BY created_at DESC, id DESC` ile sıra deterministik olur.

</details>
