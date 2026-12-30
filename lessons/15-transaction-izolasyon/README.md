# Ders 15 — Transaction izolasyon seviyeleri, anomaliler ve Spring `@Transactional`

> ⏱️ Süre: ~30 dk (20 dk okuma + 10 dk demo)  
> 🎯 Hedef: PostgreSQL'in üç gerçek izolasyon seviyesinin **snapshot'ı ne zaman aldığını** bilmek. Lost update, write skew, phantom gibi anomalileri iki oturumla kendi gözünle üretmek. `40001` hatasının hata değil, **"tekrar dene" sinyali** olduğunu anlamak. Spring'de izolasyonu ve retry'ı doğru katmana koymak.

Ders 1'de MVCC'yi gördük: her satır versiyonunun `xmin`/`xmax`'ı var ve bir sorgu hangi versiyonu göreceğine **snapshot**'a bakarak karar veriyor. İzolasyon seviyesi aslında tek bir soruya verilen cevap: **snapshot ne zaman alınır ve bir çakışma olduğunda ne yapılır?**

**Prod'da ne patlar?**

- Stok düşen endpoint `findById → setStock(stock - 1) → save` yapıyor. Varsayılan READ COMMITTED'da. Kampanya günü 8 eşzamanlı istekle 4.000 satıştan sadece **585'i** sayaca yansıdı (4. bölüm, gerçek ölçüm). Hata yok, log yok, sessizce yanlış veri.
- "Vardiyada en az bir nöbetçi kalmalı" kuralı Java'da `count >= 2` kontrolüyle yazılmış. İki doktor aynı anda nöbetten çıkıyor, iki transaction da kuralı "doğru" kontrol ediyor ve vardiya **nöbetçisiz** kalıyor (3.1). REPEATABLE READ bile bunu engellemez.
- Biri "güvenli olsun" diye Hikari'de `transaction-isolation: TRANSACTION_SERIALIZABLE` açıyor. Retry kodu yok. Yük altında kullanıcılar `could not serialize access` 500'leri görmeye başlıyor.
- Retry eklenmiş ama `@Retryable` ile `@Transactional` **aynı metotta**. Retry, hatalı transaction'ın içinde tekrar denemeye çalışıyor ve her deneme `25P02 current transaction is aborted` alıyor.
- SERIALIZABLE'a geçildi ama sorgulanan kolonda index yok. Seq scan bütün tabloya SIRead lock koyuyor; birbiriyle hiç ilgisi olmayan iki vardiyanın işlemleri birbirini iptal ediyor (Bölüm 5.2: **false positive**).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/15-transaction-izolasyon
psql -h localhost -U postgres -d dersler -f 01-setup.sql                 # ~3 sn
psql -h localhost -U postgres -d dersler -f 02-anomaliler.sql            # iki oturum (dblink)
psql -h localhost -U postgres -d dersler -f 03-serializable-kilitler.sql # SIRead lock'lar, false positive
PSQL_CONN="-h localhost -U postgres" ./04-pgbench-lost-update.sh         # 8 istemci, ~15 sn
# alıştırma: 05-alistirma.sql, çözüm: 06-alistirma-cozum.sql
```

| Tablo | Satır | Not |
|---|---|---|
| `ders15.accounts` | 200.000 (17 MB) | Bakiye, `CHECK (balance >= 0)` |
| `ders15.on_call` | 40.000 (20.000 vardiya × 2 doktor) | Write skew klasiği. Bilerek `shift_id` index'i yok (5. bölümde ekleniyor) |
| `ders15.counters` | 1 | Lost update için stok sayacı |

**İki oturum nasıl?** Anomaliler iki eşzamanlı transaction ister. Elle iki terminal açmak yerine `dblink` ile ikinci bir bağlantı ("oturum B") açıyorum. `psql` oturumu A, `dblink('b', ...)` oturum B. Böylece her adım tek bir dosyada, deterministik sırayla çalışıyor. İstersen aynı komutları iki `psql` penceresinde elle de yapabilirsin.

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `wal_level=logical`, `max_parallel_workers_per_gather=0`) gerçekten çalıştırılarak alındı, okunurluk için kısaltıldı. Docker daemon'u ortamda çalışmadığı için repodaki `postgres:17` compose'u yerine `initdb` + `pg_ctl` ile kurduğum PG 16'yı kullandım. Bu dersteki her davranış (RC/RR/SSI semantiği, `pgbench --max-tries` PG15+) PG 17'de aynı. tps değerleri makineye göre değişir; anomaliler ve hata kodları değişmez.

---

## 1. Zihin modeli: üç seviye, iki soru

SQL standardı dört seviye tanımlar. PostgreSQL'de fiilen **üç** tane var: `READ UNCOMMITTED` istersen sana `READ COMMITTED` verir. PostgreSQL'de dirty read **hiçbir seviyede yok**.

| | Snapshot ne zaman alınır? | Başkası benim okuduğum/yazacağım satırı değiştirip commit ederse? |
|---|---|---|
| **READ COMMITTED** (varsayılan) | **Her ifadenin başında** yeni snapshot | Yazarken: satır kilidini bekler, sonra **satırın en yeni haline** WHERE'i tekrar uygular ve devam eder (EvalPlanQual) |
| **REPEATABLE READ** | Transaction'daki **ilk ifadede**, bir kez | Yazarken: bekler, öteki commit ettiyse **`40001` could not serialize access due to concurrent update** |
| **SERIALIZABLE** | RR ile aynı | RR'ye ek olarak okuma→yazma bağımlılıklarını izler (SSI). Seri bir sıraya dizilemeyen bir desen görürse birini **`40001`** ile iptal eder, çoğu zaman COMMIT anında |

Anomali tablosu (PostgreSQL'e özgü, standart tablonun daha katısı):

| Anomali | READ COMMITTED | REPEATABLE READ | SERIALIZABLE |
|---|---|---|---|
| Dirty read | yok | yok | yok |
| Non-repeatable read | **var** | yok | yok |
| Phantom read | **var** | yok (standart izin verir, PG vermez) | yok |
| Lost update (uygulamada oku-hesapla-yaz) | **var** | yok (`40001`) | yok (`40001`) |
| Write skew | **var** | **var** | yok (`40001`) |

İki kritik çıkarım:

1. **RR ve SERIALIZABLE'da `40001` normal iş akışının parçasıdır.** Bu seviyeleri seçmek, "retry yazacağım" demektir. Retry'sız RR/SERIALIZABLE, veri kaybını 500 hatasına çevirmekten başka bir şey yapmaz.
2. **READ COMMITTED'da tek bir `UPDATE ... WHERE` güvenlidir**, uygulamadaki "önce oku, sonra yaz" güvenli değildir. RC'de doğruluğu ifadenin içine koyarsın (atomik UPDATE, `FOR UPDATE`, constraint).

---

## 2. READ COMMITTED vs REPEATABLE READ: snapshot'ı gör

`02-anomaliler.sql`, bölüm 1. Oturum B her seferinde autocommit ile `balance - 300` yapıyor:

```
===== 1.1 READ COMMITTED: non-repeatable read =====
    adim     | balance
-------------+---------
 A ilk okuma | 1000.00
 dblink_exec : UPDATE 1                       <- B commit etti
 A ikinci okuma |  700.00                     <- aynı transaction, farklı sonuç

===== 1.2 REPEATABLE READ: aynı senaryo =====
 A ilk okuma    | 1000.00
 dblink_exec : UPDATE 1
 A ikinci okuma | 1000.00                     <- snapshot ilk ifadede donduruldu
 commit sonrası |  700.00                     <- transaction bitince gerçeği görüyor

===== 1.3 Phantom: RC görür, RR görmez =====
 RC once  | 0      -> B INSERT eder ->  RC sonra | 1
 RR once  | 0      -> B INSERT eder ->  RR sonra | 0
```

**Nasıl okunur:** RC'de her `SELECT` yeni bir snapshot alır, yani "transaction" sadece yazmaları gruplar, okumaları değil. Aynı transaction'da iki kez `SUM(balance)` alan bir rapor iki farklı dünya görebilir. RR'de snapshot **ilk ifadede** alınır (`BEGIN` anında değil!). Rapor, dışa aktarma, "bu sayfadaki toplamlar tutarlı olsun" gibi okumaya dayalı işler için RR doğal seçimdir ve salt okuyan bir transaction'da **asla 40001 almazsın**.

> 💡 RR'de snapshot ilk ifadede alındığı için `BEGIN ISOLATION LEVEL REPEATABLE READ` dedikten sonra 30 saniye beklersen, snapshot o 30 saniyenin sonundaki dünyadır.

---

## 3. Lost update: en sık görülen prod veri kaybı

### 3.1 READ COMMITTED + uygulamada oku-hesapla-yaz

Spring Data JPA'da `account.setBalance(account.getBalance() + 100)` tam olarak bu. İki istek de 1000 okur, ikisi de 1100 yazar:

```
===== 2.1 LOST UPDATE (READ COMMITTED, uygulamada oku-hesapla-yaz) =====
 b_okudu : 1000.00
 A: UPDATE 1, COMMIT                        (1100)
 B: UPDATE 1, COMMIT                        (1100, kendi okuduğuyla)
     not_      | balance
---------------+---------
 beklenen 1200 | 1100.00                    <- A'nın +100'ü kayboldu, kimse hata almadı
```

### 3.2 Aynısı REPEATABLE READ'de

```
===== 2.2 Aynısı, B REPEATABLE READ =====
NOTICE:  could not serialize access due to concurrent update
 b_update : ERROR
      not_      | balance
----------------+---------
 B retry etmeli | 1100.00
```

RR, B'nin snapshot'ı alındıktan sonra satırın değiştiğini fark ediyor ve yazmayı reddediyor. Veri kaybolmuyor ama B'nin işi **yapılmadı**. B transaction'ı baştan (yeni snapshot ile, 1100 okuyarak) tekrar çalıştırmalı. İşte retry bu.

### 3.3 READ COMMITTED'ın sürprizi: tek ifadede WHERE yeniden değerlendirilir

Bakiye 150. A ve B aynı anda "bakiye ≥ 100 ise 100 çek" diyor:

```sql
UPDATE accounts SET balance = balance - 100 WHERE id = 2 AND balance >= 100;
```

```
===== 2.3 READ COMMITTED tek ifade: UPDATE ... WHERE yeniden değerlendirilir =====
-- A UPDATE etti, commit etmedi. B'nin durumu:
  pid  | wait_event_type |  wait_event   | state  | query
-------+-----------------+---------------+--------+---------------------------------
 13520 | Lock            | transactionid | active | UPDATE accounts SET balance = ...
-- A COMMIT etti:
  sonuc
----------
 UPDATE 0                                    <- B satırın YENİ halini (50) gördü, WHERE tutmadı
       not_       | balance
------------------+---------
 negatife düşmedi |   50.00
```

**Nasıl okunur:** B, A'nın satır kilidini bekliyor (`wait_event = transactionid`: A'nın transaction ID'sinin bitmesini bekliyor). A commit edince B, kendi snapshot'ında 150 olarak gördüğü satırı **atlamıyor**: satırın en yeni versiyonunu alıp `balance >= 100` koşulunu **onun üzerinde** tekrar değerlendiriyor (PostgreSQL kaynaklarında adı EvalPlanQual). Sonuç `UPDATE 0`. Uygulama `affectedRows == 0` ise "yetersiz bakiye" der.

Bu yüzden RC'de **koşullu atomik UPDATE** en ucuz ve en doğru desendir. Bedeli: aynı ifadenin içindeki **diğer** tablolar/satırlar eski snapshot'tan okunur. Yani `UPDATE a ... WHERE x IN (SELECT ... FROM b)` gibi karmaşık ifadelerde RC'nin bu davranışı garip sonuçlar üretebilir. Kural: kontrolü güncellenen satırın kendi kolonlarına koy.

---

## 4. Ölçüm: 8 istemci, 4.000 artış, kaç tanesi kaldı?

`04-pgbench-lost-update.sh`: 8 istemci × 500 transaction, her biri sayaca +1. Beklenen son değer **4000**.

```
=== rc_rmw ===                       (RC, SELECT \gset + UPDATE value = :value + 1)
  number of transactions actually processed: 4000/4000
  number of failed transactions: 0 (0.000%)
  tps = 2385
  son değer: 585 (beklenen 4000)                 <- %85 kayıp, sıfır hata
=== for_update ===                   (RC, SELECT ... FOR UPDATE + UPDATE)
  tps = 1736
  son değer: 4000
=== atomic ===                       (UPDATE value = value + 1)
  tps = 4196
  son değer: 4000
=== rr_rmw --max-tries=1 ===         (RR, retry yok)
  number of transactions actually processed: 751/4000
  number of failed transactions: 3249 (81.225%)
  son değer: 751                                 <- veri doğru ama işlerin %81'i reddedildi
=== rr_rmw --max-tries=1000 ===      (RR + retry)
  number of transactions retried: 2192 (54.800%)
  total number of retries: 17039
  tps = 1460
  son değer: 4000
=== ser_rmw --max-tries=1000 ===     (SERIALIZABLE + retry)
  number of transactions retried: 2165 (54.125%)
  total number of retries: 16880
  tps = 1381
  son değer: 4000
```

| Desen | Doğru mu? | tps | Yorum |
|---|---|---|---|
| RC + oku-hesapla-yaz | **Hayır** (585/4000) | 2385 | Hızlı ve yanlış. Prod'daki varsayılan JPA kodu bu |
| RC + `FOR UPDATE` | Evet | 1736 | Pesimistik: sırayla bekletir, retry gerekmez |
| **RC + atomik UPDATE** | Evet | **4196** | En hızlı ve doğru. Mümkünse hep bu |
| RR, retry yok | Veri doğru, iş kaybı %81 | 1480 | Kullanıcıya 500 |
| RR + retry | Evet | 1460 | 4000 iş için **17.039 retry**. Tek satırda yoğun çekişmede pahalı |
| SERIALIZABLE + retry | Evet | 1381 | RR'ye benzer, biraz daha pahalı |

**Ders:** Yüksek çekişmeli tek bir satır (stok, sayaç, bakiye) için izolasyonu yükseltmek çözüm değil, **ifadeyi atomik yapmak** çözüm. RR/SERIALIZABLE'ın parladığı yer çekişmenin **seyrek** olduğu, ama kuralın birden çok satıra yayıldığı durumlar (write skew).

---

## 5. Write skew ve SERIALIZABLE (SSI)

### 5.1 RR write skew'u engellemez

Kural: her vardiyada en az bir nöbetçi. Uygulama: "nöbetçi sayısı ≥ 2 ise kendimi çıkar". Alice ve Bob aynı anda:

```
===== 3.1 WRITE SKEW, REPEATABLE READ =====
 A sayar | 2         B sayar | 2
 A: UPDATE ... doctor = 'alice'      B: UPDATE ... doctor = 'bob'
 A: COMMIT                           B: COMMIT          <- ikisi de başarılı
       not_       | nobetci
------------------+---------
 nöbetçi kalmadı! |       0
```

Neden RR yakalamadı? İki transaction **farklı satırları** yazdı. RR'nin çakışma kontrolü sadece "aynı satırı ikimiz de yazdık mı?" sorusuna bakar. Burada çakışma okuma ile yazma arasında: A'nın okuduğu satırı B yazdı, B'nin okuduğu satırı A yazdı. Hiçbir seri sırada (önce A sonra B ya da tersi) sonuç 0 nöbetçi olamazdı. Bu **write skew**.

### 5.2 SERIALIZABLE yakalar

```
===== 3.2 WRITE SKEW, SERIALIZABLE =====
 A: COMMIT
NOTICE:  could not serialize access due to read/write dependencies among transactions
DETAIL:  Reason code: Canceled on identification as a pivot, during commit attempt.
HINT:  The transaction might succeed if retried.
     not_      | nobetci
---------------+---------
 kural korundu |       1
```

SERIALIZABLE, PostgreSQL'de **Serializable Snapshot Isolation (SSI)**'dır: kilitle bekletmez, okumaların izini **SIRead lock** (predicate lock) ile tutar. Bu lock'lar **hiçbir şeyi bloklamaz**, sadece "bu transaction bunu okudu" kaydıdır. İki transaction arasında okuma→yazma (rw) bağımlılıkları bir döngüye yaklaşırsa ("pivot" = hem gelen hem giden rw kenarı olan transaction) biri iptal edilir. B, retry edince yeni snapshot'ta 1 nöbetçi görür ve `REJECTED_LAST_ON_DUTY` döner. Kural korunmuş olur.

> Hatanın **COMMIT anında** geldiğine dikkat. Java'da `connection.commit()` / Spring'de transaction'ın commit'i `40001` fırlatabilir. Retry kodu bunu da yakalamalı.

### 5.3 SIRead lock'ları gör: plan şekli = çakışma alanı

`03-serializable-kilitler.sql`. Önce `shift_id` index'i **yok**:

```
===== 1) shift_id index YOK =====
 Aggregate (actual rows=1 loops=1)
   Buffers: shared hit=1019
   ->  Seq Scan on on_call (actual rows=2 loops=1)
         Filter: (on_duty AND (shift_id = 1234))
         Rows Removed by Filter: 39998
 locktype | relation | page | tuple |    mode
----------+----------+------+-------+------------
 relation | on_call  |      |       | SIReadLock          <- bütün tablo "okundu" sayılır
```

Sonra iki transaction **farklı vardiyalarda** (1234 ve 5678) aynı işi yapıyor. Mantıken hiçbir çakışma yok:

```
===== 2) FARKLI vardiyalar, index yok =====
 b_commit : ERROR
 could not serialize access due to read/write dependencies among transactions   <- FALSE POSITIVE
```

Seq scan bütün tabloyu okuduğu için SIRead lock'u **tablo seviyesinde**. Tablodaki her yazma onunla çakışır. Şimdi `CREATE INDEX on_call_shift_idx ON on_call (shift_id)`:

```
===== 3) Index ekleyelim =====
 Aggregate (actual rows=1 loops=1)
   Buffers: shared hit=1 read=2
   ->  Index Scan using on_call_shift_idx on on_call (actual rows=2 loops=1)
         Index Cond: (shift_id = 1234)
 locktype |     relation      | page | tuple |    mode
----------+-------------------+------+-------+------------
 page     | on_call_shift_idx |    8 |       | SIReadLock     <- index'in tek bir sayfası
 tuple    | on_call           | 1018 |    72 | SIReadLock     <- okunan iki satır
 tuple    | on_call           | 1018 |    73 | SIReadLock

===== 4) Aynı farklı-vardiya senaryosu, index VAR =====
 b_commit : COMMIT                                               <- false positive gitti
```

**Nasıl okunur:** SERIALIZABLE'da EXPLAIN'deki her `Seq Scan` "bu tablonun tamamına dokunan her yazma benimle çakışabilir" demek. Index scan ise çakışma alanını index sayfası + satır seviyesine daraltır. Buffers da 1019'dan 3'e düştü, ama burada asıl kazanç **iptal oranı**. SERIALIZABLE kullanan bir sistemde index tasarımı aynı zamanda bir eşzamanlılık tasarımıdır.

### 5.4 Lock yükseltme (promotion)

```
===== 5) Lock yükseltme eşikleri =====
 max_pred_locks_per_transaction = 64
 max_pred_locks_per_relation    = -2      (-> max_pred_locks_per_transaction / 2 = 32)
 max_pred_locks_per_page        = 2
-- shift_id BETWEEN 1 AND 3000 (5999 satır okundu):
 locktype |     relation      | count
----------+-------------------+-------
 page     | on_call_shift_idx |    15
 relation | on_call           |     1      <- 5999 tuple lock yerine tek tablo lock'u
```

Bir sayfada 2'den fazla tuple lock olunca sayfa lock'una, bir ilişkide 32'den fazla sayfa/tuple lock olunca **ilişki lock'una** yükseltilir. Sonuç: çok satır okuyan transaction'lar SERIALIZABLE'da kaba lock'larla biter ve daha çok false positive üretir. Kısa, dar transaction'lar SSI'ın en iyi dostu.

### 5.5 Rapor için: `SERIALIZABLE READ ONLY DEFERRABLE`

```
===== 6) Read-only + DEFERRABLE =====
 nobetci : 39998
 siread  : 0
```

`DEFERRABLE` transaction, başlarken "güvenli bir snapshot" gelene kadar bekleyebilir (o an çakışmaya açık bir read/write transaction yoksa hemen başlar). Karşılığında **hiç SIRead lock almaz ve asla 40001 ile iptal edilmez**. SERIALIZABLE kullanan bir sistemde uzun raporlar için doğru seçim.

---

## 6. Sık yapılan hatalar ve anti-patternler

1. **"RR/SERIALIZABLE'a geçtim, retry yazmadım."** `40001` kullanıcıya 500 olarak gider. Ölçüm: retry'sız RR'de işlerin %81'i reddedildi.
2. **Retry'ı transaction'ın içine koymak.** `40001`'den sonra transaction "aborted" durumundadır, `ROLLBACK` dışında her komut `25P02` alır (örnek projede `repeatableRead_secondWriterGetsSerializationFailure` testi bunu doğruluyor). Retry her zaman transaction sınırının **dışında** olmalı.
3. **Retry edilen transaction'ın içinde yan etki.** HTTP çağrısı, e-posta, Kafka `send()` her retry'da tekrar çalışır. Yan etkiler commit'ten sonra ya da outbox üzerinden (Ders 26).
4. **`SELECT ... ; if (...) UPDATE` deseninin RC'de güvenli olduğunu sanmak.** Lost update ve write skew'un kaynağı bu. Ya atomik ifade, ya `FOR UPDATE`, ya SERIALIZABLE.
5. **Global SERIALIZABLE** (`default_transaction_isolation` ya da Hikari `transaction-isolation`). Bütün okuma yükü SIRead lock tutar, her şey retry'a muhtaç olur. Seviyeyi use-case bazında yükselt.
6. **SERIALIZABLE ile seq scan.** Tablo seviyesinde SIRead lock → alakasız işlemler birbirini iptal eder (5.3).
7. **Uzun SERIALIZABLE/RR transaction'ları.** Snapshot uzun yaşar, VACUUM eski versiyonları temizleyemez (Ders 17), SIRead lock'lar commit'ten sonra bile çakışan transaction'lar bitene kadar tutulur.
8. **Replica'da SERIALIZABLE.** Hot standby'da SERIALIZABLE desteklenmez (`ERROR: cannot use serializable mode in a hot standby`). Read-only routing yapıyorsan RR kullan.
9. **`isolation` ile `readOnly`'yi karıştırmak.** `@Transactional(readOnly = true)` snapshot'ı tutarlı yapmaz. RC'de her sorgu yine yeni snapshot alır.

---

## 7. Spring Boot tarafı

### 7.1 `@Transactional(isolation = ...)` sunucuya ne gönderiyor?

pgjdbc 42.7'de `Connection.setTransactionIsolation(SERIALIZABLE)` çağrıldığında sunucu logunda gördüğüm (örnek projenin testinden, `log_statement=all`):

```
LOG:  execute <unnamed>: SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL SERIALIZABLE
LOG:  execute <unnamed>: BEGIN
...
LOG:  execute S_1: COMMIT
```

`DataSourceTransactionManager` (ve `JpaTransactionManager` + `HibernateJpaDialect`) varsayılan dışında bir izolasyon istendiğinde transaction başında `setTransactionIsolation` çağırır, sonunda eski seviyeye döndürür. Yani varsayılan dışı izolasyon **transaction başına bir-iki ekstra round-trip** demek. Önemsiz ama sıcak yolda bilinmeli. Bağlantı havuza dönerken seviyenin geri alınmasını Spring yapar, Hikari de "dirty" izliyorsa kendi varsayılanına döndürür. Bu yüzden seviyeyi bağlantıda elle değiştirip bırakma.

### 7.2 İki katman: transaction içte, retry dışta

```java
@Service
public class OnCallService {                     // iç katman: TEK deneme
    @Transactional(isolation = Isolation.SERIALIZABLE)
    public Result goOffDutyOnce(int shiftId, String doctor) { ... say, kontrol et, yaz ... }
}

@Component
public class OnCallFacade {                      // dış katman: transaction YOK, sadece retry
    public Result goOffDuty(int shiftId, String doctor) {
        for (int attempt = 1; ; attempt++) {
            try {
                return service.goOffDutyOnce(shiftId, doctor);   // her deneme = yeni transaction
            } catch (RuntimeException e) {
                if (!(e instanceof ConcurrencyFailureException || TxRetry.isRetryable(e))
                        || attempt >= maxAttempts) throw e;
                sleepJitter(attempt);
            }
        }
    }
}
```

- **Ayrı bean şart.** `this.goOffDutyOnce()` proxy'yi atlar, `@Transactional` sessizce yok sayılır.
- Spring `40001`/`40P01`'i `ConcurrencyFailureException` ailesine çevirir (`CannotAcquireLockException`, `PessimisticLockingFailureException` vb.). Commit anında gelen hata bazen `TransactionSystemException` içinde sarılı gelebilir, o yüzden örnekte cause zincirinde **SQLState'e de** bakıyorum (`TxRetry.isRetryable`).
- Spring Retry kullanıyorsan aynı kural: `@Retryable` dış bean'de, `@Transactional` iç bean'de. İkisini aynı metoda koyarsan sıralama proxy order'ına kalır, kaçınılması gereken bir tuzak.
- Jitter'lı backoff: aynı anda çakışan iki istek tam aynı anda tekrar denerse yine çakışır.
- Retry sayısını metrik olarak yayınla (Micrometer counter). Retry oranı artıyorsa sıcak satır ya da eksik index var demektir.

### 7.3 JPA'da lost update'e karşı seçenekler

| Seçenek | Ne yapar | Ne zaman |
|---|---|---|
| `@Modifying @Query("update Account a set a.balance = a.balance + :d where a.id = :id")` | Atomik UPDATE (4. bölümde en hızlısı) | Sayaç, stok, bakiye |
| `@Version` (optimistic locking) | `UPDATE ... WHERE id=? AND version=?`, 0 satır → `ObjectOptimisticLockingFailureException` | Kullanıcı formları, düşük çekişme. RC'de çalışır, retry ya da "veri değişti" mesajı gerekir |
| `@Lock(LockModeType.PESSIMISTIC_WRITE)` | `SELECT ... FOR UPDATE` | Yoğun çekişme, retry istemiyorsan (Ders 16) |
| `@Transactional(isolation = REPEATABLE_READ)` | Lost update'te `40001` | Retry altyapın varsa |
| `@Transactional(isolation = SERIALIZABLE)` | Write skew dahil her şey | Çok satırlı iş kuralları, constraint ile ifade edilemeyen invariant'lar |

Write skew için alternatifler: kuralı constraint'e çevirmek (unique / exclusion constraint), "ebeveyn" satırı `FOR UPDATE` ile kilitlemek (ör. `SELECT ... FROM shifts WHERE id = ? FOR UPDATE` ile vardiyayı serileştirmek) ya da SERIALIZABLE.

### 7.4 Örnek proje

[`examples/15-transaction-izolasyon`](../../examples/15-transaction-izolasyon): `TxRetry` (düz JDBC, izolasyon + SQLState tabanlı retry), `OnCallRepository`, `OnCallService` + `OnCallFacade` (Spring katmanları). `IsolationAnomaliesTest` bu dersteki her anomaliyi iki JDBC bağlantısıyla deterministik olarak üretiyor; `TxRetryTest` 8 thread ile yük altında RC'nin artış kaybettiğini, RR + retry'ın tam 800 verdiğini ve SERIALIZABLE nöbet kuralının 200 vardiyada hiç bozulmadığını doğruluyor.

---

## 8. Prod kontrol listesi

- [ ] Varsayılan izolasyon READ COMMITTED kalsın; yükseltme **use-case bazında** `@Transactional(isolation = ...)` ile.
- [ ] Her `read → compute → write` kodu için soru: atomik UPDATE'e çevrilebilir mi? Çevrilemiyorsa `@Version`, `FOR UPDATE` ya da RR/SERIALIZABLE + retry.
- [ ] RR/SERIALIZABLE kullanan her yolda: retry dış katmanda, transaction içinde yan etki yok, jitter'lı backoff, maksimum deneme sayısı.
- [ ] Retry `40001` ve `40P01`'i yakalıyor, **commit anındaki** hatayı da kapsıyor.
- [ ] Retry sayısı ve son başarısızlıklar metrik olarak izleniyor. `pg_stat_database.xact_rollback` trendi takipte.
- [ ] SERIALIZABLE kullanılan sorguların EXPLAIN'inde seq scan yok (SIRead lock tablo seviyesine çıkmasın).
- [ ] Uzun raporlar `REPEATABLE READ` ya da `SERIALIZABLE READ ONLY DEFERRABLE`.
- [ ] Replica'ya giden read-only trafikte SERIALIZABLE yok.
- [ ] `idle_in_transaction_session_timeout` ayarlı: açık bırakılmış RR snapshot'ı VACUUM'u durdurmasın.
- [ ] Constraint ile ifade edilebilen her iş kuralı constraint (CHECK, UNIQUE, EXCLUDE, FK) olarak yazılmış. Uygulama kontrolü sadece güzel hata mesajı içindir.

---

## 9. Mini quiz

1. READ COMMITTED'da bir transaction içinde iki kez çalıştırılan aynı `SELECT` neden farklı sonuç döndürebilir? RR'de snapshot tam olarak ne zaman alınır?
2. Bakiye 150, iki eşzamanlı `UPDATE accounts SET balance = balance - 100 WHERE id = 2 AND balance >= 100` RC'de çalışıyor. Son bakiye ve ikinci UPDATE'in sonucu ne olur? Neden?
3. Write skew nedir, REPEATABLE READ neden engellemez?
4. SERIALIZABLE kullanan bir sistemde ilgili kolona index eklemek neden 40001 oranını düşürür? Bunu hangi sistem view'ı ile gözlemlersin?
5. `@Retryable` ve `@Transactional`'ı aynı metoda koymanın ve retry'ı transaction içinde denemenin sorunu nedir?

## 10. Alıştırma

`05-alistirma.sql`: Bir toplantı odası rezervasyon tablosu var (`room_bookings(room_id, starts_at, ends_at)`). Uygulama "çakışan rezervasyon var mı?" diye `SELECT` atıp yoksa `INSERT` ediyor.

1. İki oturumla (dblink) READ COMMITTED'da aynı oda için çakışan iki rezervasyonun ikisinin de girebildiğini göster.
2. Bunu SERIALIZABLE ile engelle ve ikinci transaction'ın aldığı hatayı göster.
3. Bonus: Aynı kuralı izolasyona hiç dokunmadan, **constraint ile** garanti et. Hangi constraint türü ve hangi eklenti gerekir?

Çözüm: `06-alistirma-cozum.sql`.

---

<details>
<summary><b>Quiz cevapları</b></summary>

1. RC'de snapshot **her ifadenin başında** alınır. İki SELECT arasında commit eden bir transaction'ın değişikliği ikinci SELECT'te görünür (non-repeatable read / phantom). RR'de snapshot transaction'daki **ilk ifade** çalışırken alınır (`BEGIN` anında değil) ve transaction boyunca aynı kalır.
2. Son bakiye **50**, ikinci UPDATE `UPDATE 0`. İkinci UPDATE birincinin satır kilidini bekler. Birinci commit edince RC, satırın en yeni versiyonunu (50) alıp WHERE'i tekrar değerlendirir (EvalPlanQual). `50 >= 100` tutmaz, satır atlanır. RC'de tek ifadedeki koşullu UPDATE bu yüzden güvenlidir.
3. İki transaction'ın aynı veriyi okuyup, okudukları üzerinden karar verip **farklı satırları** yazması ve sonucun hiçbir seri sırada oluşamayacak bir durum olması (örn. 2 nöbetçiden ikisinin de çıkması). RR sadece aynı satırın iki transaction tarafından yazılmasını (write-write çakışması) yakalar. Burada çakışma okuma-yazma arasında olduğu için RR görmez. SERIALIZABLE (SSI) rw bağımlılıklarını izlediği için yakalar.
4. Index yoksa sorgu seq scan yapar ve SIRead lock **tablo seviyesinde** alınır. Tablodaki herhangi bir yazma bu okumayla rw çakışması sayılır ve alakasız transaction'lar birbirini iptal eder (false positive). Index scan lock'u index sayfası + tuple seviyesine daraltır. Gözlem: `pg_locks WHERE mode = 'SIReadLock'` (locktype = relation/page/tuple). Etki: `pg_stat_database.xact_rollback`, uygulamadaki retry metrikleri.
5. `40001`'den sonra transaction aborted durumdadır. Aynı transaction içinde tekrar denenen her komut `25P02` alır, tek çıkış ROLLBACK'tir. Retry yeni bir transaction (yeni snapshot) açmalı. Bu yüzden retry dış bean'de, `@Transactional` iç bean'de olmalı. Aynı metotta ikisi birden olursa davranış proxy/advice sırasına bağlı kalır ve retry çoğu zaman hatalı transaction'ın içinde kalır. Self-invocation'da ise `@Transactional` hiç uygulanmaz.

</details>

<details>
<summary><b>Alıştırma çözümü (özet)</b></summary>

1. RC'de iki oturum da `SELECT count(*) ... WHERE room_id = 1 AND tstzrange(starts_at, ends_at) && tstzrange(...)` ile 0 görür, ikisi de INSERT eder. Commit sonrası aynı oda için çakışan 2 kayıt vardır.
2. İki oturum `BEGIN ISOLATION LEVEL SERIALIZABLE` ile aynı akışı yapınca ikinci COMMIT `40001 could not serialize access due to read/write dependencies among transactions` alır. INSERT'ler bir sonraki okumanın "phantom"u olduğu için SSI bunu rw bağımlılığı olarak görür.
3. `btree_gist` eklentisi + exclusion constraint:
   ```sql
   CREATE EXTENSION btree_gist;
   ALTER TABLE room_bookings ADD CONSTRAINT no_overlap
     EXCLUDE USING gist (room_id WITH =, tstzrange(starts_at, ends_at) WITH &&);
   ```
   İkinci INSERT, birincinin commit'ini bekler ve sonra `23P01 conflicting key value violates exclusion constraint` alır. İzolasyon seviyesinden bağımsız çalışır, retry gerekmez. Mümkün olan her yerde tercih edilecek çözüm budur.

Tam çıktılar `06-alistirma-cozum.sql` dosyasının yorumlarında.

</details>
