# Ders 10 — pg_stat_statements ve auto_explain ile yavaş sorgu avı

> ⏱️ Süre: ~30 dk (17 dk okuma + 13 dk demo)  
> 🎯 Hedef: "Veritabanı yavaş" şikâyeti geldiğinde tahmin yürütmeden **hangi sorgunun** sunucunun zamanını yediğini bulmak, o sorgunun **prod'daki gerçek planını** yakalamak ve düzeltmenin işe yaradığını rakamla kanıtlamak.

İlk 9 derste tek bir sorguyu `EXPLAIN (ANALYZE, BUFFERS)` ile nasıl okuyacağını, nasıl düzelteceğini öğrendin. Ama prod'da elinde tek bir sorgu yok, saniyede binlerce sorgu var. Hangisine bakacağını bilmezsen yanlış sorguyu optimize edersin. Bu dersin iki aracı şu iki soruyu cevaplıyor:

| Araç | Cevapladığı soru | Ne vermez |
|---|---|---|
| `pg_stat_statements` | **Hangi sorgu** (normalize edilmiş haliyle) toplamda ne kadar süre, I/O, temp, WAL harcadı? | Plan yok, parametre yok, tekil yavaş çalıştırma yok |
| `auto_explain` | Eşiği aşan **o çalıştırmanın planı** neydi, hangi parametreyle? | Toplam etki yok, sadece eşiği aşanları görür |

İkisi birlikte kullanılır: pg_stat_statements ile **hedefi seç**, auto_explain ile **planı yakala**, düzelt, pg_stat_statements farkıyla **kanıtla**.

**Prod'da ne patlar?**

- Ekip "en yavaş sorgu" diye 436 ms'lik gece raporunu optimize ediyor. Oysa sunucu zamanının **%78'ini** 54 ms'lik "müşterinin siparişleri" sorgusu yiyor, çünkü 30 kat daha sık çağrılıyor (1.1).
- pg_stat_statements'ta sorgu 0,006 ms görünüyor; uygulama aynı çağrıyı 0,030 ms'de alıyor. Aradaki fark ağ ve protokol; N+1'de asıl bedel orada (1.2).
- Spring Data `findByIdIn(...)` her liste uzunluğu için ayrı bir kayıt açıyor. 5.000 kayıtlık limit doluyor, istatistikler sessizce siliniyor (2.1).
- auto_explain'i "1 saniyeyi aşanları logla" diye açtın, ama `log_timing` açık kaldı. Eşiğin altındaki **bütün** sorgular yavaşladı: demoda 1M satırlık join **2 katı** sürdü (3.3).
- auto_explain parametreleri log'luyor: e-posta, TC kimlik no, telefon artık log sistemlerinde (KVKK) (3.2).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/10-pg-stat-statements-auto-explain
psql -h localhost -U postgres -d dersler -f 01-setup.sql
PGHOST=localhost PGUSER=postgres ./02-workload.sh          # pgbench ile "bir günlük trafik"
psql -h localhost -U postgres -d dersler -f 03-pgss-analiz.sql
# sonra sırayla 04, 05, 06, 07 → ./02-workload.sh → 08; alıştırma: 09-alistirma.sh, 10-alistirma-cozum.sql
```

`ders10.customers`: 100.000 satır. `ders10.orders`: 1.000.000 satır (152 MB), müşteri başına 10 sipariş, tabloya dağınık. `created_at` üzerinde index var, **`customer_id` üzerinde yok** (prod'un klasiği: FK var, index'i unutulmuş).

`02-workload.sh`, `pgbench/` altındaki beş senaryoyu **`-M prepared`** ile (JDBC gibi) 2 istemciyle koşturur:

| Script | Rol | Çalıştırma |
|---|---|---|
| `hot_customer.sql` | PK ile müşteri okuma (N+1 döngüsünün içi gibi) | 20.000 |
| `recent_orders.sql` | Son 1 saatin siparişleri (index'li, iyi sorgu) | 2.000 |
| `pay_order.sql` | `UPDATE ... WHERE id = ?` | 2.000 |
| `customer_orders.sql` | Müşterinin son 10 siparişi (**index yok**) | 300 |
| `top_customers_report.sql` | Gece raporu: 100.000 grupluk `GROUP BY` | 10 |

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, 2 CPU, PostgreSQL 16.16, `shared_buffers=128MB`, `work_mem=4MB`, `track_io_timing=on`) gerçekten çalıştırılarak alındı; okunurluk için kısalttım. Docker Hub'a erişim olmadığı için `postgres:17` imajını kullanamadım, `initdb` ile kurduğum PG 16'yı kullandım. Planlar sade kalsın diye `max_parallel_workers_per_gather=0`. Süreler ortam gürültüsüyle %10–30 oynayabilir; sayfa (buffer) sayıları neredeyse sabittir.

---

## 1. pg_stat_statements: sunucunun zamanını kim yiyor?

### 1.0 Nasıl çalışır (2 dakikada)

- `shared_preload_libraries` ile yüklenir (**restart ister**), sonra her veritabanında `CREATE EXTENSION pg_stat_statements`. Preload edilmeden extension'ı oluşturursan view'ı sorguladığında hata alırsın.
- Her sorgu parse edildikten sonra ağacından bir **`queryid`** (hash) hesaplanır. Sabitler `$1, $2...` ile değiştirilir: `WHERE id = 42` ve `WHERE id = 43` aynı kayıt olur. Hash, metinden değil **ağaçtan** (tablo OID'leri dahil) çıkar: boşluk/yorum farkı aynı kayıt, aynı metin farklı `search_path`'te farklı tabloya gidiyorsa farklı kayıt.
- Sayaçlar paylaşımlı bellekte, `(userid, dbid, queryid, toplevel)` başına bir satır. En fazla `pg_stat_statements.max` (varsayılan 5.000) satır; dolunca **en az çalıştırılanlar silinir** (`pg_stat_statements_info.dealloc` artar).
- Sayaçlar **kümülatiftir**: son `pg_stat_statements_reset()`'ten (ya da restart'tan, `save=on` ise o da değil) beri toplam. "Ortalama" da o andan beri ortalamadır.
- Ölçülen süre **sunucu içi yürütme süresidir** (`track_planning=on` değilse planlama hariç). Ağ, protokol, istemcinin satırları okuma süresi yok.

En çok kullanacağın kolonlar:

| Kolon | Ne için |
|---|---|
| `calls`, `total_exec_time`, `mean_exec_time` | Sıralama ve sıklık |
| `stddev_exec_time`, `min/max_exec_time` | İstikrar: aynı sorgu bazen 5 ms bazen 5 s mi? (parametreye göre plan, kilit bekleme) |
| `rows` | `rows/calls`: N+1 ve "fazla satır çeken" sorgular |
| `shared_blks_hit / read` | Çağrı başına okunan sayfa: süreden çok daha kararlı bir maliyet ölçüsü |
| `temp_blks_written` | `work_mem`'e sığmayıp diske taşan sort/hash |
| `wal_bytes`, `wal_fpi` | Yazma maliyeti (Ders 22'de derinleşecek) |
| `toplevel` | `false` ise bir fonksiyonun/prosedürün içinden çalıştırılmış |

> PG 17 notu: `blk_read_time/blk_write_time` → `shared_blk_read_time/shared_blk_write_time` olarak yeniden adlandırıldı; `stats_since` ve `minmax_stats_since` eklendi. Bu dersin SQL'leri iki sürümde de çalışsın diye bu kolonları kullanmıyor.

### 1.1 Doğru sıralama: toplam süre (`03-pgss-analiz.sql`, A)

```
 calls | toplam_ms | ort_ms  | yuzde |  sorgu
-------+-----------+---------+-------+------------------------------------------------------------
   300 |     16285 |  54.282 |  77.8 | SELECT id, status, total, created_at FROM ders10.orders WHER
    10 |      4366 | 436.650 |  20.9 | SELECT customer_id, count(*) AS adet, sum(total) AS ciro FRO
 20000 |       110 |   0.006 |   0.5 | SELECT id, name, city FROM ders10.customers WHERE id = $1
  2000 |        96 |   0.048 |   0.5 | SELECT id, customer_id, total FROM ders10.orders WHERE creat
  2000 |        79 |   0.040 |   0.4 | UPDATE ders10.orders SET status = $2 WHERE id = $1
```

**Nasıl okunur?** Rapor sorgusu tek tek en yavaşı (436 ms), ama sunucunun zamanının **%78'i** 54 ms'lik `customer_orders`'a gidiyor. Ortalamaya göre sıralarsan (B bölümü) rapor birinci çıkar ve yanlış işe saatler harcarsın. Kural:

1. **`total_exec_time`'a göre** sırala: CPU/IO kapasitesini kim yiyor? İlk 5–10 sorgu genelde toplamın %80'idir.
2. **`mean_exec_time`'a göre** sırala: kullanıcıyı kim bekletiyor? (SLA, timeout'lar)
3. **`calls`'a göre** sırala: kim round-trip yağdırıyor? (N+1)

Ayrıca: `UPDATE ... SET status = $2`. Sorguda `'PAID'` sabiti vardı, o da `$2` oldu. pg_stat_statements **her sabiti** normalize eder; hangi değerle çalıştığını burada göremezsin.

### 1.2 Dağılım ve I/O (B ve C bölümleri)

```
 calls | ort_ms | stddev_ms | min_ms | max_ms | sorgu
-------+--------+-----------+--------+--------+-----------------------------
    10 | 436.65 |     78.25 | 342.09 | 519.13 | SELECT customer_id, count(*) ...
   300 |  54.28 |      4.50 |  48.15 |  83.64 | SELECT id, status, total, ...

 calls | sayfa_per_call | hit_yuzde | temp_yazilan | satir_per_call |   wal   | sorgu
-------+----------------+-----------+--------------+----------------+---------+--------------------------
   300 |          14338 |      98.0 |            0 |           10.0 | 103 kB  | SELECT id, status, total, created_at ...
    10 |          14339 |     100.0 |        66083 |           20.0 | 0 bytes | SELECT customer_id, count(*) ...
  2000 |             53 |     100.0 |            0 |           50.0 | 0 bytes | SELECT id, customer_id, total ...
 20000 |              3 |      99.5 |            0 |            1.0 | 0 bytes | SELECT id, name, city ...
  2000 |             14 |      90.3 |            0 |            1.0 | 595 kB  | UPDATE ders10.orders SET status ...
```

Bu tablodan çıkan teşhisler:

- **`customer_orders`: 10 satır için 14.338 sayfa** (112 MB'lık tablonun tamamı). Satır/sayfa oranı bu kadar kötüyse eksik index'tir. `hit_yuzde` %98: tablo cache'te olduğu için "disk sorunu" gibi görünmez, **CPU** sorunudur. Cache hit oranı yüksek diye sorgu iyi değildir.
- **Rapor: 66.083 temp blok** = 10 çağrıda ~516 MB diske yazılmış, çağrı başına ~52 MB. `work_mem` (4 MB) yetmiyor, HashAggregate diske taşıyor.
- **`hot_customer`: çağrı başına 3 sayfa, 0,006 ms.** Kusursuz görünüyor. Ama pgbench aynı çağrının istemciden **ortalama 0,030 ms** sürdüğünü söylüyor: aradaki 5 kat, sunucunun dışında (protokol, ağ, istemci). Gerçek ağda (0,3–1 ms RTT) fark yüzlerce kat olur. **pg_stat_statements N+1'in bedelini göstermez, sadece izini (`calls`) gösterir.** Tespit: `calls` sayısını aynı akıştaki "ebeveyn" sorgunun `rows` sayısıyla karşılaştır.
- **SELECT de WAL yazabilir** (103 kB): `pay_order`'ın güncellediği sayfalara okuma için giren SELECT'ler eski tuple'ları budar (page pruning, Ders 01). Bunu görmezsen "salt-okuma replikasında neden WAL var" sorusuna cevap veremezsin.

### 1.3 Ayarlar ve sağlık kontrolü (D bölümü)

```
 pg_stat_statements.track_planning | off
 pg_stat_statements.max            | 5000
 dealloc | stats_reset
       0 | 2026-12-23 20:44:23+03
```

`dealloc > 0` ve sürekli artıyorsa: kayıtlar silinip yeniden açılıyor, sayaçların güvenilmez. Ya `max`'ı artır (restart ister), ya da kaydı patlatanı (bkz. 2.1) bul.

---

## 2. queryid tuzakları (`04-normalizasyon.sql`)

### 2.1 IN listesi: her uzunluk ayrı bir sorgu

Aynı sorguyu 1'den 20'ye kadar uzunlukta `IN (...)` listesiyle ve `= ANY(dizi)` ile 20'şer kez çalıştırdım:

```
 calls | rows | sorgu
-------+------+---------------------------------------------------------------
    20 |   20 | SELECT count(*) FROM ders10.orders WHERE id = ANY($1::bigint[])
     2 |    2 | /* app=siparis-api, endpoint=/orders/42 */ SELECT count(*) FROM ders10.cust
     1 |    1 | SELECT count(*) FROM ders10.orders WHERE id IN ($1)
     1 |    1 | SELECT count(*) FROM ders10.orders WHERE id IN ($1,$2)
     1 |    1 | SELECT count(*) FROM ders10.orders WHERE id IN ($1,$2,$3)

 in_kaydi | any_kaydi
       20 |         1
```

20 ayrı kayıt vs 1 kayıt. Prod'da sonucu:

- Aynı sorgunun maliyeti 20 (ya da 500) satıra bölünür, **hiçbiri top 10'a girmez**. En pahalı sorgun görünmez olur.
- 5.000'lik limit dolar, `dealloc` artar, diğer sorguların geçmişi de silinir.

Çözüm: `= ANY(?)` ile tek dizi parametresi (Ders 09'daki gibi). Hibernate'te en azından `hibernate.query.in_clause_parameter_padding=true` (liste uzunluğunu 2'nin kuvvetine yuvarlar, kayıt sayısı log₂'ye iner).

> PG 18 sabit listelerini (`IN ($1, $2, ...)`) tek kayıtta topluyor. PG 17 ve öncesinde bu tuzak hâlâ geçerli; örnek projedeki test `postgres:17` ile bunu doğruluyor.

### 2.2 Yorumlar ayrı kayıt açmaz; saklanan metin ilk görülendir

İki farklı servis aynı sorguyu farklı yorumla attı (`/* app=siparis-api */` ve `/* app=rapor-job */`): **tek kayıt, `calls=2`, metinde sadece ilkinin yorumu**. Yani sqlcommenter / Hibernate `use_sql_comments` ile koyduğun etiketler pg_stat_statements'ta "bu sorgu kimden geliyor?" sorusunu **cevaplamaz**, yanıltabilir bile. O etiketler auto_explain log'unda ve `pg_stat_activity`'de işe yarar.

### 2.3 Fonksiyon içindeki sorgular: `toplevel`

```
 toplevel | calls | toplam_ms | sorgu
----------+-------+-----------+------------------------------------------------
 t        |     1 |      44.3 | SELECT * FROM ders10.musteri_ozet($1)
 f        |     1 |      44.1 | SELECT count(*), sum(o.total) FROM ders10.orders o WHERE o.customer_id
```

`track = all` ile fonksiyonun içindeki sorgu ayrı (`toplevel = f`) görünür. **Toplam alırken ikisini birden toplarsan süre iki kez sayılır.** Varsayılan `track = top` ise sadece dış çağrıyı görürsün ve 44 ms'nin nereden geldiğini bilemezsin. PL/pgSQL ağırlıklı sistemlerde `all` aç, raporlarda `WHERE toplevel` filtrele.

### 2.4 queryid'yi diğer araçlarla birleştirmek

`compute_query_id = auto` (varsayılan) pg_stat_statements yüklüyken aynı `queryid`'yi:

- `pg_stat_activity.query_id`: **şu an** çalışan yavaş sorgu hangi pgss kaydı?
- `log_line_prefix` içinde `%Q`: log satırları (auto_explain dahil) pgss kaydıyla birleşir,
- `EXPLAIN (VERBOSE)` çıktısında `Query Identifier`

olarak da verir. Grafana'daki "top sorgular" panelinden log'a, log'dan plana zıplamanın anahtarı budur.

---

## 3. auto_explain: o anki planı yakalamak (`05-auto-explain.sql`)

`pg_stat_statements` sana "customer_orders kötü" dedi. Lokalde `EXPLAIN ANALYZE` çalıştırdın, 0,1 ms çıktı. Çünkü lokalde index var, istatistik farklı, veri küçük, parametre farklı... **Prod'da o anki planı** görmenin yolu auto_explain: eşiği aşan her sorgunun planını sunucu log'una yazar.

### 3.1 Temel kullanım

Demoda oturum içinde `LOAD` ediyorum ve `log_level = notice` ile planı psql'e basıyorum (prod'da `LOG` seviyesinde sunucu log'una gider):

```sql
LOAD 'auto_explain';
SET auto_explain.log_level = notice;
SET auto_explain.log_min_duration = '100ms';
SET auto_explain.log_analyze = on;
SET auto_explain.log_buffers = on;
SET auto_explain.log_timing = off;
```

`WHERE id = 42` (eşik altı) log üretmedi. Rapor sorgusu (eşik üstü):

```
NOTICE:  duration: 359.800 ms  plan:
Query Text: SELECT customer_id, count(*) AS adet, sum(total) AS ciro ...
Limit  (cost=103287.30..103287.31 rows=3 width=48) (actual rows=3 loops=1)
  Buffers: shared hit=14243 read=74, temp read=3890 written=6534
  ->  Sort  (actual rows=3 loops=1)
        Sort Method: top-N heapsort  Memory: 25kB
        ->  HashAggregate  (cost=91026.56..102028.63 rows=97384 width=48) (actual rows=100000 loops=1)
              Group Key: customer_id
              Planned Partitions: 4  Batches: 21  Memory Usage: 8249kB  Disk Usage: 27768kB
              ->  Seq Scan on orders  (actual rows=1000000 loops=1)
JIT:
  Functions: 11
```

**Nasıl okunur?** `log_timing = off` olduğu için düğümlerde `actual time` yok, sadece `actual rows`. Çoğu teşhis için bu yeter: tahmin vs gerçek satır (Ders 07), buffer'lar ve `Batches: 21 / Disk Usage: 27768kB` HashAggregate'in diske taştığını söylüyor (pgss'deki temp blokların kaynağı). Toplam `duration` her zaman ölçülür. Bonus: cost 100.000'i geçtiği için **JIT** devreye girmiş. OLTP'de JIT'in derleme süresi çoğu zaman kazancından büyüktür; auto_explain bunu görmenin en kolay yolu.

### 3.2 Fonksiyonlar ve parametreler

- `log_nested_statements = off` (varsayılan): fonksiyon içindeki 47 ms'lik sorgu yerine sadece `Function Scan on musteri_ozet` görünür, işe yaramaz. `on` yapınca içerideki `Seq Scan on orders o ... Rows Removed by Filter: 999990` geldi.
- **`log_parameter_max_length`** (PG 16+): prepared statement'ın parametresi plana eklenir:

```
Query Text: PREPARE musteri_siparis(bigint) AS SELECT ... WHERE customer_id = $1 ORDER BY created_at DESC LIMIT 10;
Query Parameters: $1 = '4711'
Limit  (actual rows=10 loops=1)
  Buffers: shared hit=14317
  ->  Sort ...
        ->  Seq Scan on orders  (actual rows=10 loops=1)
              Filter: (customer_id = '4711'::bigint)
              Rows Removed by Filter: 999990
```

"Sadece bazı müşterilerde yavaş" türü sorunlarda (çarpık veri, Ders 07) hangi değer olduğunu bilmek altın değerinde. Ama **parametreler kişisel veri içerebilir** (e-posta, telefon, TC no). Varsayılan `-1` = tamamı. Log'ların nereye gittiğini ve kimin okuduğunu bilmiyorsan `0` yap ya da kısa tut. Bu bir KVKK konusudur, sadece performans değil.

JSON formatı (`log_format = json`) log toplama sistemlerinde (Loki, ELK) parse etmek ve explain.dalibo.com gibi görselleştiricilere yapıştırmak için daha iyi. Sunucu log'undan gerçek bir satır (`log_line_prefix = '%m [%p] %u@%d app=%a '`):

```
2026-12-23 20:48:17.872 +03 [1933] postgres@dersler app=siparis-api LOG:  duration: 69.174 ms  plan:
	{
	  "Query Text": "SELECT count(*) FROM ders10.orders WHERE note LIKE 'y%';",
	  "Plan": { "Node Type": "Aggregate", ... "Shared Read Blocks": 5624, "I/O Read Time": 7.094, ...
```

`app=siparis-api`: pg_stat_statements'ta olmayan "kim attı?" bilgisi burada. Spring tarafında bunu nasıl ayarlayacağın 4.1'de.

### 3.3 Overhead: `log_analyze` eşiğin altını da yavaşlatır (`06-overhead.sql`, `06-overhead-olcum.sh`)

Kritik nokta: `log_analyze = on` iken auto_explain hangi sorgunun eşiği aşacağını önceden bilemez. Bu yüzden **örneklenen her sorguyu** enstrümante eder, eşiği aşmayanların ölçümünü çöpe atar. Ölçüm: 1M × 100K join + `count(*)`, `log_min_duration = 10s` (hiçbir şey log'lanmıyor), JIT kapalı, her ayar 7 kez, iki tur, medyan:

| Ayar | Medyan (tur 1 / tur 2) | Fark |
|---|---|---|
| auto_explain yok | 205 / 199 ms | — |
| `log_analyze=on`, `log_timing=on` | **509 / 423 ms** | **+110–150%** |
| `log_analyze=on`, `log_timing=off` | 244 / 230 ms | +15–20% |
| `log_timing=on` + `sample_rate=0.1` | 204 / 207 ms (max 553) | sorguların ~%10'u öder |

**Nasıl okunur?** `log_timing` her düğümün her satırı için saat okur; satır sayısı büyük sorgularda bu, sorgunun kendisinden pahalı olabilir. `log_timing = off` ile satır sayıları ve buffer'lar kalır, maliyet çoğu kısmı gider. Bu test en kötü duruma yakın (çok satır, çok düğüm); tek satırlık PK okumalarında fark çok daha küçüktür. Ama "yavaş sorguları logluyorum" diye **hızlı sorguları** yavaşlattığını bil.

> Saat okuma maliyeti donanıma ve sanallaştırmaya bağlı: `pg_test_timing` ile ölç (benim makinemde 24 ns/okuma). Bazı sanal makinelerde (yavaş clocksource) bu birkaç yüz ns olur ve `log_timing=on` felakete döner.

Prod için makul başlangıç:

```ini
shared_preload_libraries = 'pg_stat_statements,auto_explain'
pg_stat_statements.max = 10000
pg_stat_statements.track = top          # PL/pgSQL ağırlıklıysa: all
track_io_timing = on                    # önce pg_test_timing
auto_explain.log_min_duration = '500ms' # SLA'na göre
auto_explain.log_analyze = on
auto_explain.log_timing = off
auto_explain.log_buffers = on
auto_explain.log_format = json
auto_explain.log_nested_statements = on
auto_explain.log_parameter_max_length = 0   # kişisel veri riski yoksa açabilirsin
auto_explain.sample_rate = 1            # çok yüksek QPS'de düşür
```

Tüm parametreler superuser seviyesinde (`SUSET`): uygulama kullanıcısı `SET` ile değiştiremez; `ALTER ROLE rapor_job SET auto_explain.log_min_duration = '5s'` gibi rol bazlı ayarı da superuser yapar. Yönetilen servislerde (RDS, Cloud SQL, Azure) hepsi parameter group / flag ile açılır.

---

## 4. Düzelt ve kanıtla (`07-snapshot-ve-duzelt.sql`, `08-karsilastir.sql`)

pg_stat_statements kümülatif olduğu için "düzelttim, ortalama düştü mü?" sorusu reset olmadan anlamsızdır: düzeltmeden önceki 1 milyon çağrı, sonraki 100 çağrıyı boğar. Prod'da reset yerine **snapshot + fark** kullan: tabloya kopyala, bekle, `queryid` üzerinden çıkar. `queryid` index eklemekle **değişmez** (index sorgu ağacında yok), aynı satırın sayaçlarını karşılaştırırsın.

İki düzeltme:

```sql
CREATE INDEX CONCURRENTLY orders_customer_created_idx ON ders10.orders (customer_id, created_at DESC);
ALTER ROLE postgres IN DATABASE dersler SET work_mem = '64MB';   -- sadece demo; prod'da rapor rolüne
```

Aynı yük tekrar:

```
 sorgu                                    | calls | once_ort_ms | sonra_ort_ms | once_sayfa | sonra_sayfa | once_temp | sonra_temp
------------------------------------------+-------+-------------+--------------+------------+-------------+-----------+-----------
 SELECT id, status, total, created_at FRO |   300 |      54.282 |        0.083 |      14338 |          13 |         0 |          0
 SELECT customer_id, count(*) AS adet, su |    10 |     436.650 |      458.066 |      14339 |       14359 |     66083 |          0
 SELECT id, name, city FROM ders10.custom | 20000 |       0.006 |        0.004 |          3 |           3 |         0 |          0
 ...
 once_toplam_ms 20937   →   sonra_toplam_ms 4827
```

İki ders var:

1. **Index:** 54 ms → 0,08 ms, 14.338 → 13 sayfa. Sunucunun toplam yükü **%77 düştü**: tek bir index, en sık çağrılan pahalı sorguyu çözdü.
2. **work_mem:** temp yazma sıfırlandı ama süre **düşmedi** (436 → 458 ms, gürültü içinde). Diske taşan veri işletim sistemi cache'inde kalıyordu; asıl maliyet 1M satırı okuyup gruplamak. "temp var → work_mem artır" refleksi her zaman hız getirmez, üstelik `work_mem` **her düğüm, her bağlantı** başına harcanır (Ders 08). Bu rapor için gerçek çözüm: özet tablo / materialized view (Ders 11) ya da replikada çalıştırmak (Ders 23). Şimdi toplamın ~%95'i bu raporda: **hedef değişti**, döngü baştan başlar.

---

## 5. Spring Boot tarafı

### 5.1 Kim attı bu sorguyu? `ApplicationName`

```yaml
spring:
  datasource:
    hikari:
      data-source-properties:
        ApplicationName: siparis-api      # pgjdbc parametresi
```

Bu, `pg_stat_activity.application_name`'e ve log'daki `%a`'ya gider. **pg_stat_statements'ta application_name yok**; ayrım istiyorsan servis başına ayrı **DB kullanıcısı** kullan (`userid` pgss'de var). Bu, yetki ayrımı için de zaten doğrusu.

### 5.2 ORM'in pgss'deki izi

| Durum | pgss'de görünüm | Ne yap |
|---|---|---|
| `findByIdIn(List)` / `IN :ids` | Her liste uzunluğu ayrı kayıt | `= ANY(?)` native/JdbcTemplate ya da `in_clause_parameter_padding=true` |
| Lazy ilişki N+1 | Çok yüksek `calls`, `rows/calls ≈ 1`, mikro ortalama | `JOIN FETCH`, `@EntityGraph`, batch fetch (Ders 19) |
| `reWriteBatchedInserts=true` | Satır sayısı farklı çok-satırlı `INSERT ... VALUES` için birkaç ayrı kayıt | Normal, ama "INSERT neden 6 satır?" diye şaşırma |
| Hibernate `use_sql_comments` | Yorumlu ilk metin, tek kayıt | Etiketi pgss için değil log/pg_stat_activity için kullan |
| `prepareThreshold` (pgjdbc, varsayılan 5) | Değişmez: simple/extended, server-prepared fark etmez, aynı `queryid` | — |

### 5.3 Testte sorgu bütçesi: pgss snapshot farkı

Örnek proje (`examples/10-pg-stat-statements-auto-explain`) üç küçük sınıf içeriyor:

- `QueryStatsRepository`: bu veritabanı için pgss'i `queryid` başına toplayıp okur (`topByTotalTime`, `snapshot`).
- `QueryStatsDelta`: iki snapshot farkı; `matching("FROM customers WHERE id = $1")`, `callsOf(...)`.
- `AutoExplainCapture`: tek bağlantıda `LOAD 'auto_explain'` + `log_level=notice`, sorguyu çalıştırıp planı JDBC `SQLWarning` zincirinden toplar, `finally`'de ayarları geri alır.

```java
Map<Long, QueryStat> before = stats.snapshot();
queries.namesOneByOne(customerIds);                     // 50 id
QueryStatsDelta delta = QueryStatsDelta.between(before, stats.snapshot());

QueryStat lookup = delta.single("SELECT name FROM customers WHERE id = $1").orElseThrow();
assertThat(lookup.calls()).isEqualTo(50);               // N+1'in imzası
assertThat(lookup.rowsPerCall()).isEqualTo(1.0);
```

```java
List<String> plans = autoExplain.explain(
        "SELECT id FROM orders WHERE customer_id = ? ORDER BY created_at DESC LIMIT 10", 4711L);
assertThat(plans.getFirst()).contains("Seq Scan on orders", "Query Parameters: $1 = '4711'");
```

Ders 09'daki `StatementCounter` uygulama tarafında sayıyordu; bu yöntem **veritabanının gördüğünü** sayar (fonksiyon içi sorgular, trigger'lar dahil). Şartı: test veritabanını başka bir şey kullanmamalı (paralel testler sayaçları kirletir).

Testcontainers'ta preload şart:

```java
new PostgreSQLContainer<>("postgres:17")
        .withCommand("postgres", "-c", "shared_preload_libraries=pg_stat_statements",
                     "-c", "pg_stat_statements.track=all", "-c", "fsync=off");
```

Flyway migration'ında `CREATE EXTENSION IF NOT EXISTS pg_stat_statements;` var. Prod'da bu extension'ı uygulamanın migration'ı değil DBA/platform kurmalı (yetki ister); `IF NOT EXISTS` ile ikisi çakışmaz.

### 5.4 Prod'da izleme

- Snapshot'ı kendin tutma: **postgres_exporter** (pgss collector'ı) ya da **pg_stat_monitor** (zaman kovalı pgss alternatifi). Grafana'da `rate(total_exec_time)` / `rate(calls)` = son 5 dakikanın gerçek ortalaması.
- Uygulama tarafı: Micrometer'ın Hikari metrikleri (`hikaricp.connections.usage`, `.pending`) + Spring Data repository metrikleri. Uygulama süresi ile pgss süresi arasındaki fark büyükse sorun DB dışında: havuz bekleme, ağ, N+1.

### 5.5 Testler ve örnek projenin durumu (dürüst not)

`QueryStatsTest` (Testcontainers, `postgres:17`): N+1'in pgss farkında `calls=50, rows/calls=1` görünmesi ve `ANY` ile `calls=1`; 10 farklı uzunlukta IN listesinin 10 kayıt, `ANY`'nin 1 kayıt açması; eksik index'li sorgunun toplam süre sıralamasında birinci çıkması, index sonrası aynı `queryid` ile çağrı başına sayfanın 1.667'den 13'e inmesi; auto_explain planının ve parametrenin JDBC'den yakalanması.

> ⚠️ `mvn -q verify` **çalıştırılamadı**: ortamımın ağ kuralı Maven Central'ı ve Docker Hub'ı engelliyor (403). JUnit testlerinin ve Spring Boot/Flyway açılışının geçtiğini **iddia etmiyorum**.
>
> Ana sınıfları (`Ders10Application` hariç) Ubuntu paketindeki Spring JDBC **4.3** ve pgjdbc 42.7.2 ile derledim; testlerdeki 5 senaryoyu (58 kontrol) aynı Flyway şemasıyla küçük bir deneme programında PostgreSQL 16.16'ya karşı üç kez koştum, üçünde de hepsi geçti. Kendi makinende `mvn -q verify` çalıştır; kırmızı çıkan olursa bana yaz.

---

## 6. Sık yapılan hatalar

1. **Ortalamaya göre optimize etmek.** Önce `total_exec_time`. "En yavaş sorgu" ile "en pahalı sorgu" çoğu zaman farklıdır.
2. **Kümülatif ortalamaya güvenmek.** Dün deploy edilen gerileme, 3 aylık ortalamada kaybolur. Snapshot farkı ya da exporter kullan.
3. **Reset'i alışkanlık yapmak.** `pg_stat_statements_reset()` herkesin verisini siler. Ekipte biri reset atınca diğerinin karşılaştırması çöpe gider. Gerekiyorsa tek sorgu için: `pg_stat_statements_reset(0, 0, queryid)`.
4. **IN listesi patlamasını görmemek.** `SELECT count(*) FROM pg_stat_statements` 5.000'e yakın ve `dealloc` artıyorsa ilk şüpheli budur.
5. **`toplevel` kayıtlarını toplamak.** `track = all` ile fonksiyon süreleri iki kez sayılır.
6. **auto_explain'de `log_timing = on` bırakmak**, ya da `log_min_duration = 0` ile prod'u loglara boğmak (log diski dolar, log I/O'su sorguları yavaşlatır).
7. **Parametreleri düşünmeden log'lamak** (KVKK).
8. **Lokaldeki EXPLAIN'e inanmak.** Prod'da plan farklı olabilir (istatistik, veri dağılımı, generic plan). Kanıt auto_explain'den gelir.
9. **Cache hit oranı yüksek = sorun yok sanmak.** 14.338 sayfa cache'ten de okunsa CPU'dur ve ölçeklenmez.

---

## 7. Prod kontrol listesi

- [ ] `shared_preload_libraries` içinde `pg_stat_statements` ve `auto_explain` var mı? (Sonradan eklemek restart ister: ilk kurulumda ekle.)
- [ ] `pg_stat_statements.max` yeterli mi, `pg_stat_statements_info.dealloc` artıyor mu?
- [ ] Metrikler snapshot farkı / exporter ile zaman serisi olarak tutuluyor mu?
- [ ] Haftalık "top 10 by total_exec_time" incelemesi var mı? Her deploy sonrası fark kontrolü?
- [ ] `auto_explain.log_timing = off`, `log_buffers = on`, `log_min_duration` SLA'ya göre mi?
- [ ] `auto_explain.log_parameter_max_length` kişisel veri politikasına uygun mu?
- [ ] `log_line_prefix` içinde `%a` (application_name) ve `%Q` (query_id) var mı?
- [ ] Her servis kendi `ApplicationName`'i ve tercihen kendi DB kullanıcısıyla mı bağlanıyor?
- [ ] İzleme kullanıcısında `pg_read_all_stats` rolü var mı (yoksa başkalarının sorgu metni `<insufficient privilege>`)?
- [ ] `track_io_timing = on` mu? (Önce `pg_test_timing`.)
- [ ] Liste parametreli sorgular `= ANY(?)` mi kullanıyor?

---

## 8. Mini quiz

1. pgss'te iki sorgu var: A `calls=10, mean=436 ms`; B `calls=300, mean=54 ms`. Önce hangisine bakarsın, neden? Hangi durumda diğerine öncelik verirsin?
2. Bir sorgu pgss'te ortalama 0,006 ms, ama uygulama tarafındaki trace'te bu çağrılar bir istekte toplam 400 ms tutuyor. Nasıl açıklarsın, pgss'te hangi kolonlara bakarak doğrularsın?
3. `SELECT count(*) FROM pg_stat_statements` = 4.987, `dealloc` her saat artıyor ve aynı sorgunun `IN ($1,...)` ile onlarca kaydı var. Sorun ne, iki ayrı etkisi ne, nasıl düzeltirsin?
4. `auto_explain.log_min_duration = '1s'`, `log_analyze = on`, `log_timing = on`. 3 ms'lik bir sorgu log'lanmaz. Yine de bir bedel öder mi? Hangi ayarla azaltırsın?
5. Sipariş servisi ve rapor job'ı aynı SQL'i farklı `/* app=... */` yorumlarıyla aynı DB kullanıcısından atıyor. pgss'te kaç kayıt görürsün, metinde hangi yorum olur? "Bu yükün ne kadarı rapordan?" sorusunu nasıl cevaplarsın?

### Alıştırma

`09-alistirma.sh` yeni bir yük koşturuyor (login, dashboard widget'ı, sıcak PK okuması, müşteri siparişleri). Önce `SELECT pg_stat_statements_reset();` çalıştır, sonra yükü koştur.

1. pgss ile sunucu zamanının çoğunu yiyen sorguyu bul. Yüzde kaç, çağrı başına kaç sayfa?
2. Gerçek bir parametreyle auto_explain planını yakala. Neden yavaş?
3. Düzelt ve aynı yükle **önce/sonra** rakamlarını ver.
4. Bonus: ikinci sıradaki sorgu için sayfa sayısını düşür. Süre de aynı oranda düşüyor mu? Neden?

Çözüm: `10-alistirma-cozum.sql` (önce kendin dene).

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. **B.** Toplam süre: A 4,4 s, B 16,3 s. B sunucunun kapasitesini yiyor ve büyük ihtimalle kullanıcı isteğinde (sık çağrılıyor). A'ya öncelik verdiğin durum: tek çağrısı bir SLA'yı/timeout'u deliyorsa (kullanıcıya dönen bir ekran 436 ms bekliyorsa) ya da kilit tutup başkalarını bekletiyorsa. Yani "toplam" kapasite, "ortalama/max" kullanıcı deneyimi sorusudur.
2. N+1. pgss sadece sunucu içi yürütme süresini ölçer; her çağrının round-trip'i (ağ, protokol, driver, havuzdan bağlantı) dışarıda kalır. 0,006 ms × 1 = önemsiz, ama 400 ms / (RTT ~0,5 ms) ≈ 800 çağrı. Doğrulama: `calls` çok yüksek, `rows/calls ≈ 1`, `shared_blks/calls` küçük (3 sayfa); aynı akıştaki ebeveyn sorgunun `rows` toplamı ile bu sorgunun `calls`'ı yakın. Çözüm: tek sorguda `= ANY(?)` / `JOIN FETCH`.
3. Her farklı IN listesi uzunluğu ayrı `queryid` (PG 17 ve öncesi). Etki 1: aynı sorgunun maliyeti onlarca kayda bölünür, hiçbiri top listeye girmez, gerçek pahalı sorgu görünmez. Etki 2: `max` dolar, en az çağrılan kayıtlar silinir (`dealloc`), diğer sorguların istatistiği de kaybolur; metin dosyası şişer. Düzeltme: `= ANY(?)` ile tek dizi parametresi; Hibernate'te en azından `in_clause_parameter_padding`; geçici olarak `pg_stat_statements.max` artırmak (restart).
4. Evet. `log_analyze = on` iken örneklenen **her** sorgu enstrümante edilir, çünkü eşiği aşıp aşmayacağı önceden bilinmez; `log_timing = on` her düğüm için saat okur. Demoda eşiğin altındaki 1M satırlık join 2 katından fazla yavaşladı. Azaltmak: `log_timing = off` (+15–20%), gerekirse `sample_rate < 1`. 3 ms'lik OLTP sorgusunda mutlak bedel küçüktür ama sıfır değildir.
5. **Tek kayıt.** Yorum `queryid`'yi değiştirmez, metinde ilk görülen sorgunun yorumu durur (belki de rapor job'ınki değil). pgss'ten bu ayrımı yapamazsın. Çözüm: servis başına ayrı DB kullanıcısı (pgss'te `userid` ayrı satır açar) ya da auto_explain log'u + `log_line_prefix` `%a` (ApplicationName) ile log tarafında ayırmak.

</details>

<details>
<summary><b>Alıştırma çözümü (ölçümler benim makinemden, <code>10-alistirma-cozum.sql</code>)</b></summary>

**1.** Toplam süre sıralaması:

```
 calls | toplam_ms | ort_ms | yuzde | sorgu
  2000 |     60641 | 30.321 |  97.3 | SELECT id, name FROM ders10.customers WHERE lower(email) = l...
   400 |      1596 |  3.989 |   2.6 | SELECT status, count(*) FROM ders10.orders WHERE created_at ...
 20000 |        86 |  0.004 |   0.1 | SELECT id, name, city FROM ders10.customers WHERE id = $1
```

Login sorgusu sunucu zamanının **%97,3**'ü, çağrı başına **1.132 sayfa** (customers tablosunun tamamı) ve 1 satır.

**2.** auto_explain:

```
Query Parameters: $1 = 'User4711@Example.com'
Seq Scan on customers  (cost=0.00..2632.00 rows=500 width=21) (actual rows=1 loops=1)
  Filter: (lower(email) = 'user4711@example.com'::text)
  Rows Removed by Filter: 99999
  Buffers: shared hit=1132
```

Kolonda fonksiyon (Ders 09): `lower(email)` için index yok. `rows=500` tahmini de şüpheli: ifade için istatistik olmadığından planner varsayılan %0,5 seçiciliği kullanıyor.

**3.** `CREATE INDEX CONCURRENTLY customers_lower_email_idx ON ders10.customers (lower(email));` + `ANALYZE ders10.customers;` (expression index'i oluşturunca ANALYZE ifadenin istatistiğini de toplar, tahmin `rows=1` olur).

```
Bitmap Heap Scan on customers  (actual rows=1 loops=1)
  Buffers: shared hit=4
  ->  Bitmap Index Scan on customers_lower_email_idx
```

Aynı yük: **30,3 ms → 0,011 ms**, **1.132 → 4 sayfa/çağrı**, toplam 60.641 ms → 22 ms. Daha kalıcı çözüm: e-postayı yazarken küçük harfe çevirip saklamak ve düz `UNIQUE` index (ya da `citext`). Login'de büyük/küçük harf farkıyla iki hesap açılmasını da önler.

**4.** Widget: `(created_at) INCLUDE (status)` covering index + `VACUUM` → Index Only Scan, `Heap Fetches: 0`. **405 → 81 sayfa** (5 kat), ama süre **3,99 → 2,91 ms** (sadece %27). Çünkü bu sorgu zaten cache'ten okuyordu; asıl iş 19.378 satırı saymak (CPU). Sayfa sayısı I/O baskısını ve cache'i rahatlatır ama süre her zaman aynı oranda düşmez. Bu widget için gerçek çözüm: sonucu birkaç saniye cache'lemek ya da sayaç tablosu. Şimdi top listede birinci bu sorgu (%91), ama toplam 1,2 saniye: **artık dokunmaya değer mi** sorusunu sor.

</details>
