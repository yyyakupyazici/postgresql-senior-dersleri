# Ders 07 — Planner ve istatistikler: ANALYZE, statistics target, extended statistics

> ⏱️ Süre: ~30 dk (18 dk okuma + 12 dk demo)  
> 🎯 Hedef: `rows=` tahmininin nereden geldiğini **elle hesaplayabilmek**, yanlış tahminin sebebini bulmak ve doğru ilacı seçmek: ANALYZE mi, hedef artırmak mı, `CREATE STATISTICS` mi, yoksa index mi?

Ders 02'de "önce tahmin ile gerçeği karşılaştır" demiştik. Bugün o farkın **sebebini** buluyoruz. Planner sorguyu değil, sorgunun *kaç satır döndüreceği tahminini* optimize eder. Tahmin yanlışsa kusursuz hesapla yanlış planı seçer.

**Prod'da ne patlar?**

- Gece yüklemesinden hemen sonra çalışan mutabakat 7 ms yerine **14 saniye** sürer. Kod aynı, index var (Bölüm 2).
- `LIMIT 10` olan zararsız sorgu bütün tabloyu okur (3.3 ve 3.5).
- Deploy yok, veri aynı, plan "kendi kendine" değişir: autovacuum yeni bir örneklem almıştır (Alıştırma).
- Bakım job'ı "ANALYZE" diye log yazar ama aslında hiçbir şey yapmamıştır (Bölüm 4).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/07-planner-istatistikler-analyze
psql -h localhost -U postgres -d dersler -f 01-setup.sql    # sonra sırayla 02 ... 06
```

`ders07.orders`: 1.000.000 satır (20 ülke, 200 şehir; müşteri 1 siparişlerin %20'sini veriyor). `order_items`: 3.000.000 satır.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.15, `initdb` + `pg_ctl`, `shared_buffers=128MB`) gerçekten çalıştırılarak alındı; okunurluk için bazı satır ve kolonları kısalttım. Docker Hub'a erişim olmadığı için `postgres:17` imajını kullanamadım. ANALYZE **rastgele örneklem** aldığı için sende tahminler birkaç yüzde oynar, bu normal.
>
> Tablolarda `autovacuum_enabled = off` var: ANALYZE'ın ne zaman çalışacağına biz karar verelim diye. Prod'da yapma.

---

## 1. Tahmin nasıl hesaplanır? (`02-tahmin-nasil-hesaplanir.sql`)

`ANALYZE` tablonun tamamını okumaz. `300 × statistics target` satır örnekler (varsayılan hedef 100, yani **30.000 satır**; tablo 1 milyon da olsa 1 milyar da) ve kolon başına özet çıkarır:

| `pg_stats` kolonu | Ne işe yarar |
|---|---|
| `most_common_vals` / `most_common_freqs` (MCV) | En sık değerler ve oranları |
| `histogram_bounds` | MCV dışında kalanların eşit yoğunlukta dilimleri, **aralık** sorguları için |
| `n_distinct` | Farklı değer sayısı. Negatifse satır sayısına oran: `-1` = hepsi tekil |
| `correlation` | Fiziksel sıra ile değer sırası ne kadar uyumlu (index scan maliyeti, BRIN) |

Üç formül, günlük işin çoğunu açıklar:

**a) Değer MCV'de:** `oran × reltuples`

```
 CANCELLED | 0.0046333335 | 4633        →  EXPLAIN ... status = 'CANCELLED'  →  rows=4633
```

**b) Değer MCV'de değil:** `(1 − MCV toplamı) / (n_distinct − MCV sayısı) × reltuples`

`customer_id = 4243` için elle hesap **15,7**, planner **16**, gerçek 10. Çok iyi. Müşteri 1 ise MCV'de olduğu için `rows=200567`: aynı sorgu, iki farklı değer, iki farklı tahmin.

**c) Aralık:** histogram dilimleri. Bir haftalık aralıkta tahmin 39.329, gerçek 40.320.

**Bilgi yoksa sabit varsayım:**

| Koşul | Tahmin |
|---|---|
| `lower(email) = '...'` | 5.000 (satırların **%0,5**'i) |
| `total * 2 > 500` | 333.333 (satırların **%33**'ü) |

💡 Planda tam %0,5 ya da %33,3 görürsen planner *bilmiyor, uyduruyor* demektir. Bu sayıları tanımak çok vakit kazandırır.

---

## 2. Bayat istatistik: en sık görülen felaket (`03-bayat-istatistik.sql`)

`payments` ve `bank_lines` tablolarında 30 eski yükleme (tablo başına 300.000 satır) vardı, istatistik günceldi. Bu gecenin 10.000'er satırını (`import_id = 31`) ekledim ve mutabakatı hemen çalıştırdım:

```
 Nested Loop  (... rows=1 ...) (actual time=0.020..13731.017 rows=10000 loops=1)
   Join Filter: ((p.ref = b.ref) AND (p.amount = b.amount))
   Rows Removed by Join Filter: 99990000
   Buffers: shared hit=750075
   ->  Index Scan using payments_import_idx on payments p      (rows=1) (actual rows=10000 loops=1)
   ->  Index Scan using bank_lines_import_idx on bank_lines b  (rows=1) (actual rows=10000 loops=10000)
 Execution Time: 13733.810 ms
```

**Nasıl okunur?** Planner'ın bildiği bütün `import_id` değerleri 1–30 ve hepsi MCV listesinde. 31 listede yok, "geriye kalan oran" sıfır, tahmin en az değer olan **1**. "Bir satır × bir satır" için nested loop mantıklı. Gerçek ise 10.000 × 10.000 = **100 milyon karşılaştırma**.

`ANALYZE payments, bank_lines;` **99 ms** sürdü. Aynı sorgu:

```
 Hash Join  (... rows=1 ...) (actual rows=10000)      Buffers: shared hit=150
   ->  Index Scan ... bank_lines b  (rows=10116) (actual rows=10000)
   ->  Index Scan ... payments p    (rows=9920)  (actual rows=10000)
 Execution Time: 6.878 ms
```

**13.734 ms → 6,9 ms** (2.000 kat), buffer 750.075 → 150.

Dikkat: taramalar düzeldi ama join çıktısı hâlâ `rows=1`. Planner iki eşitlik koşulunu (`ref`, `amount`) bağımsız sayıp çarpıyor. Extended statistics **join koşulları için kullanılmaz**; bu sorgunun üstüne bir join daha gelirse sorun geri döner.

### 2.1 Autovacuum neden yetişmedi?

Eşik: `50 + %10 × satır sayısı`.

```
  relname   | degisen | esik
 bank_lines |   10000 | 30050
 payments   |   10000 | 30050
```

Yani bu yükleme autovacuum'u **tetiklemezdi**; en az üç gece yavaş mutabakat görürdün. Tablo büyüdükçe durum kötüleşir: 500 milyon satırda eşik 50 milyon değişikliktir. Üstelik autovacuum dakikada bir uyanır, job'ın ise commit'ten 10 ms sonra başlar.

İlaçlar, sırayla:

1. **Toplu yüklemeden sonra elle `ANALYZE`.** Her zaman.
2. Büyük ve büyüyen tabloda eşiği düşür: `ALTER TABLE payments SET (autovacuum_analyze_scale_factor = 0.02, autovacuum_analyze_threshold = 1000);`

### 2.2 ANALYZE transaction içinde çalışır

`VACUUM`'un aksine `ANALYZE` transaction'a girer, kendi eklediğin satırları görür ve istatistik **veriyle birlikte** commit olur:

```
BEGIN; INSERT ... import_id = 32 (10.000 satır)      →  rows=1
ANALYZE payments;                                    →  rows=10219
ROLLBACK;                                            →  rows=1
```

Böylece "veri var, istatistik yok" penceresi hiç açılmaz. Bedeli: `ShareUpdateExclusiveLock` commit'e kadar durur. SELECT ve INSERT/UPDATE/DELETE'i **engellemez**, ama aynı tabloda ikinci bir ANALYZE/VACUUM'u ve çoğu DDL'i bekletir. Bu yüzden transaction'ın **sonuna** koy. (Küçük istisna: `pg_class.reltuples` yerinde güncellenir, rollback ile geri gelmez.)

### 2.3 Dürüst karşı örnek

Aynı hatayı `orders` + `order_items` ile yaptım: 50.000 satır yerine 1 satır tahmini.

| | Plan | Buffer | Süre |
|---|---|---|---|
| Bayat istatistik | Nested Loop | **201.298** | **86 ms** |
| ANALYZE sonrası | Hash Join + 3,1 M satırlık Seq Scan | 20.725 | 514 ms |

Yanlış tahminli plan **daha hızlı** çıktı. İçteki aramanın iyi bir index'i vardı ve sayfalar RAM'deydi; planner ise `random_page_cost = 4` ile disk varsaydı. Demek ki: (1) tahmin hatası kendiliğinden yavaşlık değildir, felaket için içte index'siz bir eşleşme gerekir; (2) doğru istatistik doğru planı garantilemez, maliyet ayarları da gerçeğe uymalı (SSD'de `random_page_cost = 1.1` denenir, Ders 21).

---

## 3. Doğru ilacı seçmek

### 3.1 `default_statistics_target`: çarpık dağılımda kaçan orta boylar (`04-statistics-target.sql`)

300 orta boy tenant (2.000'er satır) ve 200.000 küçük tenant (2'şer satır). Varsayılan MCV listesi 100 kişilik, yani **200 orta boy tenant dışarıda**:

| Hedef | MCV | Listeye girmeyen tenant'ın tahmini | Gerçek | ANALYZE |
|---|---|---|---|---|
| 100 | 100 | **40** | 2.000 | 61 ms |
| 500 | 300 | **2.100** | 2.000 | 187 ms |

```sql
ALTER TABLE events ALTER COLUMN tenant_id SET STATISTICS 500;
ANALYZE events;                       -- bunsuz hiçbir şey değişmez
```

**Global artırma.** `default_statistics_target = 1000` ile `orders`'ın ANALYZE'ı 136 ms'den **1.187 ms**'ye çıktı; planlama da yavaşlar, çünkü listeler her planlamada taranır. Sadece sorunlu kolonda artır.

### 3.2 `n_distinct` yanlışsa

Aynı tabloda farklı tenant sayısı **200.300**. Örneklemden çıkan tahmin: hedef 100'de 19.503, hedef 500'de 78.715. Örneklemde bir kez görülen değerin gerçekte kaç kez geçtiğini bilmek zordur, o yüzden `n_distinct` büyük tabloda genelde **düşük** çıkar. Değeri biliyorsan söyle:

```sql
ALTER TABLE events ALTER COLUMN tenant_id SET (n_distinct = -0.2);   -- satırın %20'si; tablo büyüdükçe ölçeklenir
ANALYZE events;                                                      -- GROUP BY tahmini: 200.000
```

Bu örnekte süre değişmedi (170 ms). Kazanç, bu sonucun üzerine join kurulduğunda gelir.

### 3.3 Bağımlı kolonlar: `CREATE STATISTICS` (`05-extended-statistics.sql`)

`city050` her zaman `C05` ülkesinde. Planner bunu bilmez ve olasılıkları **çarpar**: 1/20 × 1/200.

| | Gerçek | İstatistiksiz | `dependencies` | `+ ndistinct, mcv` |
|---|---|---|---|---|
| `C05` + `city050` | 5.000 | **235** | 4.984 | 4.853 |
| `C05` + `city120` (imkânsız çift) | 0 | 235 | **4.984** ⚠️ | **1** |
| `GROUP BY country, city` | 200 | **4.000** | – | 200 |

Üç türün işi farklı:

- **`dependencies`**: "city belli ise country bellidir". Ucuz, küçük. Ama çiftin **gerçekten var olduğunu** kontrol etmez.
- **`ndistinct`**: `GROUP BY a, b` için grup sayısı.
- **`mcv`**: çiftlerin gerçek listesi. En doğru, en pahalı.

İmkânsız çift akademik bir detay değil. Kullanıcı arayüzde uyumsuz iki filtre seçti, `ORDER BY created_at LIMIT 10` var:

| İstatistik | Plan | Buffer | Süre |
|---|---|---|---|
| Yok | `orders_created_idx`'i baştan sona yürü, `Rows Removed by Filter: 1050000` | 17.755 | 155 ms |
| `dependencies` | Aynısı, planner artık **daha da emin** (cost 2018 → 96) | 17.755 | 146 ms |
| `mcv` | `orders_city_idx` → Sort | **5.007** | **6 ms** |

Mantık şu: "5.000 satır eşleşiyorsa, tarih sırasıyla yürürken ilk 10'a hemen rastlarım." Hiç eşleşme yoksa yürüyüş tablonun sonuna kadar sürer.

```sql
CREATE STATISTICS orders_geo_st (ndistinct, dependencies, mcv) ON country, city FROM orders;
ALTER STATISTICS orders_geo_st SET STATISTICS 300;   -- 200 çift var, hepsi sığsın (neden: Alıştırma)
ANALYZE orders;                                      -- CREATE tek başına etkisizdir
```

**Sınırları:** tek tablo içinde çalışır, join koşullarında kullanılmaz. `dependencies` sadece eşitlik/`IN` koşullarında işe yarar, aralıkta değil. Planner hangi kolonların bağımlı olduğunu kendi bulmaz, sen söylersin.

### 3.4 Expression istatistiği: index kurmadan (PG14+)

```sql
CREATE STATISTICS orders_month_st ON (date_trunc('month', created_at, 'UTC')) FROM orders;
```

`GROUP BY date_trunc('month', ...)` tahmini **1.050.000 grup → 7 grup**; "16 partition'a bölüp diske taşarım" planı (`Planned Partitions: 16`) ve JIT kayboldu. Süre burada değişmedi (363 → 364 ms), ama üstüne sort veya join gelen raporda fark büyür.

`lower(email)` için de tahmin %0,5'ten 1 satıra indi. Bu, aramayı **hızlandırmaz**: satıra ulaşmak için hâlâ index gerekir (Ders 04). Expression index'in de istatistiği vardır ve o da **index kurulduktan sonraki ilk ANALYZE'a kadar boştur**.

### 3.5 İstatistiğin çözemediği

```sql
SELECT id FROM orders WHERE status = 'NEW' ORDER BY created_at LIMIT 10;
```

Tahmin kusursuz (59.488), plan yine berbat: `Rows Removed by Filter: 990000`, 16.840 buffer, 106 ms. NEW siparişlerin hepsi tablonun **sonunda**, planner ise eşit dağıldıklarını varsayıyor. Filtre ile sıralama arasındaki ilişkiyi tutan istatistik türü yoktur. İlaç index: `(created_at) WHERE status = 'NEW'` → **3 buffer, 0,03 ms**.

### 3.6 Karar tablosu

| Belirti | İlaç |
|---|---|
| Tahmin 1, gerçek binlerce; yeni yüklenmiş veri | `ANALYZE`, sonra tablo bazlı autovacuum eşiği |
| Bazı değerlerde iyi, bazılarında 50 kat hatalı | O kolonda `SET STATISTICS` |
| `GROUP BY`/`DISTINCT` grup sayısı yanlış | `n_distinct` ya da extended `ndistinct` |
| Tek tek doğru, `AND` ile birlikte yanlış | `CREATE STATISTICS (mcv, ...)` |
| Tahmin tam %0,5 veya %33 | Expression istatistiği/index, ya da sorguyu yeniden yaz |
| Tahmin doğru, plan yine kötü | Index veya maliyet ayarı; istatistikle uğraşma |

---

## 4. Autovacuum'un hiç uğramadığı yerler (`06-gozden-kacanlar.sql`)

- **Temp tablo:** sadece senin oturumun görür, autovacuum analiz edemez. Doldurduktan sonra elle `ANALYZE`.
- **Partition'lı tablonun kendisi:** autovacuum yalnızca **partition'ları** analiz eder, ana tabloyu etmez. Demoda partition'lar analizliyken `GROUP BY level` tahmini **200** grup (sabit varsayım), `ANALYZE logs` sonrası **2**. Gece job'ına ekle (Ders 14).
- **Major upgrade:** PG17 ve öncesine `pg_upgrade` istatistikleri taşımaz. Trafiği açmadan önce `vacuumdb --all --analyze-in-stages`. PG18'e geçişte temel istatistikler taşınır, `CREATE STATISTICS` verileri taşınmaz.
- **Yetkisiz kullanıcı, sessiz başarısızlık:**

```
SET ROLE ders07_app;  ANALYZE orders;
WARNING:  permission denied to analyze "orders", skipping it
ANALYZE                                      ← komut "başarılı"
```

JDBC'de exception **gelmez**. Tablonun sahibi olmak (ya da PG17+'ta `GRANT MAINTAIN ON orders TO app`) gerekir.

Bayat tabloları bulan sorgu dosyanın D bölümünde: `n_mod_since_analyze / reltuples`.

---

## 5. Sık yapılan hatalar

- **`CREATE STATISTICS` ya da `SET STATISTICS` deyip ANALYZE'ı unutmak.** Demoda tahmin milim oynamadı.
- **İlk refleks olarak `enable_nestloop = off`.** Teşhis için harika, kalıcı çözüm olarak başka sorguları bozar.
- **Yanlış tahminin olduğu düğüme değil, yavaş düğüme bakmak.** Planı **içten dışa** oku: ilk sapan düğüm suçludur, üstündekiler kurbandır.
- **`rows`'u `loops` ile çarpıp karşılaştırmak.** İkisi de loop başınadır, doğrudan karşılaştır.
- **LIMIT altındaki düğümü "yanlış tahmin" saymak.** O düğüm yarıda kesildi, düşük `actual rows` normal.
- **Her kolon çiftine extended statistics kurmak.** ANALYZE'ı uzatır. Sadece ölçtüğün hatalar için.
- **`SELECT count(*)` yerine `reltuples` kullanıp kesin sanmak.** O da tahmindir (ama "yaklaşık kaç kayıt" için harika ve bedavadır).

---

## 6. Spring Boot tarafı (`examples/07-planner-istatistikler-analyze`)

### 6.1 Toplu yükleme + ANALYZE aynı transaction'da

```java
@Transactional
public void importLines(int importId, List<Line> payments, List<Line> bankLines) {
    insert(...payments);
    insert(...bankLines);
    statistics.analyze("payments");      // en sonda: kilit commit'e kadar sürer
    statistics.analyze("bank_lines");
}
```

Gecede birkaç büyük yükleme için doğru kalıp bu. Dakikada onlarca küçük import varsa yapma: import'lar ANALYZE kilidinde birbirini bekler. Orada tablo bazlı autovacuum eşiği yeterli.

JPA kullanıyorsan ANALYZE'dan önce `entityManager.flush()` çağır; yoksa satırlar henüz veritabanına gitmemiştir ve boşuna analiz edersin.

### 6.2 WARNING'i yutma

```java
st.execute("ANALYZE " + quoted);             // ad katalogdan, format('%I.%I') ile
SQLWarning warning = st.getWarnings();
if (warning != null) throw new IllegalStateException("ANALYZE atlandı: " + warning.getMessage());
```

`JdbcTemplate` varsayılan olarak bu uyarıyı sadece DEBUG seviyesinde loglar.

### 6.3 Flyway ve CI bekçisi

- Büyük veri taşıyan migration'ın (backfill, yeni expression index) **son satırı `ANALYZE tablo;`** olsun. Transaction içinde çalışır, `CONCURRENTLY` gibi özel ayar istemez.
- `PlanEstimates`, planı JSON olarak alıp düğüm başına `max(tahmin/gerçek, gerçek/tahmin)` oranını verir. Kritik 5–10 sorgu için testte "hata < 10" diyebilirsin. Test verisi gerçekçi **dağılımda** olmalı; üç satırlık fixture hiçbir şey yakalamaz.

### 6.4 "İlk 5 istek hızlı, sonra yavaş"

Çarpık dağılımda pgjdbc'nin sunucu taraflı prepared statement'ı generic plana geçebilir ve değere özel MCV bilgisini kaybedersin (Ders 02). İstatistik doğruyken sadece uygulamadan yavaşsa buna bak.

### 6.5 Örnek projenin durumu (dürüst not)

> ⚠️ `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı ve Docker Hub'ı engelliyor (403). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Bu kez kod yine de çalıştı: `TableStatistics`, `ReconciliationService` ve `PlanEstimates`'i Ubuntu paketlerindeki kütüphanelerle (Spring JDBC **4.3**, pgjdbc 42.7.2, Jackson 2.14; proje Spring Boot 3.5 kullanır) derleyip küçük bir deneme programıyla PostgreSQL 16.15'e karşı koştum. Migration SQL'leri ve testlerdeki senaryoların hepsi beklenen sonucu verdi, 5 ardışık koşuda da. Yeni import'ta tahmin hatası 2.000 kattan 1,01'e indi. Yetkisiz ANALYZE exception'a dönüştü.
>
> Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 7. Prod kontrol listesi

- [ ] Her toplu yükleme/backfill/`TRUNCATE + INSERT` sonrası `ANALYZE` var mı?
- [ ] 10 milyon satırı geçen tablolarda `autovacuum_analyze_scale_factor` düşürüldü mü?
- [ ] Partition'lı ana tablolar için zamanlanmış `ANALYZE` var mı?
- [ ] Temp tablo kullanan raporlarda doldurma sonrası `ANALYZE` var mı?
- [ ] ANALYZE çalıştıran kullanıcının yetkisi doğrulandı mı? (WARNING'i kontrol et)
- [ ] Major upgrade runbook'unda trafik öncesi ANALYZE adımı var mı?
- [ ] Her `CREATE STATISTICS` için: çift sayısı ≤ hedef mi, gerekçesi yazılı mı?
- [ ] Alarm: `n_mod_since_analyze / reltuples > %20` olan büyük tablolar

---

## 8. Mini quiz

1. `import_id = 31` için tahmin neden "ortalama yükleme kadar" (10.000) değil de 1 çıktı? `n_distinct` 1 milyon olan bir kolonda listede olmayan bir değer için yine 1 mi çıkardı?
2. Gece job'ı 10.000 satır ekliyor, tabloda 300.000 satır var. Autovacuum ANALYZE'ı kaçıncı gece tetikler? Tabloyu sen yönetiyorsan ne yaparsın?
3. `dependencies` istatistiği `country='C05' AND city='city120'` tahminini 235'ten 4.984'e çıkardı, yani kötüleştirdi. Neden? Hangi tür düzeltir?
4. Bir planda `WHERE attrs->>'region' = 'TR'` için tam %0,5 tahmin görüyorsun. Bu ne demek, iki çözüm say.
5. `WHERE status='NEW' ORDER BY created_at LIMIT 10` tahmini doğru ama yavaş. `SET STATISTICS 10000` işe yarar mı?

### Alıştırma

`devices` tablosu: 300.000 satır, 50 `vendor`, her vendor'ın 4 `model`'i (`V7-M2` sadece `V7`'de), `attrs` jsonb (`region`: %90 `TR`, %10 `DE`).

1. `07-alistirma-cozum.sql`'in "ÇÖZÜM" satırına kadarını çalıştır, üç sorgunun tahminlerini not et.
2. Index eklemeden, yalnızca istatistikle üçünü de düzelt.
3. `ANALYZE devices`'ı 8 kez üst üste çalıştır ve her seferinde `vendor='V7' AND model='V7-M2'` tahminine bak. Sabit mi? Değilse neden?

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. MCV listesi kolonun **bütün** farklı değerlerini içeriyordu ve oranların toplamı 1'di. Listede olmayana kalan pay sıfır, planner en az 1 satır der. Çok farklı değerli kolonda MCV dışına pay kalır: `(1 − toplam) / (n_distinct − MCV sayısı) × satır`. 1 milyon satırda 1 milyon farklı değer varsa o da yaklaşık 1 çıkar, ama bu kez **doğru** olduğu için.
2. Eşik 30.050. Üç gecede 30.000 değişiklik birikir ve yetmez; **dördüncü** gece tetiklenir. Yükleme transaction'ının sonuna `ANALYZE` koy, ek olarak tablo bazlı `scale_factor`'ı düşür.
3. `dependencies` yalnızca "city, country'yi belirler" bilgisini tutar ve ikinci koşulu bedava sayar; çiftin uyumlu olup olmadığına bakmaz. `mcv` gerçek çiftleri listelediği için düzeltir.
4. Planner o ifade hakkında hiçbir istatistiğe sahip değil, sabit varsayım kullanıyor. Çözümler: `CREATE STATISTICS ... ON (attrs->>'region')`, ya da seçici bir değer aranıyorsa expression index + ANALYZE. Üçüncü yol: sık sorgulanan alanı gerçek kolona çıkarmak (Ders 28).
5. Hayır. Satır **sayısı** zaten doğru; yanlış olan, bu satırların `created_at` sırasında eşit dağıldığı varsayımı. Partial index `(created_at) WHERE status = 'NEW'` gerekir.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>07-alistirma-cozum.sql</code>)</b></summary>

```sql
CREATE STATISTICS devices_vendor_model_st (ndistinct, dependencies, mcv) ON vendor, model FROM devices;
ALTER STATISTICS devices_vendor_model_st SET STATISTICS 300;
CREATE STATISTICS devices_region_st ON (attrs->>'region') FROM devices;
ANALYZE devices;
```

| Sorgu | Gerçek | Önce | Sonra |
|---|---|---|---|
| `vendor = 'V7' AND model = 'V7-M2'` | 1.500 | 30 | 1.553 |
| `attrs->>'region' = 'TR'` | 270.000 | 1.500 | 269.900 |
| `GROUP BY vendor, model` | 200 | 10.000 | 200 |

**3. sorunun cevabı, dersin en sinsi tuzağı.** `ALTER STATISTICS` satırı olmadan 8 ardışık ANALYZE:

```
 hedef_100:  {27, 1650, 30, 29, 30, 1650, 30, 30}
 hedef_300:  {1473, 1543, 1510, 1493, 1507, 1467, 1510, 1553}
```

200 farklı çift var, varsayılan hedefte liste 100 çift alıyor. Çiftler eşit sıklıkta olduğu için hangilerinin listeye gireceği **örnekleme şansına** kalıyor. Çiftin listede yoksa tahmin eski bağımsızlık varsayımına düşüyor; aynı nesnede `dependencies` olmasına rağmen, çünkü planner önce `mcv`'yi kullanıyor.

Prod'daki belirtisi: deploy yok, veri aynı, ama autovacuum her ANALYZE ettiğinde plan değişebiliyor. Kural: `mcv` kullanıyorsan `SELECT count(*) FROM (SELECT DISTINCT a, b FROM t) x` çıktısı hedefe sığsın. Sığmayacak kadar çoksa (üst sınır 10.000) `mcv`'yi çıkarıp sadece `dependencies` ile devam et.

Bu tuzağa dersi hazırlarken ben de düştüm: örnek projenin testi ilk hâliyle rastgele kırılabilirdi, `V2` migration'ına aynı satırı ekleyerek düzelttim.

</details>
