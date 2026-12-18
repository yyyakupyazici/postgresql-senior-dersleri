# 008 — Paneli özet tablodan besle; ayrı arama/OLAP sistemi ekleme

**Durum:** Kabul (örnek)

## Bağlam
Ciro paneli 1 dakikaya kadar bayat olabilir. Ürün araması 20.000 ürün.

## Seçenekler
| Seçenek | Okuma | Tazeleme |
|---|---|---|
| Ham sorgu | 24 ms | – |
| Materialized view | 0,06 ms | 475–915 ms, tabloyla büyür |
| Özet tablo | 0,03 ms | 3,7 ms, sadece bugün |
| ClickHouse / Elasticsearch | ölçülmedi | CDC hattı + yeni sistem işletimi |

## Karar
Dakikada bir bugünü yeniden hesaplayan özet tablo. Geçmiş güne düşen düzeltmeler için gece son 7 gün yeniden hesaplanır.

## Kanıt
[Modül 13](../lab/13-okuma-modelleri/README.md).

## Sonuçlar
Ham sorgu 24 ms olduğuna göre bugün bu bile şart değil; veri 10 katına çıkacağı için şimdi yapılıyor. Bu bir **varsayım** ve büyüme gerçekleşmezse özet tablo silinebilir.

## Geri dönüş ve yeniden bakma
Serbest analitik sorgu ihtiyacı doğarsa CDC ile OLAP.
