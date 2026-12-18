# 07 — Bağlantı havuzu

**Architect sorusu:** 12 pod x 10 bağlantı = 120. Veritabanında kaç çekirdek var?

## Ölçüm (2 çekirdek, pgbench aynı makinede)

| Bağlantı | tps | Ortalama |
|---|---|---|
| 2 | **19.012** | 0,10 ms |
| 8 | 16.007 | 0,50 ms |
| 32 | 9.920 | 3,23 ms |
| 64 | 7.826 | 8,18 ms |
| 200 | **4.964** | 40,29 ms |

Bağlantı artınca iş azaldı: 200 bağlantı, 2 bağlantının dörtte biri kadar iş yaptı. (Tek bağlantıdaki 3.953 bu eğriye uymuyor; sebebini araştırmadım, sonuç çıkarma.)

| Deneme | tps |
|---|---|
| Kalıcı bağlantı / her transaction'da yeni bağlantı | 10.409 / **310** |
| 50 ms'lik dış çağrı transaction **içinde**, havuz 10 | **189** |
| Aynı çağrı transaction **dışında** | 1.183 |

189'un sebebi aritmetik: 10 bağlantı / 0,05 sn = en fazla 200 tps. CPU boş, veritabanı "yavaş" görünür.

**PgBouncer, dürüst sonuç:** 200 istemcide 5.209 → 5.606 tps, yani neredeyse aynı. Burada PgBouncer da aynı 2 çekirdeği kullanıyor. Asıl işi hızlandırmak değil, çok sayıda podun bağlantısını az sayıda sunucu bağlantısına indirmek.

## Karar
- Başlangıç formülü: toplam aktif bağlantı ≈ `çekirdek x 2` + biraz pay. Sonra ölç. Little yasası: `gereken = istek/sn x transaction süresi`.
- Pod sayısı autoscale oluyorsa `max pod x pool < max_connections - 20` olmalı.
- Havuz küçük, `connection-timeout` kısa (2–3 sn): kuyruğu veritabanında değil uygulamada tut.

## Spring tarafı
- `@Transactional` içinde HTTP, Kafka `send().get()`, dosya ya da `sleep` **olmaz**.
- OSIV kapalı; aksi hâlde bağlantı JSON üretilirken bile tutulabilir.
- PgBouncer transaction modunda `SET` başka istemciye sızar (laboratuvarda tenant sızdı). `SET LOCAL` / `set_config(..., true)` kullan. Session advisory lock ve `LISTEN` çalışmaz. Prepared statement için PgBouncer 1.21+ `max_prepared_statements` ya da `prepareThreshold=0`.

**Düşün:** HikariCP "Connection is not available" hatası verdi. Havuzu büyütmeden önce bakacağın üç şey ne?
