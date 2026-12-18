# 004 — Event'leri transactional outbox + Debezium ile yayınla

**Durum:** Kabul (örnek)

## Bağlam
`OrderPaid` hem veritabanına hem Kafka'ya gitmeli. Çift yazmada pod arada ölürse ikisi ayrışır.

## Seçenekler
| Seçenek | Artı | Eksi |
|---|---|---|
| Commit sonrası `kafka.send` | Basit | Kayıp event |
| Outbox + polling | Ek altyapı yok | Sıra ve paralellik sınırı; `id >` ile yazılırsa event kaybı |
| Outbox + Debezium | Commit sırası, düşük gecikme | Slot WAL tutar, Kafka Connect işletimi |
| Ham tablo CDC | Kod yok | İç şema dışarı sözleşme olur |

## Karar
Outbox + Debezium. Kafka key = `aggregate_id`. `REPLICA IDENTITY` varsayılan kalır. Tüketiciler inbox ile idempotent.

## Kanıt
[Modül 11](../lab/11-cdc-ve-outbox/README.md): tüketicisiz slot kısa sürede 379 MB WAL tuttu; `id > son` relay event kaçırdı.

## Sonuçlar
**Yeni risk:** Debezium durursa primary'nin diski tehlikeye girer. `max_slot_wal_keep_size` ve slot alarmı bu kararın parçasıdır, opsiyonel değildir.

## Geri dönüş ve yeniden bakma
Kafka Connect'i işletecek ekip yoksa `OutboxRelay`'e dönülür; tablo aynı kalır.
