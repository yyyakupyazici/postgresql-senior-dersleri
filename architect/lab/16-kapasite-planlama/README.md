# 16 — Kapasite planlama

**Architect sorusu:** "Büyürse ne olur?" sorusuna sıfat değil **sayı** ile cevap ver.

`lab.sql`'in başındaki değişkenleri kendi sisteminle değiştir. Satır maliyeti, kendi tablolarından index dahil **ölçülür**.

## Örnek: günde 500.000 sipariş

| | Değer | Nasıl |
|---|---|---|
| Tepe yük | 46 sipariş/sn | 5,8 ortalama x 8 tepe çarpanı |
| Satır | sipariş 250 B + 2,5 x kalem 100 B | ölçüm |
| Aylık partition | 7,2 GB | |
| 24 ay saklama | **168 GB** | 1,6x büyümeyle 268 GB |
| Aktif bağlantı | 0,56 (yazma) + 1,85 (okuma) | Little yasası |
| Varsayılan Hikari toplamı | 120 | 12 pod x 10: gerekenin ~50 katı |
| 20.000 siparişin WAL'ı | 131 MB / 13 MB | checkpoint'in hemen ardından / sonra |

**Yorum:** 46 yazma/sn ve 168 GB tek bir orta boy PostgreSQL'in rahat alanıdır. "Günde yarım milyon sipariş" sharding gerekçesi değildir.

## Karar
1. Önce **çalışma kümesini** bul: sık okunan veri RAM'e sığıyor mu? Genelde son 1–2 ay.
2. Disk = veri x 2 + WAL + en büyük index'in yeniden kurulumu için boşluk. %70'te büyüt.
3. Bu rakamlar model; kabul kararını prod boyutunda veriyle **yük testi** verir. Küçük veride her plan hızlıdır.
4. Her çeyrek gerçek değerle karşılaştır; %30 sapma varsa modeli düzelt.

**Düşün:** Yük 10 katına çıkarsa ilk ne kırılır: CPU, WAL, disk, bağlantı, vacuum? Hangi sayıyla gösterirsin?
