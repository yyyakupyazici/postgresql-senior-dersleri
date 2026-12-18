# 14 — Yedek ve PITR

**Architect sorusu:** En son ne zaman geri yükledin? Denenmemiş yedek yedek değildir.

## Ölçüm: `UPDATE ... WHERE` unutuldu

1. `pg_basebackup` 545 MB, 1,1 sn; `pg_verifybackup` doğruladı
2. WHERE'siz `UPDATE`: 1.000 satır bozuldu
3. Yedek + WAL arşivinden **yan tarafta** felaketin 1 sn öncesine dönüş: 972 ms, veri sağlam
4. Yalnız bozulan tablo `pg_dump -t` ile canlıya taşındı; diğer siparişler kaybolmadı

Canlı veritabanını geri sarma, yan tarafta aç. Geri sararsan aradaki bütün doğru işlemleri de kaybedersin.

## Karar

| | `pg_dump` | Base backup + WAL arşivi |
|---|---|---|
| RPO | Son dump (saatler) | Son arşivlenen WAL (dakikalar) |
| RTO | Index'ler yeniden kurulur, büyük veride uzun | Kopyalama + WAL oynatma |
| Yer | Taşıma, tek tablo, sürüm yükseltme | Felaket kurtarma |

- Prod'da elle `archive_command` yazma: pgBackRest, Barman, WAL-G ya da yönetilen servis.
- Yedek **ayrı hesapta/bölgede** ve silinemez (object lock) dursun.
- RTO hesabı: `veri boyutu / indirme hızı + WAL oynatma`. 2 TB, 200 MB/sn'den yalnız indirme ~3 saat.
- Alarm: `pg_stat_archiver.failed_count` artışı, son arşivden bu yana > 10 dk. Arşiv durursa WAL birikir, disk dolar.
- Ayda bir otomatik geri yükleme testi yap, süreyi kaydet. Gerçek RTO'n odur.

**Düşün:** Hatalı job 3 gün önce çalıştı, bugün fark edildi. PITR yeter mi? Outbox ve denetim izi burada ne işe yarar?
