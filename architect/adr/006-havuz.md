# 006 — Pod başına 5 bağlantı; PgBouncer'ı şimdilik ekleme

**Durum:** Kabul (örnek)

## Bağlam
12 pod x varsayılan 10 = 120 bağlantı. Little yasası tepe yükte ~2,5 aktif bağlantı gösteriyor.

## Seçenekler
| Seçenek | Artı | Eksi |
|---|---|---|
| 10 (varsayılan) | Değişiklik yok | Yığılmada sunucuyu boğar |
| 5 | Tepe ihtiyacının ~24 katı hâlâ | Uzun transaction hemen görünür (iyi bir şey) |
| PgBouncer | Pod sayısından bağımsız | `SET`, `LISTEN`, session lock kısıtları; ek bileşen |

## Karar
Pod başına 5, `connection-timeout` 2 sn. Transaction içinde ağ çağrısı yasak.

## Kanıt
[Modül 07](../lab/07-baglanti-ve-havuz/README.md): 2 çekirdekte 200 bağlantı, 2 bağlantının dörtte biri iş yaptı; transaction içindeki 50 ms çağrı tps'i 1.183'ten 189'a düşürdü. PgBouncer aynı donanımda belirgin hız kazandırmadı.

## Geri dönüş ve yeniden bakma
Pod sayısı x 5 > 150 olursa ya da serverless istemci gelirse PgBouncer.
