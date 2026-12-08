# Ders 01 — PostgreSQL'in İç Yapısı: Page, Tuple, MVCC ve WAL

> ⏱️ Süre: ~30 dk (15 dk okuma + 15 dk demo)  
> 🎯 Hedef: Bundan sonraki her konunun (index, VACUUM, partitioning, replikasyon, Debezium) temelindeki 3 mekanizmayı **kendi gözünle** görmek.

Senior ile mid arasındaki fark çoğu zaman şu: mid "UPDATE bir satırı değiştirir" der, senior "UPDATE yeni bir satır versiyonu yazar, eskisini ölü bırakır, index'lere yeni kayıt ekleyebilir ve bunların hepsini önce WAL'a yazar" der. Bu cümlenin her parçası prod'da bir sorun sınıfına karşılık geliyor: bloat, yazma şişmesi (write amplification), replikasyon gecikmesi, disk dolması.

---

## 0. Hazırlık

```bash
docker compose up -d          # repo kökünde: PostgreSQL 17, wal_level=logical
psql -h localhost -U postgres -d dersler -f lessons/01-postgresql-ic-yapisi-mvcc-wal/01-setup.sql
```

`01-setup.sql` 100.000 satırlık bir `accounts` tablosu kurar ve demoyu bozmaması için **sadece bu tabloda** autovacuum'u kapatır (prod'da bunu yapma!).

> Bu dersteki çıktılar PostgreSQL 16.15 üzerinde gerçekten çalıştırılarak alındı. Senin makinende xid/LSN değerleri farklı olur, ama oranlar ve davranış aynı kalır.

---

## 1. Page (sayfa): her şeyin birimi 8 KB

PostgreSQL bir tabloyu (**heap**) diskte 8 KB'lık sayfalar halinde saklar. Okuma, yazma, cache (shared_buffers), WAL'daki full page image... hepsi sayfa bazında çalışır. `EXPLAIN (BUFFERS)` çıktısında gördüğün `shared hit=…` sayıları da sayfa sayısıdır.

```
 block_size |  bytes  | pages | reltuples | rows_per_page
------------+---------+-------+-----------+---------------
 8192       | 5218304 |   637 |    100000 |         157.0
```

Bir sayfanın içi:

```
+-------------------+  0
| Page header       |
| ItemId dizisi →   |  (lp 1, lp 2, ... her biri tuple'ın sayfa içi adresi)
|        ...        |  ← lower
|    boş alan       |
|        ...        |  ← upper
|  ← tuple'lar      |  (sayfanın sonundan başa doğru dolar)
+-------------------+  8192
```

```sql
SELECT lower, upper FROM page_header(get_raw_page('accounts', 0));
--  lower | upper
--    652 |   656      ← arada sadece 4 byte boş: sayfa DOLU (fillfactor varsayılanı 100)
```

**`ctid` = (sayfa_no, item_no)**: bir satır versiyonunun fiziksel adresi. Index'ler satırları bu adresle gösterir. Bunu aklında tut, 3. bölümde çok önemli olacak.

---

## 2. Tuple ve MVCC: UPDATE aslında "INSERT + işaretle"dir

Her satır versiyonunun (tuple) başlığında gizli kolonlar var:

| Kolon | Anlamı |
|-------|--------|
| `xmin` | Bu versiyonu **yaratan** transaction id |
| `xmax` | Bu versiyonu **silen/güncelleyen** transaction id (0 = hâlâ canlı) |
| `ctid` | Fiziksel adres; eski versiyonda yeni versiyonu gösterir (zincir) |

`02-mvcc-demo.sql` çıktısı:

```
--- UPDATE öncesi
 ctid  | xmin | xmax | id | balance
 (0,1) |  735 |    0 |  1 | 1000.00

--- txid 737 içinde UPDATE sonrası
   ctid    | xmin | xmax | id | balance
 (636,149) |  737 |    0 |  1 |  900.00       ← YENİ versiyon, başka sayfada!

--- sayfa 0'a pageinspect ile bakınca
 lp | t_xmin | t_xmax |  t_ctid
  1 |    735 |    737 | (636,149)            ← ESKİ versiyon hâlâ diskte, "737 beni öldürdü" diyor
```

Okuma kuralı (basitleştirilmiş): bir transaction bir tuple'ı **görür** eğer `xmin` commit edilmiş ve snapshot'ından önceyse, `xmax` ya boşsa ya da henüz görünür olmayan bir transaction'a aitse. İşte bu sayede:

- **Okuyucular yazanları, yazanlar okuyucuları bloklamaz.** (Oracle'ın undo'su yerine PostgreSQL eski versiyonu tablonun içinde tutar.)
- Bedeli: **ölü tuple'lar** (dead tuples). Birinin onları temizlemesi lazım → **VACUUM**.

### Tüm tabloyu güncellersen ne olur?

```
 once_boyut  : 5096 kB
 UPDATE 100000
 sonra_boyut : 10192 kB                 ← tablo İKİ KATINA çıktı

 tuple_count | dead_tuple_count | dead_pct
      100000 |           100000 |     45.9

 VACUUM sonrası boyut: 10192 kB         ← dosya KÜÇÜLMEDİ
 tuple_count | dead_tuple_count | free_pct
      100000 |                0 |     49.8   ← ama alanın yarısı artık yeniden kullanılabilir
```

**Prod dersi:** `UPDATE big_table SET status = ...` gibi tek seferlik toplu güncellemeler tabloyu ve index'leri şişirir. Normal `VACUUM` alanı işletim sistemine geri vermez, sadece yeniden kullanılabilir yapar. Geri almak için `VACUUM FULL` (tabloyu **kilitler**!) ya da `pg_repack` gerekir. Toplu güncellemeyi **batch'ler halinde** yap (ör. 5.000'er satır + arada VACUUM'a fırsat ver).

---

## 3. HOT update ve fillfactor: index'leri kurtaran optimizasyon

Normal (non-HOT) bir UPDATE'te yeni versiyonun `ctid`'i değişir. Bu yüzden **tablonun tüm index'lerine** yeni kayıt eklenir. 5 index'li bir tabloda 1 satır güncellemek = 1 heap yazması + 5 index yazması.

**HOT (Heap-Only Tuple)** update şu iki şart sağlanırsa olur:
1. Hiçbir **index'li kolonun değeri** değişmemiş,
2. Yeni versiyon **aynı sayfaya** sığıyor.

O zaman index'lere dokunulmaz; eski tuple aynı sayfadaki yeni tuple'ı gösterir.

Sorun: varsayılan `fillfactor = 100`, yani sayfalar ağzına kadar dolu → yeni versiyona yer yok → HOT olmaz. `03-hot-fillfactor.sql` aynı UPDATE'i iki tabloda çalıştırır (sadece `balance` değişiyor, index'li değil):

```
   relname   | n_tup_upd | n_tup_hot_upd | hot_orani_pct
 accounts    |     10000 |             9 |           0.1   ← fillfactor 100
 accounts_ff |     10000 |          2560 |          25.6   ← fillfactor 80
```

%25,6 düşük görünebilir. Sebebi şu: demoda her sayfadaki satırların **hepsini** art arda güncelledik, sayfadaki %20'lik boşluk da yaklaşık 1/4'üne yetti. Gerçek OLTP iş yükünde bir sayfadaki birkaç satır güncellenir ve sayfa içi temizlik (pruning) alanı geri kazandırır. O yüzden sık güncellenen tablolarda HOT oranı genellikle %80-95'e çıkar.

**Prod dersi:**
- Sık UPDATE alan tablolar (sipariş durumu, bakiye, session, outbox) için `fillfactor = 70–90` düşün.
- Sık güncellenen bir kolona "belki lazım olur" diye index koyma. O index tüm UPDATE'leri non-HOT yapar.
- İzleme sorgusu: `n_tup_hot_upd / n_tup_upd` oranı düşük ve tablo güncelleme yoğunsa, bu bir sinyaldir.

---

## 4. WAL (Write-Ahead Log): önce günlük, sonra veri

Kural basit: **bir sayfa değişikliği diske yazılmadan önce, onu anlatan WAL kaydı diske yazılmış (fsync) olmalı.** COMMIT dediğinde PostgreSQL veri dosyalarını değil, WAL'ı flush eder. Çökme olursa son checkpoint'ten itibaren WAL tekrar oynatılır (redo).

WAL şunların da **tek kaynağıdır**:
- Çökme kurtarma (crash recovery)
- Fiziksel replikasyon (standby'lar WAL'ı stream eder)
- PITR / backup (arşivlenen WAL)
- **Logical decoding → Debezium / CDC** (`wal_level = logical`) — 24-27. derslerde bunun üzerine kuracağız.

Her WAL kaydının adresi **LSN**'dir (Log Sequence Number, ör. `0/4D43D38`). İki LSN farkı = üretilen WAL byte'ı. Replikasyon lag'i, Debezium slot lag'i hep LSN farkıyla ölçülür.

### Full Page Write (FPI): checkpoint'ten sonraki ilk dokunuş pahalıdır

`full_page_writes = on` iken checkpoint'ten sonra bir sayfaya **ilk** dokunulduğunda, WAL'a o sayfanın **8 KB'lık tam imajı** yazılır (yarım yazılmış sayfa / torn page koruması). `04-wal-demo.sql`:

```
 CHECKPOINT; sonra 10.000 satır UPDATE  → 3195 kB WAL
 Aynı UPDATE, checkpoint olmadan tekrar → 2289 kB WAL   (~%30 daha az)
```

İlk UPDATE neden daha pahalı? Checkpoint'ten sonra o sayfalara ilk kez dokunuldu, bu yüzden WAL'a tam sayfa imajları (FPI) da yazıldı. pg_walinspect ile WAL kayıt türlerine bakınca:

```
 resource_manager | record_type | adet | toplam  | fpi_toplam
 Heap             | LOCK        | 9936 | 1020 kB | 496 kB
 Heap             | UPDATE      | 9872 | 934 kB  | 0 bytes
 Btree            | INSERT_LEAF | 7725 | 661 kB  | 178 kB
 Btree            | INSERT_POST | 2211 | 338 kB  | 196 kB
```

Bu tabloda 3 senior seviyesi gözlem var:
1. **Btree INSERT kayıtları:** UPDATE yaptık, ama index'e de yazıldı. Sayfa dolu olduğu için update non-HOT oldu ve primary key index'ine yeni kayıt girdi. Index ne kadar çoksa WAL o kadar artar.
2. **Heap LOCK kayıtları:** Yeni versiyon başka sayfaya giderken PostgreSQL eski tuple'ı önce "kilitli" işaretleyip bunu ayrıca WAL'a yazar. Bu da non-HOT update'in gizli bir maliyeti.
3. **fpi_toplam:** Checkpoint'ler çok sıksa (küçük `max_wal_size`) FPI oranı artar ve WAL hacmi katlanır. 21. ve 22. derslerde bunu ayarlayacağız.

**Prod dersi:** WAL hacmi = disk I/O + replikasyon trafiği + arşiv depolama + Debezium'un okuması gereken veri. Gereksiz index ve sık checkpoint, hepsini birden büyütür.

---

## 5. Uzun transaction: VACUUM'u kör eden sessiz katil

VACUUM bir ölü tuple'ı ancak **hiçbir açık snapshot'ın onu göremeyeceği** kesinleşince silebilir. Açık kalan tek bir transaction, tüm veritabanında o andan sonraki ölü satırların temizlenmesini durdurur. `05-uzun-transaction.sql` (iki terminal):

```
-- Terminal A: REPEATABLE READ transaction açık
-- Terminal B: 20.000 satır UPDATE + VACUUM VERBOSE
tuples: 78 removed, 105079 remain, 20000 are dead but not yet removable
                                    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
-- Suçluyu bul:
 pid | state  | tx_suresi       | backend_xmin | son_sorgu
 356 | active | 00:00:02.128557 |          745 | BEGIN ISOLATION LEVEL REPEATABLE READ; ...

-- Terminal A COMMIT ettikten sonra:
tuples: 20000 removed, 87960 remain, 0 are dead but not yet removable
```

Prod'da bu genellikle şu şekilde görünür:
- `idle in transaction` durumunda bekleyen bir bağlantı (uygulama transaction açtı, sonra HTTP çağrısı yapıyor ya da exception sonrası bağlantıyı düzgün kapatmadı),
- saatlerce süren bir rapor sorgusu,
- **unutulmuş bir replication slot ya da durmuş bir Debezium connector.** Bu da WAL'ı ve `catalog_xmin`'i tutar. 27. derste ayrıntısıyla göreceğiz.

---

## 6. Spring Boot tarafında yapman gerekenler

### 6.1 Transaction içinde dış çağrı yapma

```java
// ❌ KÖTÜ: transaction (ve snapshot + row lock + DB bağlantısı) HTTP çağrısı boyunca açık
@Transactional
public void approve(long orderId) {
    Order order = orderRepository.findById(orderId).orElseThrow();
    paymentClient.charge(order);          // 2 sn - 30 sn sürebilir
    order.setStatus(Status.APPROVED);
}

// ✅ İYİ: dış çağrı transaction dışında, DB işi kısa ve net
public void approve(long orderId) {
    Order order = orderQueryService.get(orderId);       // readOnly, kısa
    PaymentResult result = paymentClient.charge(order); // transaction yok
    orderCommandService.markApproved(orderId, result);  // kısa @Transactional
}
```

Daha da iyisi: durumu DB'ye yaz, ödeme çağrısını **outbox + Debezium** ile asenkron yap (26. ders).

### 6.2 Open Session In View'ı kapat

```yaml
spring:
  jpa:
    open-in-view: false     # Spring Boot varsayılanı true ve açılışta uyarı loglar
```

Açık kalırsa bağlantı HTTP isteğinin sonuna (view render edilene) kadar elde tutulur. Pool tükenir ve lazy-load sorguları controller katmanına kayar.

### 6.3 DB tarafında emniyet kemeri

```sql
-- Uygulama kullanıcısı için (rol seviyesinde):
ALTER ROLE app_user SET idle_in_transaction_session_timeout = '30s';
ALTER ROLE app_user SET statement_timeout = '15s';
```

```yaml
spring:
  datasource:
    hikari:
      maximum-pool-size: 20
      max-lifetime: 1800000      # 30 dk; DB/LB timeout'undan kısa olmalı
      leak-detection-threshold: 20000   # 20 sn'den uzun tutulan bağlantıyı logla (dev/staging)
```

### 6.4 Toplu güncellemeleri batch'le

```java
// ❌ Tek dev UPDATE: tablo + index'ler 2 katına çıkar, tek uzun transaction
jdbcTemplate.update("UPDATE accounts SET status = 'ARCHIVED' WHERE created_at < ?", cutoff);

// ✅ Küçük parçalar halinde, her biri ayrı ve kısa transaction
int updated;
do {
    updated = transactionTemplate.execute(tx -> jdbcTemplate.update("""
        UPDATE accounts SET status = 'ARCHIVED'
        WHERE id IN (SELECT id FROM accounts
                     WHERE created_at < ? AND status <> 'ARCHIVED'
                     LIMIT 5000)
        """, cutoff));
} while (updated > 0);
```

### 6.5 Hibernate ve HOT

Hibernate varsayılan olarak UPDATE'te **tüm kolonları** yazar. Bu HOT'u **bozmaz**, çünkü PostgreSQL index'li kolonun *değerinin* değişip değişmediğine bakar. Ama WAL ve ağ trafiği artar. Geniş tablolarda `@DynamicUpdate` sadece değişen kolonları yazar. Asıl HOT katili, sık değişen bir kolona konmuş index'tir.

---

## 7. Sık yapılan hatalar

| Hata | Sonuç |
|------|-------|
| "Disk doldu, `DELETE` yapalım" | DELETE de ölü tuple üretir, disk hemen boşalmaz. Arşiv için partition + `DROP/DETACH` (13-14. ders) |
| Autovacuum'u "performans için" kapatmak | Bloat ve sonunda XID wraparound riski (17. ders) |
| Her kolona index | Non-HOT update, WAL şişmesi, yazma yavaşlar |
| `idle in transaction` bağlantıları görmezden gelmek | VACUUM durur, tablolar şişer |
| Kullanılmayan replication slot'u bırakmak | WAL birikir, disk dolar, DB durur (24. ve 27. ders) |

---

## 8. Prod kontrol listesi

```sql
-- 1) En çok ölü tuple'a sahip tablolar
SELECT relname, n_live_tup, n_dead_tup,
       round(100.0 * n_dead_tup / nullif(n_live_tup + n_dead_tup, 0), 1) AS dead_pct,
       last_autovacuum
FROM pg_stat_user_tables ORDER BY n_dead_tup DESC LIMIT 10;

-- 2) HOT oranı düşük, update'i yoğun tablolar
SELECT relname, n_tup_upd, n_tup_hot_upd,
       round(100.0 * n_tup_hot_upd / nullif(n_tup_upd, 0), 1) AS hot_pct
FROM pg_stat_user_tables WHERE n_tup_upd > 10000 ORDER BY hot_pct NULLS FIRST LIMIT 10;

-- 3) Uzun / idle-in-transaction oturumlar
SELECT pid, usename, application_name, state, now() - xact_start AS tx_suresi
FROM pg_stat_activity
WHERE xact_start < now() - interval '5 minutes' ORDER BY xact_start;

-- 4) WAL tutan replication slot'lar
SELECT slot_name, active,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS tutulan_wal
FROM pg_replication_slots;
```

- [ ] `idle_in_transaction_session_timeout` ve `statement_timeout` rol seviyesinde ayarlı
- [ ] `spring.jpa.open-in-view=false`
- [ ] Sık güncellenen tablolarda fillfactor gözden geçirildi
- [ ] Toplu UPDATE/DELETE işleri batch'li
- [ ] Ölü tuple, uzun transaction ve slot lag için alarm var

---

## 9. Mini quiz

1. `UPDATE accounts SET balance = 0 WHERE id = 1;` sonrası diskte bu satırın kaç versiyonu vardır? Eski versiyonun `xmax`'ında ne yazar?
2. Bir tabloda `fillfactor = 100` ve sadece index'siz bir kolon güncelleniyor. Update neden yine de HOT olmayabilir?
3. VACUUM sonrası tablo boyutu neden küçülmez? Küçültmek için hangi seçenekler var ve bedelleri ne?
4. `idle in transaction` durumunda 2 saattir bekleyen bir bağlantı, alakasız başka bir tabloyu nasıl etkiler?
5. Checkpoint'ten hemen sonra yapılan yazmalar neden daha fazla WAL üretir?

## 10. Alıştırma

`orders` tablosu oluştur: `id`, `customer_id`, `status`, `updated_at`. Üzerinde `customer_id` ve `status` index'leri olsun, 200.000 satır ekle. Sonra:
1. 20.000 siparişin `updated_at`'ini güncelle. HOT oranını ve üretilen WAL'ı ölç.
2. Aynı 20.000 siparişin `status`'unu güncelle. HOT oranını ve WAL'ı tekrar ölç.
3. Tabloyu `fillfactor = 80` ile yeniden kur (`ALTER TABLE ... SET (fillfactor=80); VACUUM FULL orders;`) ve 1. adımı tekrarla.

Üç sonucu karşılaştır. Hangi kolona index koymanın yazma maliyeti en yüksek, açıkla.

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. **İki** versiyon. VACUUM temizleyene kadar eski versiyon diskte kalır. Eski versiyonun `xmax`'ında UPDATE'i yapan transaction'ın id'si yazar, `ctid`'i de yeni versiyonu gösterir.
2. Çünkü HOT için yeni versiyonun **aynı sayfaya sığması** gerekir. `fillfactor = 100` ile sayfalar dolu olduğundan yeni versiyon başka sayfaya gider ve index'lere de yeni kayıt eklenir.
3. Normal VACUUM ölü alanı yeniden kullanılabilir olarak işaretler, dosyayı kesmez (dosyanın en sonundaki tamamen boş sayfalar hariç). `VACUUM FULL` tabloyu yeniden yazar ama süre boyunca `ACCESS EXCLUSIVE` kilit tutar, yani okuma da bloklanır. `pg_repack` ise neredeyse kilitsiz çalışır ama ek disk alanı ve bir eklenti ister.
4. O bağlantının snapshot'ı (`backend_xmin`) tüm veritabanı için "removable cutoff"u geride tutar. Bu yüzden **tüm tablolarda** o andan sonra oluşan ölü tuple'lar temizlenemez ve bloat birikir.
5. `full_page_writes` yüzünden. Checkpoint'ten sonra bir sayfaya ilk dokunulduğunda WAL'a o sayfanın 8 KB'lık tam imajı yazılır. Aynı sayfaya sonraki dokunuşlarda sadece değişiklik kaydı yazılır.

</details>

<details>
<summary><b>Alıştırma ipucu</b></summary>

WAL ölçümü için `SELECT pg_current_wal_lsn() AS a \gset` ... `SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'a'));`. HOT oranı için `pg_stat_user_tables.n_tup_hot_upd` (ölçmeden önce `pg_stat_reset_single_table_counters`). Beklenti: `status` index'li olduğu için 2. adım hiçbir zaman HOT olmaz ve iki index'e de yazar.

</details>

---

**Sonraki ders:** 02 — EXPLAIN ve EXPLAIN (ANALYZE, BUFFERS) okumak.
