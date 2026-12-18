# 08 — VACUUM, bloat ve uzun transaction

**Architect sorusu:** Sistemde bir transaction'ın en fazla ne kadar açık kalmasına izin veriyorsun? Sınır yoksa er ya da geç bir laptop, bir rapor ya da bir `pg_dump` bütün kuyruk tablolarını şişirir.

## Ölçüm: 1.000 satırlık tabloya 200.000 güncelleme, düzenli VACUUM ile

| | Heap | Ölü satır | `count(*)` |
|---|---|---|---|
| Normal | 248 kB | 0 | 5 buffer, 0,24 ms |
| **Başka tabloyu okumuş** bir transaction açık | **27 MB** | **200.000** | 3.637 buffer, 21,7 ms |

VACUUM çalıştı ama hiçbir şey silemedi: açık snapshot o satırları hâlâ görebilirdi. Transaction kapatılıp VACUUM çalışınca ölü satır 0 oldu, dosya yine 27 MB kaldı.

**Autovacuum eşiği** varsayılanda `50 + %20`: 2,5 milyon satırlık `order_item` için 500.050 ölü satır beklenir. Tablo büyüdükçe vacuum seyrekleşir ve her turu ağırlaşır.

## Karar
- Büyük tablolarda `autovacuum_vacuum_scale_factor = 0.01`, `autovacuum_vacuum_threshold = 1000`.
- `idle_in_transaction_session_timeout = '60s'`, rapor rolünde `statement_timeout`. PG17+'ta `transaction_timeout`.
- Uzun raporu replikaya al. `hot_standby_feedback = on` ise bloat'ı primary'ye geri taşıdığını bil.
- Toplu silmeyi partilere böl: 200.000 satır 20 partide, en uzun transaction 31 ms. Daha da iyisi partition düşürmek (modül 06).
- Alarm: `age(datfrozenxid)` > 500 milyon uyarı, > 1 milyar kritik. Ayrıca eski replication slot'u ve prepared transaction da vacuum'u durdurur.

## Spring tarafı
- `@Transactional` metodda büyük `Stream<T>` ile dakikalarca okumak uzun transaction'dır. Keyset ile parti parti oku, her partide transaction'ı kapat.

**Düşün:** Autovacuum "sistemi yavaşlatıyor" diye kapatılmak isteniyor. Neden tam tersini yapmalısın?
