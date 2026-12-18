# Mimari karar kayıtları (ADR)

Sipariş platformu için alınmış kararlar. Her biri bir laboratuvar ölçümüne dayanır. Kendi projen için [sablon.md](sablon.md)'yi kopyala.

| No | Karar | Geri alma |
|---|---|---|
| [001](001-primary-key.md) | PK `bigint`, dışarı açılan kimlik UUID v7 | Çok zor |
| [002](002-stok-dusme.md) | Stok koşullu atomik `UPDATE` ile düşer | Kolay |
| [003](003-cok-kiracilik.md) | Ortak tablo + RLS, en büyük tenant ayrılabilir | Zor |
| [004](004-event-yayini.md) | Transactional outbox + Debezium | Orta |
| [005](005-partitioning.md) | `orders` bugün bölünmez, `outbox`/`audit` bölünür | Orta |
| [006](006-havuz.md) | Pod başına 5 bağlantı, PgBouncer şimdilik yok | Kolay |
| [007](007-ha.md) | 1 senkron aday + 1 asenkron replika, PITR | Orta |
| [008](008-okuma-modeli.md) | Panel özet tablodan, Elasticsearch yok | Kolay |

> Bunlar **kurgusal platform** için örnek kararlardır. Kendi sistemine kopyalama; gerekçe zincirini kopyala.
