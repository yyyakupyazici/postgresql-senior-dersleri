# 11 — CDC ve outbox

**Architect sorusu:** "Siparişi kaydet ve Kafka'ya yaz" iki ayrı sistem. Arada pod ölürse hangisi doğru kalır?

## Ölçüm

- **Outbox:** commit olan event slot'tan okundu, `ROLLBACK` edilen hiç görünmedi. Aynı transaction'da `INSERT` + `DELETE` yapınca tablo boş kaldı ama event WAL'dan yine geldi: outbox tablosu büyümez, temizlik işi gerekmez.
- **Polling tuzağı:** `WHERE id > son_okunan` kullanan relay, geç commit olan transaction'ın event'ini **kalıcı olarak kaçırdı**. ID sırası commit sırası değildir. Debezium WAL'dan commit sırasıyla okuduğu için bu sorunu yaşamaz; polling yapacaksan `yayinlandi IS NULL` + `SKIP LOCKED` ([`OutboxRelay`](../../kod/src/main/java/dev/yakup/architect/OutboxRelay.java)).
- **Terk edilmiş slot:** tüketici yokken tutulan WAL 119 kB'tan **379 MB**'a çıktı ve disk dolana kadar büyürdü. `max_slot_wal_keep_size = 100MB` diski kurtardı, slot `lost` oldu: yeniden snapshot gerekir.
- **`REPLICA IDENTITY FULL`:** event'e eski değerleri ekledi, aynı UPDATE'in WAL'ı 14 MB'tan **24 MB**'a çıktı (500 baytlık metin kolonu olan tabloda).

## Karar

| Soru | Cevap |
|---|---|
| Event mi, tablo CDC'si mi? | Başka ekibin tüketeceği şey **outbox event'i** olsun. Ham tablo CDC'si iç şemanı sözleşmeye çevirir. |
| Kafka key | `aggregate_id`; sıra yalnız partition içinde garantilidir |
| Teslimat | En az bir kez. Tüketici idempotent olmak zorunda ([`Inbox`](../../kod/src/main/java/dev/yakup/architect/Inbox.java)) |
| Disk mi, CDC mi ölsün? | `max_slot_wal_keep_size`'ı disk boşluğunun altında tut: primary'yi koru, snapshot'ı göze al |

**Alarm:** slot'un tuttuğu WAL > 5 GB uyarı, > disk boşluğunun %50'si kritik; `active = false` 5 dakikadan uzunsa uyarı.

## Spring tarafı
- `KafkaTemplate.send` + `@Transactional` outbox değildir.
- Sakin veritabanında Debezium heartbeat aç; yoksa slot ilerlemez.
- Failover'da slot: PG17+ `sync_replication_slots` ve `failover = true` slot.

**Düşün:** Outbox'ı aynı transaction'da silmek mi, 7 gün saklamak mı? Olay anında "bu event gitti mi?" sorusuna nasıl cevap vereceksin?
