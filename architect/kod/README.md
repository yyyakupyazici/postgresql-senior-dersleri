# Java kodu

Java 21, saf JDBC. Framework'e bağlı değil: sınıflar `DataSource` alır, Spring Boot'ta `@Bean` olarak tanımlanır.

| Sınıf | Desen | Testin kanıtladığı |
|---|---|---|
| `Siparisler.ver` | Idempotency + atomik stok + outbox, tek transaction | 16 thread, 200 istek, 100 stok → tam 100 sipariş, 100 event. Aynı anahtarla 50 istek → 1 sipariş |
| `Siparisler.listele` | Keyset pagination | Araya kayıt girse de tekrar ya da atlama yok |
| `Siparisler.tenantAyarla` | RLS için transaction'a özel tenant | Tenant'lar birbirini görmez; ayarsız bağlantı 0 satır görür |
| `OutboxRelay` | `SKIP LOCKED` polling relay | Yayın hata verirse event kalır; 4 paralel relay aynı event'i iki kez almaz |
| `Inbox` | Idempotent consumer | İkinci teslimat işi çalıştırmaz |
| `Tx.tekrarli` | `40001`/`40P01` için jitter'lı tekrar | `SERIALIZABLE` altında 80 eşzamanlı azaltma doğru sonuç verir |
| `OkumaYonlendirici` | LSN ile yazdığını okuma | Duraklatılmış gerçek replikada okuma primary'ye döner |
| `TopluYazma` | Satır / batch / rewrite / COPY | 50.000 satır: 994 / 298 / 121 / 105 ms |

```bash
./test.sh                          # Maven ile; PostgreSQL binary'leri gerekir
JARS=/usr/share/java ./test.sh     # Maven'sız (Debian/Ubuntu: apt install libpostgresql-jdbc-java junit5)
```

`test.sh` geçici bir primary + streaming replica kurar, bitince siler. Burada ikinci yol çalıştırıldı: **8/8 test geçti** (PostgreSQL 16.15, pgjdbc 42.7.2). `mvn` yolu ağ kısıtı yüzünden denenmedi; `pom.xml` daha yeni bir pgjdbc kullanır.

## Spring'e taşırken

| Burada | Spring'de |
|---|---|
| `Tx.calistir` | `TransactionTemplate` ya da `@Transactional` |
| `Tx.tekrarli` | `@Retryable` **dıştaki** bean'de, `@Transactional` içtekinde |
| `tenantAyarla` | Transaction başında çalışan aspect ya da Hibernate tenant desteği |
| `OkumaYonlendirici` | `AbstractRoutingDataSource` + `LazyConnectionDataSourceProxy`; LSN'i session/cookie'de taşı |
| `PGSimpleDataSource` (yalnız test) | HikariCP |

**Bilinen sınırlar:** birden çok relay aynı anda çalışırsa aynı siparişin event sırası bozulabilir (sınıfın Javadoc'unda çözümü var). `outbox` satırları silinmez; saklama süresi için partition ekle (modül 06).
