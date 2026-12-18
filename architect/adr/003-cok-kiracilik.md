# 003 — Ortak tablo + Row Level Security kullan

**Durum:** Kabul (örnek)

## Bağlam
200 tenant, biri siparişlerin %40'ı. Küçük tenant'lar günlük açılıp kapanıyor. Tek bir unutulmuş `WHERE` veri sızıntısıdır.

## Seçenekler
| Seçenek | Artı | Eksi |
|---|---|---|
| Uygulamada `WHERE tenant_id` | Basit | İnsan hatasına açık |
| Ortak tablo + RLS | Veritabanı zorlar | Politika yazımı önemli; view ve sahip rolü deler |
| Tenant başına şema | Güçlü ayrım | 200 x migration |
| Tenant başına DB | En güçlü | 200 x işletim |

## Karar
RLS. Politika `(SELECT current_setting(...))` biçiminde. Uygulama rolü tablo sahibi değil. Bütün tablolarda `tenant_id` var ve index'lerin başında; böylece tenant 1 ileride ayrı veritabanına taşınabilir.

## Kanıt
[Modül 12](../lab/12-guvenlik-ve-cok-kiracilik/README.md): doğru politika 0,85 ms, yanlış yazılan 406 ms; `security_invoker` olmayan view 1.000.000 satır sızdırdı.

## Sonuçlar
Her transaction tenant ayarlamak zorunda. Migration ve rapor rolleri ayrı ele alınır. CI'da iki tenant'lı sızıntı testi zorunlu.

## Geri dönüş ve yeniden bakma
Bir müşteri fiziksel ayrım isterse ya da tenant 1 diğerlerinin p99'unu bozarsa.
