# Ders 05 — GIN, GiST, BRIN, hash index: ne zaman hangisi

> ⏱️ Süre: ~30 dk (18 dk okuma + 12 dk demo)  
> 🎯 Hedef: B-tree'nin cevaplayamadığı soruyu tanımak, doğru index türünü seçmek ve seçtiğin türün **yazma bedelini** ve **sessiz bozulma** şeklini bilmek.

B-tree tek bir şeyi çok iyi yapar: değerleri **sıralı** tutar. Sorun, sıralamanın işe yaramadığı sorularda başlar:

| Soru | Neden B-tree olmaz | Aday |
|---|---|---|
| Bu JSON şu çifti **içeriyor mu**? Metinde şu kelime **geçiyor mu**? | Bir satırda birden çok aranacak değer var | **GIN** |
| Bu aralık şununla **çakışıyor mu**? En **yakın** 5 kurye? | Aralıkların ve noktaların tek bir doğal sırası yok | **GiST** |
| 2 milyar satırlık, zaman sıralı tabloda son 1 saat | Olur, ama index onlarca GB | **BRIN** |
| Uzun bir token'a eşit mi? | Olur, ama index uzun anahtarı taşır | **hash** |

**Prod'da ne patlar?**

- JSONB'ye GIN atılır, kod `attrs->>'brand' = ?` yazar; index hiç kullanılmaz ama her INSERT bedelini öder.
- Sıralı log tablosunda harika çalışan BRIN, ilk "eski satırları temizle" işinden sonra tablonun yarısını okumaya başlar. `correlation` hâlâ 0,99 gösterir (Bölüm 4.3).
- "Oda müsait mi?" kontrolü Java'da yapılır, aynı oda iki kişiye satılır.

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/05-gin-gist-brin-hash
psql -h localhost -U postgres -d dersler -f 01-setup.sql     # sonra sırayla 02 → 07, 09
```

`ders05` şeması: 300.000 `product`, aynı 2 milyon satırı taşıyan `event_ordered` (zaman sıralı) ve `event_shuffled` (karışık), 500.000 `session`.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.15, `initdb` + `pg_ctl`, `wal_level=logical`, `track_io_timing=on`, `shared_buffers=128MB`) gerçekten çalıştırılarak alındı; okunurluk için bazı satırları kısalttım. `postgres:17` imajı ağ kısıtı nedeniyle indirilemedi. Sende süreler değişir, plan şekilleri benzer çıkar. `05`, `07`, `08`'deki `ERROR` satırları **bilerek** üretiliyor.

---

## 1. GIN: "içinde geçiyor mu?" (`02-gin-jsonb.sql`, `03-gin-metin.sql`)

Kitabın arkasındaki dizin gibidir: her **parça** (kelime, JSON anahtarı/değeri, trigram) için onu içeren satırların listesini tutar. Bir satır index'te onlarca girdi olabilir.

### 1.1 JSONB ve iki operator class

```sql
SELECT id FROM product WHERE attrs @> '{"brand":"marka42","color":"mavi"}';   -- 213 satır
```

| | Index'te okunan | Toplam buffer | Süre | Boyut |
|---|---|---|---|---|
| Index yok | – | 7.329 | 62,9 ms | – |
| `gin (attrs)` → `jsonb_ops` | 201 | 409 | 4,5 ms | 7,2 MB |
| `gin (attrs jsonb_path_ops)` | **35** | **243** | **1,0 ms** | **5,9 MB** |

`jsonb_ops` anahtarları ve değerleri **ayrı** saklar: `brand`, `color`, `marka42`, `mavi` listelerini çekip kesiştirir. `brand` listesi 300.000 satırın hepsidir. `jsonb_path_ops` ise `brand→marka42` yolunun hash'ini saklar, doğrudan dar listeye gider.

Bedeli: `jsonb_path_ops` anahtar varlığı operatörlerini (`?`, `?|`, `?&`) desteklemez. Sadece `@>` (ve jsonpath `@?`, `@@`) yapıyorsan onu seç.

### 1.2 Planı okumak

```
 Bitmap Heap Scan on product (cost=30.16..144.77 rows=30) (actual time=0.656..0.938 rows=213 loops=1)
   Recheck Cond: (attrs @> '{"brand": "marka42", "color": "mavi"}'::jsonb)
   Heap Blocks: exact=208
   ->  Bitmap Index Scan on product_attrs_path (actual rows=213)
         Buffers: shared hit=35
```

- GIN **her zaman** bitmap üretir: sıralı satır vermez (ORDER BY'ı karşılamaz) ve index-only scan yapamaz.
- `rows=30` tahmini, gerçek 213. 30 = 300.000 × %0,01: planner'ın JSONB içi istatistiği zayıf, bu seçicilik için tabana çarptı. Bu sorgu bir JOIN'e girerse yanlış plan riski buradan doğar (Ders 07).

### 1.3 Tuzak: `->>` GIN kullanmaz

```sql
WHERE attrs->>'brand' = 'marka42'          -- Seq Scan,  7.329 buffer, 67,8 ms  (iki GIN index varken!)
WHERE attrs @> '{"brand":"marka42"}'       -- GIN,         603 buffer,  3,4 ms  (aynı 623 satır)
```

Planner **operatöre** bakar; `->>` sonucu düz `text` eşitliğidir. Hep aynı tek alanı arıyorsan GIN yerine Ders 04'teki `((attrs->>'brand'))` B-tree index'i daha ucuzdur. `stock > 995` gibi **aralıklar** için de GIN değil, `(((attrs->>'stock')::int))` B-tree gerekir.

Seçici olmayan filtre de ayrı bir tuzak: `@> '{"color":"mavi"}'` planda GIN kullandı ama 99.872 satır için **7.329 sayfanın tamamını** okudu (97 ms). Index bu sorguda hiçbir sayfayı eleyemedi.

### 1.4 Full-text search

```sql
CREATE INDEX product_descr_fts ON product USING gin (to_tsvector('turkish', descr));

SELECT id FROM product
WHERE to_tsvector('turkish', descr) @@ websearch_to_tsquery('turkish', 'titanyum kablosuz');
```

1.507 ms → **0,37 ms** (7.329 → 33 buffer), index 1,7 MB. Index yokken bu kadar yavaş olmasının sebebi I/O değil: her satır için metni yeniden parçalıyor.

`turkish` konfigürasyonu kök bulur, `simple` bulmaz:

```
       turkish       |         simple         | turkish_bulur | simple_bulur     ← 'kargolar' içinde 'kargo' araması
---------------------+------------------------+---------------+--------------
 'hızlı':1 'kargo':2 | 'hızlı':1 'kargolar':2 | t             | f
```

⚠️ Tek argümanlı `to_tsvector(descr)` oturum ayarına bağlıdır: index ifadesiyle eşleşmez, Seq Scan olur. Dil adını iki tarafta da yaz.

### 1.5 `LIKE '%abc%'` → `pg_trgm`

```sql
CREATE INDEX product_name_trgm ON product USING gin (name gin_trgm_ops);
SELECT id, name FROM product WHERE name ILIKE '%52340%';      -- 199 ms → 0,10 ms, 7.329 → 12 buffer
```

Metin 3 karakterlik parçalara bölünür. İki bedel: index 15 MB (ad metni kısa olduğu hâlde) ve **3 karakterden kısa** aramada işe yaramaz: `'%a1%'` yine Seq Scan, 146 ms. Arama kutuna alt sınır koy.

---

## 2. GIN'in yazma bedeli (`04-gin-yazma.sql`)

Aynı 20.000 satırlık INSERT, PK'sız kopya tablolara:

| Tablo | WAL | Süre |
|---|---|---|
| Index yok | 4,4 MB | 20 ms |
| B-tree `(attrs->>'brand')` | 6,0 MB | 71 ms |
| GIN, `fastupdate = on` (varsayılan) | 10,4 MB | 80 ms |
| GIN, `fastupdate = off` | **47,6 MB** | **546 ms** |

`fastupdate` ucuz görünür çünkü işi **erteler**: yeni satırlar sırasız bir *pending list*'e yazılır. Borç sonra ödenir:

```
 n_pending_pages | n_pending_tuples
-----------------+------------------
             467 |            20000
```

Arama yapan her sorgu bu listeyi baştan sona okumak zorunda. Planner bunu maliyete katıp index'i bıraktı; liste boşaltılınca geri döndü:

```
 önce:   Seq Scan on w_gin_fast             Buffers: shared hit=489    4,2 ms
 SELECT gin_clean_pending_list('w_gin_fast_i');      -- 467 sayfa
 sonra:  Bitmap Index Scan on w_gin_fast_i  Buffers: shared hit=49     0,17 ms
```

Listeyi VACUUM/autoanalyze boşaltır, ya da boyut `gin_pending_list_limit`'i (4 MB) aşınca **o anda INSERT yapan şanssız istek**. Prod belirtisi: p50 iyi, p99'da periyodik INSERT sıçramaları. Seçenekler: autovacuum'u o tabloda sıklaştırmak, ya da sabit gecikme istiyorsan `fastupdate = off`.

> CDC notu: Debezium index değişikliklerini yayınlamaz, ama slot geri kalırsa diskte tutulan WAL'a GIN'in ürettiği WAL da dahildir (Ders 24–27).

---

## 3. GiST: çakışma ve yakınlık (`05-gist.sql`)

GiST ağacının her düğümü, altındakileri kapsayan bir "kutu" tutar; arama kutusu kesişmeyen dalları atlar.

### 3.1 Çift rezervasyonu veritabanında engelle

```sql
CREATE EXTENSION btree_gist;      -- room_id gibi skaler kolonları GiST'e sokmak için

ALTER TABLE booking ADD CONSTRAINT booking_no_overlap
    EXCLUDE USING gist (room_id WITH =, during WITH &&);
```

"Aynı oda **ve** kesişen aralık olan iki satır bulunamaz." UNIQUE'in genellemesi:

```
INSERT ... (42, '[05-10 12:00, 05-10 15:00)')
ERROR:  conflicting key value violates exclusion constraint "booking_no_overlap"
INSERT ... (42, '[05-10 11:00, 05-10 14:00)')   → INSERT 0 1     ← bitişik aralık geçer
```

`[)` (başlangıç dahil, bitiş hariç) kullan; `[]` ile 14:00'te çıkan ve 14:00'te giren çakışır.

Constraint'in index'i müsaitlik sorgusunu da hızlandırır: 3.042 → **5 buffer**, 47 ms → 0,05 ms. Boyutu 365.000 satır için 32 MB, heap'in (24 MB) kendisinden büyük.

**Eşzamanlılık:** 16 oturum aynı 10.000 aralığı aynı anda eklemeye çalıştı (`10-exclude-race.sql`):

```
 149984 ERROR:  conflicting key value violates exclusion constraint
     16 ERROR:  deadlock detected
 → tabloda 10000 satır, çakışan çift: 0
```

Kural hiç bozulmadı. Ama 16 deadlock'a dikkat: iki oturum satırını yazıp birbirinin sonucunu bekleyebiliyor. Uygulaman `40P01`'i **tekrar denemeli** (6.2).

> `EXCLUDE` canlı tabloya `CONCURRENTLY` eklenemez; `ADD CONSTRAINT` index kurulurken tabloyu kilitler. Tasarım aşamasında koy.

### 3.2 En yakın N (KNN)

```sql
SELECT id FROM courier ORDER BY pos <-> point(29.0, 41.0) LIMIT 5;
```

300.000 satırda 1.923 buffer / 55 ms → `CREATE INDEX ... USING gist (pos)` → **14 buffer / 0,19 ms**. Planda `Index Cond` değil `Order By:` görürsün. `LIMIT` olmadan kazanç kalmaz. (`point` düzlemde hesaplar; gerçek coğrafi mesafe için PostGIS.)

**GIN mi GiST mi?** Full-text ve trigram'da ikisi de çalışır. Okuma ağırlıklı → GIN. Benzerliğe göre sıralama (`ORDER BY name <-> 'telfon'`) veya aralık/geometri → GiST.

---

## 4. BRIN: dev, sıralı tablolar (`06-brin.sql`)

Satır başına değil, **sayfa aralığı** başına (varsayılan 128 sayfa = 1 MB) sadece min/max tutar. "Bu aralıkta olamaz" diyebildiği sayfaları atlar, kalanını okur.

### 4.1 Ölçüm: 2 milyon satırda 1 saat (720 satır)

| Index | Boyut | Buffer | Süre |
|---|---|---|---|
| Yok | – | 14.706 | 121,6 ms |
| B-tree `(ts)` | **43 MB** | 11 | 0,30 ms |
| BRIN, 128 sayfa | **24 kB** | 261 | 5,3 ms |
| BRIN, `pages_per_range = 16` | **48 kB** | 37 | 0,75 ms |

```
 Bitmap Heap Scan on event_ordered (actual rows=720)
   Rows Removed by Index Recheck: 3632      ← kaba eleme, satırlar tek tek yeniden kontrol edildi
   Heap Blocks: lossy=32                    ← "satırı" değil "sayfayı" biliyor
   ->  Bitmap Index Scan on eo_brin16 (actual rows=320)   ← satır değil, sayfa × 10
```

48 kB, B-tree'nin **1/900'ünden** küçük. B-tree hâlâ daha hızlı; BRIN'i hız için değil, devasa tabloda index boyutu ve yazma bedeli için seçersin.

### 4.2 Şart: fiziksel sıra

Aynı veri karışık yazılmışsa (`correlation = -0,004`) planner BRIN'i seçmedi. Zorladığımda 14.720 sayfanın **tamamını** okudu: her aralığın min/max'ı bütün zamanı kapsıyor.

### 4.3 Sessiz katil: eski sayfaya yeni satır

Rutin bir senaryo: satırların %1'ini sil, VACUUM boşluğu açsın, yeni satırlar (Mayıs) bu boşluklara yerleşsin. Mart'taki aynı 1 saat:

```
            buffer   Rows Removed by Index Recheck    süre
 önce           37                          3.632   0,77 ms
 sonra       7.629                      1.031.183    78 ms      ← correlation hâlâ 0,991 !
 REINDEX     7.573                      1.023.691    63 ms      ← çözmez, veri fiziksel olarak karıştı
```

Ocak sayfasına düşen **tek** bir Mayıs satırı, o aralığı "Ocak–Mayıs" yapar. Aradaki her sorgu o aralığı okumak zorundadır. `correlation` ortalamaya baktığı için bu durumu göstermez; **`Rows Removed by Index Recheck`'i izle**.

Çözümler, tercih sırasıyla:

1. Tabloyu gerçekten append-only tut: satır satır `DELETE` yerine **partition düşür** (Ders 13–14).
2. PG14+ `minmax_multi`: aralık başına birden çok min/max tutar, aykırı satıra dayanır.
   ```sql
   CREATE INDEX ... USING brin (ts timestamptz_minmax_multi_ops) WITH (pages_per_range = 16);
   ```
   Aynı bozulmuş tabloda **71 buffer / 0,91 ms**, 296 kB.

### 4.4 Yeni sayfalar kendiliğinden özetlenmez

Boş tabloya BRIN kurup 2 milyon satır bastım, autovacuum kapalı: **14.692 buffer** (tüm tablo). `brin_summarize_new_values('en_brin')` 919 aralık özetledi → **37 buffer**. Özetlenmemiş aralık her sorguda okunur ve bu, en çok sorguladığın **en yeni** veridir. `WITH (autosummarize = on)` ekle; işi autovacuum yapar, yani autovacuum'un çalışıyor olması gerekir.

---

## 5. Hash index ve karar tablosu (`07-hash.sql`)

Değerin 4 byte'lık hash'ini saklar. PG10'dan beri WAL'a yazılır, crash-safe ve replike olur.

| 500.000 satır | B-tree | Hash |
|---|---|---|
| 64 karakterlik `token` | 46 MB, 5 buffer | **16 MB**, 4 buffer |
| `bigint user_id` | **11 MB** | 16 MB |

Anahtar uzunsa hash küçük, kısaysa B-tree küçük. Okuma hızı fiilen aynı. Yapamadıkları: aralık, `ORDER BY`, index-only scan ve

```
ERROR:  access method "hash" does not support unique indexes
ERROR:  access method "hash" does not support multicolumn indexes
```

Token genelde tekil olmalı, yani UNIQUE B-tree zaten gerekir. Pratikte hash'in yeri dardır: **uzun, tekilliği gerekmeyen, sadece `=` ile aranan** kolon (URL, dış sistem anahtarı).

**Karar akışı:**

```
=, <, >, BETWEEN, ORDER BY, UNIQUE ───────────────→ B-tree (varsayılan)
   ├─ tablo dev + append-only + geniş zaman aralığı ─→ BRIN (pages_per_range'i ölçerek seç)
   └─ çok uzun anahtar + sadece "=" + tekil değil ───→ hash
JSONB @>, dizi @> / &&, full-text, LIKE '%x%' ────→ GIN
Aralık çakışması, EXCLUDE, en yakın N, geometri ──→ GiST
```

### Sık yapılan hatalar

- **JSONB kolonuna refleksle GIN.** Önce sorguya bak: tek alan eşitliğiyse expression B-tree.
- **`gin (attrs)` ve `gin (attrs jsonb_path_ops)`'u birlikte tutmak.** Yazma bedelini iki kez ödersin.
- **Sık güncellenen JSONB'ye GIN.** `attrs` içinde sayaç varsa her UPDATE non-HOT'tur ve index'i yazar. Sayacı ayrı kolona çıkar.
- **BRIN'i `device_id` gibi rastgele dağılmış kolona atmak** (`correlation = 0,004`).
- **BRIN'i nokta aramasında kullanmak.** Tek satır için en az bir aralık okunur.
- **EXPLAIN'de index adını görüp durmak.** GIN ve BRIN'de asıl bilgi buffer ve `Rows Removed by Index Recheck`'tedir.

---

## 6. Spring Boot tarafı (`examples/05-gin-gist-brin-hash`)

### 6.1 JSONB araması

JPQL'de `@>` yok; native query veya `JdbcTemplate` kullan.

```java
"SELECT id FROM product WHERE attrs @> CAST(? AS jsonb)"      // ✅ değer: Jackson ile üretilmiş JSON metni
"SELECT id FROM product WHERE attrs ?? ?"                     // '?' operatörü pgjdbc'de '??' yazılır
```

- `jsonb_exists(attrs, ?)` fonksiyonuna kaçma: `??` derdinden kurtarır ama **index'i kullanmaz** (planner operatöre bakar).
- JSON'u string birleştirerek üretme, `ObjectMapper` kullan.
- **Boş filtreyi reddet:** `attrs @> '{}'` her satırla eşleşir.

**`ORDER BY id LIMIT 20` tuzağı** (`09-generic-plan.sql`). Parametrenin değerini bilmeyen generic planda planner, seçiciliği %1 varsayıp "PK'yı sırayla gezerim, 20 satırı çabuk bulurum" der. Eşleşen satır yoksa tüm tabloyu gezer:

| Plan | Buffer | Süre |
|---|---|---|
| Custom (GIN + Sort) | 41 | 0,65 ms |
| Generic (PK taraması + Filter) | **8.283** | **108,6 ms** |
| Generic, `WITH hit AS MATERIALIZED (...)` ile | 287 | 3,8 ms |

Dürüst not: bu veride varsayılan `plan_cache_mode = auto`, 8 çalıştırmanın 8'inde custom planı seçti; kötü planı `force_generic_plan` ile ürettim. Risk, ayar zorlandığında ya da maliyetler tersine döndüğünde gerçekleşir. (Son satırda planner iki GIN index'ten büyük olanı, `jsonb_ops`'u seçti; tek index'in olsa buffer daha az olabilirdi.) Örnek projede `MATERIALIZED` kullandım; bedeli, çok satır eşleşen filtrede hepsini okumasıdır.

### 6.2 EXCLUDE hatasını iş diline çevir

```java
} catch (DataAccessException e) {
    String state = sqlState(e);                          // getMostSpecificCause() → SQLException
    if ("23P01".equals(state)) throw new RoomNotAvailableException(roomId, e);   // → HTTP 409
    if (!"40P01".equals(state) || attempt == MAX_ATTEMPTS) throw e;              // deadlock → tekrar dene
}
```

Bu metot açık bir `@Transactional` içinden çağrılmamalı: hata sonrası o transaction ölüdür, tekrar deneme de çalışmaz.

### 6.3 Arama kutusu ve Flyway

- Kullanıcı girdisindeki `%` ve `_` karakterlerini kaçır, en az 3 karakter iste. Spring Data'nın `findByNameContaining`'i ortasında arama yapar (`LIKE '%x%'`), yani trigram index'i olmadan Seq Scan'dir. `ContainingIgnoreCase` ise `upper(name) LIKE upper(?)` üretir; index'i `gin (upper(name) gin_trgm_ops)` olarak kurman gerekir (bu son cümleyi bu derste ölçmedim).
- `pg_trgm` ve `btree_gist` trusted extension'dır: PG13+'ta superuser gerekmez, veritabanında `CREATE` yetkisi yeter.
- GIN/BRIN `CREATE INDEX CONCURRENTLY` ile kurulur; GIN kurulumu için `maintenance_work_mem`'i oturumda yükselt.

### 6.4 Örnek projenin durumu (dürüst not)

> ⚠️ `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı (403) ve Docker Hub'ı engelliyor. Testlerin geçtiğini **iddia etmiyorum**.
> Yaptıklarım: (1) Flyway dosyalarındaki SQL'i PostgreSQL 16.15'te psql ile çalıştırdım, üç index de `indisvalid = t`. (2) Testlerin seed verisini yükleyip testlerdeki sorguları `\bind` ile parametreli çalıştırdım: JSONB araması GIN, ad araması trigram, 1 saatlik ortalama BRIN (34 buffer, index 24 kB) kullandı. (3) Java kaynakları derlenemedi, sadece sözdizimi kontrolünden geçti (10 dosya, 0 hata). pgjdbc'ye özgü `??` kaçışı ve SQLState çevirisi çalıştırılarak doğrulanmadı.
>
> Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 7. Prod kontrol listesi

- [ ] GIN'li JSONB kolonlarında sorgular gerçekten `@>` mi yazıyor, `->>` mi?
- [ ] `?` operatörü kullanılmıyorsa `jsonb_path_ops` seçildi mi?
- [ ] Yazma ağırlıklı GIN'lerde pending list ve INSERT p99 izleniyor mu? `fastupdate` kararı bilinçli mi?
- [ ] `to_tsvector` her yerde dil adıyla (iki argümanlı) mı çağrılıyor?
- [ ] "Çakışamaz" diyen her kuralın arkasında `EXCLUDE` var mı? Kod `23P01` ve `40P01`'i ayrı ele alıyor mu?
- [ ] BRIN'li tabloya eski sayfalara satır düşürecek DELETE/UPDATE işi var mı? Varsa partition ya da `minmax_multi`.
- [ ] BRIN'lerde `autosummarize = on` ve autovacuum açık mı?
- [ ] BRIN sorgularında `Rows Removed by Index Recheck` zamanla artıyor mu?

---

## 8. Mini quiz

1. `gin (attrs jsonb_path_ops)` var, `WHERE attrs->>'brand' = 'marka42'` Seq Scan yapıyor. İki farklı düzeltme söyle. Hangisini ne zaman seçersin?
2. GIN'li tabloda INSERT'ler genelde 1 ms, ama arada bir 200 ms. Ne oluyor olabilir, nasıl doğrularsın?
3. `correlation = 0,991` olan tabloda BRIN sorgusu tablonun yarısını okuyor. Nasıl olur? `REINDEX` neden çözmez?
4. `EXCLUDE` constraint varken Java'da "müsait mi?" sorgusu yapmak hâlâ anlamlı mı? Deadlock hatası geldiğinde ne yapmalısın?
5. 64 karakterlik session token için hash index 3 kat küçük. Yine de çoğu projede neden B-tree'de kalırsın?

### Alıştırma

1. **Cihaz ekranı:** `SELECT ts, val FROM event_ordered WHERE device_id = 42 AND ts >= '2026-03-01 00:00+03' AND ts < '2026-03-02 00:00+03'`. BRIN `(ts)` ile ve B-tree `(device_id, ts)` ile buffer, süre ve boyutu ölç. Saniyede 500 kez çalışan bir ekran için hangisini, günde 3 kez çalışan bir rapor için hangisini seçersin?
2. **Fiyat geçmişi:** Bir ürünün geçerlilik aralıkları çakışamaz, son fiyat açık uçlu. Tabloyu tasarla; "15 Temmuz'daki fiyat" sorgusunu ve "1 Ağustos'tan itibaren yeni fiyat" işlemini yaz.

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. (a) Sorguyu `attrs @> '{"brand":"marka42"}'` yap: farklı alan kombinasyonları aranıyorsa doğru yol, mevcut index yeter. (b) `((attrs->>'brand'))` expression B-tree: hep aynı tek alan aranıyorsa daha küçük, yazması ucuz, sıralama ve (cast ile) aralık da yapar.
2. Muhtemelen `fastupdate` pending list'i `gin_pending_list_limit`'i aşıyor ve o INSERT listeyi boşaltıyor. `gin_metapage_info(get_raw_page('index', 0))` ile `n_pending_pages`'i izle; sıçrama anında sıfırlanıyorsa sebep budur. Çözüm: daha sık VACUUM ya da `fastupdate = off`. (Checkpoint ve kilit bekleme de benzer belirti verir; önce ölç.)
3. `correlation` genel eğilimi ölçer. Her sayfa aralığına düşen tek bir aykırı satır min/max'ı genişletmeye yeter; satırların %1'i correlation'ı neredeyse oynatmaz. `REINDEX` min/max'ı aynı fiziksel veriden yeniden hesaplar, aykırı satır hâlâ oradadır. Veriyi fiziksel olarak sıralamak (`CLUSTER`, partition) ya da `minmax_multi` gerekir.
4. Evet, kullanıcıya müsait odaları göstermek için; ama garanti değildir, karar INSERT'te verilir. `40P01`'de transaction'ı baştan, sınırlı sayıda tekrar dene: ikinci denemede ya başarılı olur ya da net bir `23P01` alırsın.
5. Token tekil olmalı, hash index UNIQUE olamaz; zaten UNIQUE B-tree kuracaksan hash ikinci bir yük olur. Hash ayrıca aralık, sıralama ve index-only scan yapamaz.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>08-alistirma-cozum.sql</code>)</b></summary>

**1. Cihaz ekranı** (4 satır dönüyor)

| Index | Boyut | Buffer | Süre |
|---|---|---|---|
| BRIN `(ts)`, 16 sayfa | **48 kB** | 152 | 2,18 ms |
| B-tree `(device_id, ts)` | 60 MB | **7** | **0,06 ms** |

BRIN günü buldu ama `device_id`'yi bilmediği için 17.276 satırı okuyup attı. Saniyede 500 kez çalışan ekran için B-tree (saniyede 76.000 yerine 3.500 buffer). Günde 3 kez çalışan rapor için BRIN fazlasıyla yeter; 60 MB'lık index'i her INSERT'te beslemeye değmez. Tablo 2 milyar satır olsaydı B-tree kabaca 60 GB olurdu, karar daha da önem kazanır.

**2. Fiyat geçmişi**

```sql
CREATE TABLE price_history (
    product_id bigint        NOT NULL,
    price      numeric(12,2) NOT NULL,
    valid      tstzrange     NOT NULL CHECK (NOT isempty(valid)),
    CONSTRAINT price_no_overlap EXCLUDE USING gist (product_id WITH =, valid WITH &&)
);

SELECT price FROM price_history WHERE product_id = 1 AND valid @> timestamptz '2026-07-15';   -- 120.00

BEGIN;     -- önce kapat, sonra aç: ters sırada constraint hata verir
UPDATE price_history SET valid = tstzrange(lower(valid), '2026-08-01', '[)')
 WHERE product_id = 1 AND upper_inf(valid);
INSERT INTO price_history VALUES (1, 110, '[2026-08-01,)');
COMMIT;
```

```
 product_id | price  |                        valid
------------+--------+-----------------------------------------------------
          1 | 100.00 | ["2026-01-01 00:00:00+03","2026-06-01 00:00:00+03")
          1 | 120.00 | ["2026-06-01 00:00:00+03","2026-08-01 00:00:00+03")
          1 | 110.00 | ["2026-08-01 00:00:00+03",)
```

`CHECK (NOT isempty(valid))` önemli: boş aralık hiçbir şeyle çakışmaz, constraint'i sessizce deler.

JPA kullanıyorsan dikkat: Hibernate flush sırasında INSERT'leri UPDATE'lerden **önce** gönderir. İki adım arasında `flush()` çağır ya da constraint'i `DEFERRABLE INITIALLY DEFERRED` yap.

</details>

---

**Sonraki ders:** 06 — Index bakımı: bloat, CREATE/REINDEX CONCURRENTLY, kullanılmayan ve duplicate index tespiti
