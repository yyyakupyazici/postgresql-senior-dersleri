# 005 — `orders`'ı bugün bölme; `outbox` ve `audit`'i aylık böl

**Durum:** Kabul (örnek)

## Bağlam
Kapasite modeli 24 ayda 168 GB gösteriyor (orders + order_item). Siparişler yasal olarak saklanıyor, outbox 7 gün, audit 13 ay.

## Seçenekler
| Seçenek | Artı | Eksi |
|---|---|---|
| Hepsini böl | Tek tip | `id = ?` 4 → 37 buffer; PK'ya tarih girer |
| Hiçbirini bölme | Basit | Audit silmek 48 MB WAL/ay ve vacuum yükü |
| Saklama süresi kısa olanları böl | Kazanç olan yerde bedel | İki model |

## Karar
Partition'ın asıl faydası ucuz silmektir. Silinmeyen `orders`'ta bu fayda yok, bedel var.

## Kanıt
[Modül 06](../lab/06-partitioning/README.md), [modül 16](../lab/16-kapasite-planlama/README.md).

## Sonuçlar
`orders` büyüdükçe vacuum ve REINDEX süresi uzar; izlenir.

## Geri dönüş ve yeniden bakma
`orders` 200 GB'ı ya da tek index REINDEX'i 1 saati geçerse. Kesintisiz geçiş yolu denenmiş durumda.
