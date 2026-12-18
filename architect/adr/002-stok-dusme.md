# 002 — Stoğu koşullu atomik `UPDATE` ile düş

**Durum:** Kabul (örnek)

## Bağlam
Kampanyada aynı ürüne yüzlerce eşzamanlı istek gelir. Mevcut "oku, kontrol et, yaz" kodu laboratuvarda 1.000 ürünü 1.600 kez sattı.

## Seçenekler
| Seçenek | tps | Not |
|---|---|---|
| Oku-kontrol et-yaz | 1.912 | **Yanlış sonuç** |
| `FOR UPDATE` | 2.067 | Doğru, iki tur |
| `SERIALIZABLE` + tekrar | 1.102 | Doğru, çakışmada pahalı |
| `UPDATE ... WHERE stok >= :adet` | **4.452** | Doğru, tek tur |

## Karar
Atomik `UPDATE`, arkada `CHECK (stok >= 0)`. Stok satırı transaction'ın sonuna yakın kilitlenir.

## Kanıt
[Modül 05](../lab/05-eszamanlilik/README.md); `ArchitectTest.esZamanliSatistaStokAsilmaz`.

## Sonuçlar
Tek ürün hâlâ tek sıcak satırdır.

## Geri dönüş ve yeniden bakma
Tek üründe saniyede ~1.000 satış hedeflenirse stok parçalama ya da rezervasyon kuyruğu değerlendirilir.
