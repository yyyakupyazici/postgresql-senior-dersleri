# 001 — PK olarak `bigint identity`, dışarı açılan kimlik olarak UUID v7 kullan

**Durum:** Kabul (örnek)

## Bağlam
Tablolar milyarlarca satıra gidebilir. ID'ler URL'lerde görünüyor; ardışık sayı iş hacmini sızdırır. Servisler kimliği kayıttan önce bilmek isteyebilir.

## Seçenekler
| Seçenek | Artı | Eksi |
|---|---|---|
| Sadece `bigint` | En küçük, en hızlı | Tahmin edilebilir, DB üretir |
| UUID v4 PK | Her yerde üretilir | +20k satırda 30 MB WAL (bigint'te 2,7 MB), index 37 MB / 21 MB |
| UUID v7 PK | Her yerde üretilir, 3,1 MB WAL | 16 bayt; her FK'de tekrar |
| `bigint` PK + UUID v7 `public_id` | İç JOIN'ler küçük, dışarısı kapalı | İkinci UNIQUE index |

## Karar
Dışarı açılan tablolarda (`orders`, `customer`) `bigint` PK + `public_id uuid UNIQUE`. İç tablolarda sadece `bigint`.

## Kanıt
[Modül 01](../lab/01-modelleme-ve-anahtarlar/README.md).

## Sonuçlar
API'de yalnız `public_id` görünür. v7 oluşturma zamanını belli eder; gizli kalması gereken linkte v4 token kullanılır.

## Geri dönüş ve yeniden bakma
PK tipini değiştirmek genişlet-daralt projesidir ([modül 09](../lab/09-zero-downtime-migration/README.md)). Sharding ya da çok bölgeli yazma gündeme gelirse yeniden aç.
