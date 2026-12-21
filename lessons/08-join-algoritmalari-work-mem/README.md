# Ders 08 — Join algoritmaları (nested loop, hash, merge) ve work_mem

> ⏱️ Süre: ~30 dk (18 dk okuma + 12 dk demo)  
> 🎯 Hedef: Bir plandaki join'e bakıp "bu algoritma burada doğru mu?" diyebilmek, diske taşmayı planda görmek ve `work_mem`'i sunucuyu devirmeden ayarlamak.

Ders 07'de planner'ın **kaç satır** beklediğini konuştuk. Bugün o sayının ilk kurbanına bakıyoruz: join algoritması. PostgreSQL'de üç tane var ve üçü de doğru yerde mükemmel, yanlış yerde felaket.

**Prod'da ne patlar?**

- `NOT IN` içeren temizlik job'ı test ortamında 1 saniye, prod'da **bitmiyor** (Bölüm 5.1).
- Rapor için `work_mem` düşük kalınca planner başka bir yola sapıyor: 1,4 saniye yerine 7,4 saniye (4.2).
- Birisi `work_mem`'i globalde 256 MB yapıyor, yoğun saatte OOM killer PostgreSQL'i öldürüyor (4.4).
- Müşteri detay ekranı 0,2 ms yerine 265 ms, çünkü foreign key'in index'i yok (1.2).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/08-join-algoritmalari-work-mem
psql -h localhost -U postgres -d dersler -f 01-setup.sql    # sonra sırayla 02 ... 06
```

`ders08.customers`: 200.000 satır. `orders`: 2.000.000 satır, müşteri başına 10 sipariş, tabloya **dağınık**. `payments`: 1.900.000 satır (siparişlerin %95'i), `order_id`'de bilerek index yok.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, 2 CPU, PostgreSQL 16.15, `shared_buffers=128MB`) gerçekten çalıştırılarak alındı; okunurluk için bazı satır ve kolonları kısalttım. Docker Hub'a erişim olmadığı için `postgres:17` imajını kullanamadım. Süreler tek ölçümdür, ikinci turumda çoğu %10–30, bazı kısa sorgular %60 oynadı (küçük farklara anlam yükleme); buffer sayıları ise neredeyse sabittir. Planlar sade kalsın diye paralellik kapalı (4.3 hariç).

### Üç algoritma tek tabloda

| | Nested loop | Hash join | Merge join |
|---|---|---|---|
| Nasıl çalışır | Dıştaki her satır için içi ara | Küçük tarafı bellekte hash'le, büyüğü tara | İki sıralı listeyi fermuar gibi birleştir |
| Evinde olduğu yer | Dış taraf az satır + içte iyi index | İki taraftan çok satır, sıra yok | İkisi de zaten sıralı (index) ya da çıktı sıralı isteniyor |
| Bellek | Yok denecek kadar az | Küçük tarafın tamamı | Sort gerekirse `work_mem` |
| Koşul | **Her koşul** (`<`, `BETWEEN`, ...) | Sadece `=` | Pratikte `=` |
| İlk satır | Hemen | Hash bitince | Index'ten geliyorsa hemen |
| Felaketi | Dış taraf sanılandan çok büyük | Diske taşma, bellek | Dağınık tabloda index sırasıyla okuma |

---

## 1. Nested loop (`02-nested-loop.sql`)

### 1.1 Ne zaman iyi, ne zaman kötü

10 müşterinin siparişleri:

```
 Nested Loop  (actual rows=100 loops=1)      Buffers: 137      Execution Time: 0.827 ms
   ->  Index Scan using customers_pkey on customers c   (actual rows=10 loops=1)
   ->  Bitmap Heap Scan on orders o                     (actual time=0.009..0.072 rows=10 loops=10)
```

**Nasıl okunur?** İçteki düğümde `loops=10`: arama 10 kez yapıldı. `rows` ve `time` **tur başınadır**; toplam için `loops` ile çarp.

Aynı sorgu 50.000 müşteriyle, planner'ın seçimi ve zorladığım alternatif:

| Plan | Buffer | Süre |
|---|---|---|
| Hash Join (planner) | 33.318 | 738 ms |
| Nested Loop (`enable_hashjoin = off`) | **650.542** | 2.058 ms |

Nested loop 20 kat fazla sayfaya dokundu. Bu sayfalar işletim sistemi cache'indeydi; gerçek diskten gelselerdi fark 3 katla kalmazdı.

### 1.2 İçteki index yoksa

Tek müşterinin ödemeleri (10 satır):

| `payments.order_id` | Plan | Buffer | Süre |
|---|---|---|---|
| Index yok | Hash Join + 1,9 M satırlık Seq Scan | 12.115 | 265 ms |
| Index var | Nested Loop | **53** | **0,17 ms** |

⚠️ **PostgreSQL foreign key için index oluşturmaz.** Primary key'e ve unique constraint'e oluşturur, FK'nin referans veren tarafına oluşturmaz. Üstelik ebeveyni silerken de çocuk tablo her satır için taranır. Eksikleri bulan sorgu `06-anti-patternler.sql` F bölümünde.

### 1.3 Memoize: nested loop'un önbelleği (PG14+)

100.000 tıklama ama sadece 500 farklı müşteri. Aynı anahtarı tekrar tekrar aramak yerine sonuç hatırlanır:

```
 ->  Memoize  (actual rows=1 loops=100000)
       Cache Key: k.customer_id
       Hits: 99500  Misses: 500  Evictions: 0  Memory Usage: 63kB
```

Memoize'lı 2.576 buffer / 31 ms, onsuz nested loop 400.576 buffer / 91 ms. `Evictions` yüksekse önbellek sığmıyor demektir.

### 1.4 Eşitlik yoksa seçenek de yok

`JOIN ... ON a.id < b.id` için planner'ın elinde sadece nested loop var. 200.000 × 200.000'de tahmini **13 milyar** satır. Tarih aralığı eşleştirmelerinde (kur tablosu, tarife geçerliliği) bu yüzden mutlaka ek bir eşitlik koşulu ya da GiST range index'i ara (Ders 05).

---

## 2. Hash join: bucket, batch ve diske taşma (`03-hash-join.sql`)

Küçük taraf (**build**) belleğe hash'lenir, büyük taraf (**probe**) taranıp eşleştirilir. Bellek bütçesi `work_mem × hash_mem_multiplier` (PG15+ varsayılanı 2,0). Yani `work_mem = 4MB` iken hash **8 MB** kullanabilir.

2 M sipariş × 200 K müşteri:

```
-- work_mem = 4MB
 Hash Join   Buffers: ... temp read=4929 written=4929
   ->  Hash
         Buckets: 131072  Batches: 2  Memory Usage: 6497kB      ← sığmadı, 2 parça

-- work_mem = 32MB
   ->  Hash
         Buckets: 262144  Batches: 1  Memory Usage: 12986kB     ← tamamı bellekte
```

**Nasıl okunur?**

- `Batches: 1` → her şey bellekte.
- `Batches: 2+` → hem küçük hem büyük taraf parçalara bölünüp **temp dosyaya** yazıldı. `temp read/written` 8 KB'lık sayfadır: burada 4.929 × 8 KB ≈ 39 MB yazıldı, sonra geri okundu.
- `Memory Usage: 12986kB` → tek batch için gereken bellek. `work_mem`'i tahminle değil bu sayıyla seç.

**Süre: 1.590 ms → 1.503 ms.** Bu gürültü: ikinci turda sonuç tersine döndü (1.480 → 1.549 ms). Temp dosyalar bende RAM'de (sayfa cache'inde) kaldı. "Batch gördüm, hemen `work_mem` artırayım" refleksi burada boşa giderdi; diski meşgul bir sunucuda ise fark büyür. Önce ölç.

### 2.1 `SELECT *` hash tablosunu şişirir

Hash tablosu, üst düğümlerin ihtiyaç duyduğu **bütün kolonları** taşır. Aynı join, aynı 509.759 satır, `work_mem = 32MB`:

| İstenen | Bellek | Batch | Temp yazılan |
|---|---|---|---|
| Sadece `o.id` | 24 MB | 1 | 0 |
| Satırın tamamı | 46 MB (batch başına) | 2 | 8.103 sayfa (63 MB) |

JPA entity'si çekmek de budur. Raporda projection kullan (Ders 19).

### 2.2 Yanlış tahminin izi: `originally`

`WHERE length(c.city) > 1` koşulu her satırda doğru, ama planner bilmiyor ve %33 varsayıyor (Ders 07):

```
 ->  Hash  (rows=66667) (actual rows=200000)
       Buckets: 131072 (originally 131072)  Batches: 2 (originally 1)  Memory Usage: 7169kB
```

`originally` kelimesini gördüğün an teşhis bellidir: PostgreSQL yolda fikrini değiştirmek zorunda kaldı. Önce **tahmini** düzelt, `work_mem`'e sonra bak.

---

## 3. Merge join (`04-merge-join.sql`)

Siparişler ve ödemelerin tamamı. İki taraf da index'ten sıralı geliyor, sort gerekmiyor:

| Plan (`work_mem = 4MB`) | Temp | Süre |
|---|---|---|
| Merge Join (planner) | 0 | **1.098 ms** |
| Hash Join (merge kapalı) | 14.251 sayfa, 16 batch | 1.744 ms |

Merge'in ikinci gücü erken durabilmesi. `ORDER BY o.id LIMIT 1000` eklenince 18 buffer, **0,6 ms**.

**Karşı örnek.** Merge'i `orders.customer_id` üzerinden zorladım. Index sıralı, ama satırlar tabloda dağınık; her satır için ayrı sayfaya gidildi:

```
 Merge Join   Buffers: shared hit=6 read=2004492      Execution Time: 6896 ms
```

Aynı işin hash join'i 1.590 ms. "Index kullanıyor" iyi plan demek değildir. Merge join'in gerçekten ucuz olması için ya index-only scan ya da fiziksel sıranın uyumlu olması (`pg_stats.correlation` ±1'e yakın) gerekir.

---

## 4. work_mem (`05-work-mem.sql`)

### 4.1 Sort üç farklı şekilde çalışır

510 bin satırı `total`'a göre sıralama:

| Durum | `Sort Method` | Süre |
|---|---|---|
| `work_mem = 4MB` | `external merge  Disk: 12480kB` | 369 ms |
| `work_mem = 64MB` | `quicksort  Memory: 32201kB` | 274 ms |
| `4MB` + `LIMIT 20` | `top-N heapsort  Memory: 25kB` | 110 ms |

💡 Diskte 12 MB tutan sort, bellekte **32 MB** istedi. Diskteki biçim daha sıkışıktır; `Disk: 12MB` görüp `work_mem = 16MB` yaparsan yine taşar. Kabaca 2,5–3 katını dene, sonra planı tekrar oku.

### 4.2 work_mem sadece hızı değil, planı da değiştirir

`SELECT customer_id, count(*), sum(total) FROM orders GROUP BY customer_id` (200.000 grup):

| | Plan | Cost | Süre |
|---|---|---|---|
| 4 MB, planner'ın seçimi | Index sırasıyla GroupAggregate, 2,0 M buffer | 187.865 | **7.438 ms** |
| 4 MB, zorla HashAggregate | `Batches: 41  Disk Usage: 64576kB` | 207.954 | 1.507 ms |
| 64 MB | HashAggregate, `Batches: 1  Memory: 90129kB` | 70.297 | **1.382 ms** |

Dersin en öğretici satırları bunlar. Diske taşmanın kendisi neredeyse bedavaydı (1.507'ye karşı 1.382 ms). Asıl zarar, planner'ın taşmadan **kaçmak için** 2 milyon rastgele sayfa okuyan plana sapması. Yani planda hiç `temp` görmesen bile sorun düşük `work_mem` olabilir. Teşhis: oturumda `SET work_mem = '64MB'` deyip planın değişip değişmediğine bak.

### 4.3 Bütçe sorgu başına değil, **düğüm başına**

Join + GROUP BY + ORDER BY, `work_mem = 64MB`:

```
 Sort            quicksort  Memory: 18645kB
 HashAggregate   Batches: 1 Memory Usage: 98321kB      ← 64 MB'ı aştı: hash bütçesi 128 MB
 Hash            Batches: 1 Memory Usage: 12986kB
```

Tek bağlantı, tek sorgu: düğümlerin toplamı **~127 MB**. Paralel sorguda ayrıca süreç sayısıyla çarpılır: 4 MB'ta 2 batch'e bölünen hash, 2 worker ile (3 süreç × 8 MB ortak bütçe) 13 MB'a çıkıp `Batches: 1` oldu, süre 713 ms'ye indi.

### 4.4 Nasıl ayarlanır?

En kötü durum hesabı:

```
aktif bağlantı × sorgudaki sort/hash düğümü × work_mem × (hash ise 2) × süreç sayısı
```

100 aktif bağlantı × 2 hash düğümü × 64 MB × 2 = **25 GB**, `shared_buffers` hariç. Bu bellek önceden ayrılmaz, ihtiyaç oldukça alınır; o yüzden testte hiç görünmez, yoğun günde patlar.

Katmanlı yaklaşım:

1. **Global düşük:** 4–16 MB. OLTP sorgusu zaten az satır işler.
2. **Rapor kullanıcısı yüksek:** `ALTER ROLE rapor SET work_mem = '64MB';` ve o rol için küçük bağlantı havuzu.
3. **Tek ağır sorgu:** transaction içinde `SET LOCAL work_mem = '128MB';`
4. **Görünürlük:** `log_temp_files = '10MB'` taşan sorguyu loglar; `pg_stat_database.temp_bytes` toplamı verir (benim iki tur denememin toplamı 123 dosya, 813 MB). Sorgu bazında `pg_stat_statements.temp_blks_written` (Ders 10).
5. **Emniyet kemeri:** `temp_file_limit` ile süreç başına temp sınırı; kaçak sorgu diski doldurmasın.

---

## 5. Sık yapılan hatalar (`06-anti-patternler.sql`)

### 5.1 `NOT IN (SELECT ...)`: uçurum

Ödemesi olmayan siparişler:

| Yazım | Plan | Süre |
|---|---|---|
| `NOT EXISTS` | Merge Anti Join | **685 ms** |
| `NOT IN`, `work_mem = 256MB` | `hashed SubPlan` | 1.610 ms |
| `NOT IN`, `work_mem = 4MB` | `SubPlan` + `Materialize` | sadece **200** sipariş için 2.987 ms |

`NOT IN` anti join'e çevrilmez. Alt sorgu bellek bütçesine sığarsa hash'lenir, sığmazsa **her satır için baştan taranır**. 2 milyon siparişin tamamı için kabaca 2 milyon × ~90 ms ≈ **2 gün** (hesap; çalıştırıp beklemedim, planner cost'u 52 milyar). Test verisi küçükken hash'lendiği için kimse fark etmez; tablo büyüyüp eşiği geçtiği gün job bitmez olur.

İkinci tuzak, sessiz yanlış sonuç: alt sorguda tek bir `NULL` varsa `NOT IN` **hiç satır döndürmez**. Demoda `NOT IN` → 0, `NOT EXISTS` → 2.

### 5.2 `JOIN` + `DISTINCT` yerine `EXISTS`

"Siparişi olan VIP müşteriler": `JOIN ... DISTINCT` önce 20.000 satır üretip 2.000'e indiriyor (44 ms), `EXISTS` ilk eşleşmede duruyor (`Nested Loop Semi Join`, içte `rows=1`, 22 ms). Kodda `DISTINCT` gördüğünde "bu neden çoğaldı?" diye sor.

### 5.3 Tip uyuşmazlığı

`bigint` kolonu `numeric` değerle eşleştirmek: 14.962 buffer / 363 ms. Aynı sorgu `bigint` ile: 7 buffer / **0,03 ms**. Planda `(o.customer_id)::numeric` gibi bir cast ararsın. Java karşılığı: `Long` kolona `BigDecimal` parametre geçmek.

### 5.4 `LEFT JOIN`'i `WHERE` ile bozmak

Ödenmemiş 10 siparişi olan müşteri: `WHERE p.amount >= 0` → **0 satır**, aynı koşul `ON`'da → **10 satır**. Planda `Nested Loop Left Join` yerine `Nested Loop` görürsün; PostgreSQL sorguyu sessizce inner join'e çevirmiştir.

### 5.5 Diğerleri

- **`ON a.x = b.x OR a.y = b.y`**: hash/merge devre dışı. Demoda iki index sayesinde kurtardı (800.441 buffer, 495 ms); index olmasa kartezyen çarpım. Mümkünse iki sorgu + `UNION`.
- **`enable_nestloop = off`'u kalıcı yapmak.** Teşhis aracıdır, çözüm değil.
- **Hash join görünce "index kullanmıyor" diye panik.** Tablonun çoğunu okuyacaksan doğru plan odur.
- **`work_mem`'i globalde artırıp süreye bakmadan bırakmak.** Bölüm 2'deki join'de ölçülebilir kazanç hiç yoktu.

---

## 6. Spring Boot tarafı (`examples/08-join-algoritmalari-work-mem`)

### 6.1 Sadece bu transaction için bellek

```java
@Transactional(readOnly = true)
public List<CustomerRevenue> revenueByCustomer() {
    workMem.raiseForCurrentTransaction(64);     // SELECT set_config('work_mem', '64MB', true)
    return jdbc.query(REVENUE_SQL, ...);
}
```

`set_config(..., true)` = `SET LOCAL`. **Düz `SET` kullanma:** denedim, commit sonrasında aynı bağlantıda `work_mem` 64 MB kaldı. HikariCP bağlantıyı geri aldığında bu ayarı sıfırlamaz; zamanla bütün havuz 64 MB'lık olur. PgBouncer transaction modunda ayar başka uygulamaya bile bulaşır (Ders 18).

`WorkMem`, transaction yoksa hata fırlatır. Çünkü transaction dışında ayar hiçbir işe yaramaz: `SET LOCAL` bir WARNING verir, `set_config(..., true)` ise **hiç** uyarmaz. Klasik sebep: aynı sınıf içinden çağrılan (`this.rapor()`) `@Transactional` metot.

### 6.2 Rapor için ayrı havuz

Raporlar düzenliyse ikinci bir `DataSource` aç: `rapor` rolü, `maximum-pool-size: 3`. Böylece en kötü durum hesabı küçük ve sabit kalır, rapor OLTP havuzunu da tüketmez.

### 6.3 CI bekçileri

- `PlanShape`: planı JSON alır; join türünü, temp blok sayısını ve batch sayısını verir. "Bu sorgu diske taşmasın", "burada anti join olsun" testini yazarsın.
- `ForeignKeyIndexes.missing()`: index'siz FK varsa build kırılır. Hibernate `@ManyToOne` için FK üretir ama index üretmez, o yüzden çok değerli bir test. (Referans verilen satırı hiç silmediğin ve o kolonla hiç join etmediğin FK'ler için istisna listesi tut.)

### 6.4 Örnek projenin durumu (dürüst not)

> ⚠️ `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı ve Docker Hub'ı engelliyor (403). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Ana sınıfları Ubuntu paketlerindeki kütüphanelerle (Spring JDBC **4.3**, pgjdbc 42.7.2, Jackson 2.14; proje Spring Boot 3.5 kullanır) derleyip testlerdeki senaryoları küçük bir deneme programıyla PostgreSQL 16.15'e karşı koştum. Üç turda da hepsi beklenen sonucu verdi. `@Transactional` proxy'si yerine `TransactionTemplate` kullandım.
>
> Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 7. Prod kontrol listesi

- [ ] Her foreign key'in index'i var mı, yoksa istisnası yazılı mı?
- [ ] Kod tabanında `NOT IN (SELECT` araması temiz mi?
- [ ] Global `work_mem` × aktif bağlantı × düğüm hesabı RAM'e sığıyor mu?
- [ ] Rapor/batch işleri ayrı rol ve küçük ayrı havuzla mı çalışıyor?
- [ ] `work_mem` yükselten kod `SET LOCAL` mi kullanıyor, transaction içinde mi?
- [ ] `log_temp_files` açık, `temp_bytes` artış hızı izleniyor mu?
- [ ] `temp_file_limit` ayarlı mı?
- [ ] Planda `originally` görülen sorguların tahmini düzeltildi mi?

---

## 8. Mini quiz

1. Bir planda iç düğüm `actual time=0.005..0.036 rows=10 loops=50000`. Bu düğüm toplam kaç satır üretti, yaklaşık kaç ms sürdü?
2. `Batches: 8 (originally 1)` ne söyler? İlk bakacağın yer `work_mem` mi?
3. `Sort Method: external merge  Disk: 100MB` gördün. `work_mem = 100MB` yeter mi?
4. Test ortamında 1 saniye süren `NOT IN` job'ı, veri %20 artınca neden saatlerce sürebilir?
5. Rapor metodunda `SET work_mem = '256MB'` var ve "çalışıyor". Haftalar sonra sunucunun belleği neden dolar?

### Alıştırma

`shipments` tablosunu başka bir ekip açmış: 1.000.000 satır, `order_id` kolonu **text** ve index'i var. 42 numaralı müşterinin siparişlerini kargo bilgisiyle listeleyen sorgu 142 ms sürüyor.

1. `07-alistirma-cozum.sql`'in "ÇÖZÜM" satırına kadarını çalıştır. Index neden kullanılmıyor?
2. Şemaya dokunmadan sorguyu 1 ms altına indir.
3. Kalıcı çözüm ne? Prod'da bu değişikliği neden tek komutla yapmazsın?

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. 10 × 50.000 = **500.000 satır**; 0,036 × 50.000 ≈ **1.800 ms**. İki değer de tur başınadır.
2. Planner build tarafını tek batch'e sığacak sandı, gerçekte çok daha fazla satır geldi. Önce tahmin hatasını ara (Ders 07); yanlış tahmin join sırasını da bozmuş olabilir. `work_mem` ikinci adım.
3. Büyük ihtimalle hayır. Bellekteki biçim daha geniştir; derste diskte 12 MB tutan sort bellekte 32 MB istedi. Önce sort'un gerekli olup olmadığına (index, `LIMIT`, daha az kolon) bak.
4. Alt sorgu sonucu bellek bütçesini aştığı an `hashed SubPlan` yerine düz `SubPlan` seçilir ve liste her satır için yeniden taranır. Geçiş kademeli değil, uçurum gibidir. Çözüm `NOT EXISTS`.
5. Düz `SET` bağlantıya yapışır. Rapor her seferinde havuzdan farklı bağlantı alır, zamanla hepsi 256 MB'lık olur ve normal sorgular da bu bütçeyi kullanabilir. `SET LOCAL` kullan.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>07-alistirma-cozum.sql</code>)</b></summary>

**1.** Sorgu `s.order_id::bigint = o.id` yazıyor. Index `order_id` üzerinde, `order_id::bigint` üzerinde değil; ifade farklı olunca index işe yaramaz (Ders 04). Plan: `Hash Right Join` + 1 M satırlık Seq Scan, 6.386 buffer.

**2.** Cast'i **diğer** tarafa al:

```sql
ON s.order_id = o.id::text
```

`Nested Loop Left Join`, 43 buffer, **0,18 ms**. Anlam farkına dikkat: `'0042'` gibi başında sıfır olan ya da boşluklu değerler `::bigint` ile eşleşir, metin karşılaştırmasıyla eşleşmez. Önce veriyi kontrol et:

```sql
SELECT count(*) FROM shipments WHERE order_id !~ '^(0|[1-9][0-9]*)$';
```

**3.** Kolonu `bigint` yapmak: `ALTER TABLE ... TYPE bigint USING order_id::bigint` (sonrasında 43 buffer, 0,12 ms). Bu komut tabloyu ve index'lerini **yeniden yazar** ve bu sürede `AccessExclusiveLock` tutar; SELECT bile bekler. Prod'da yeni kolon + çift yazma + parça parça backfill + geçiş yapılır (Ders 20). Son adım olarak foreign key ekle ki tip bir daha ayrışmasın.

</details>
