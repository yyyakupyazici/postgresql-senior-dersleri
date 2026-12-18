# PostgreSQL Architect Projesi

Bir yazılımcıyı **veri mimarı gibi düşündüren** uçtan uca proje. Tek bir sipariş platformu üzerinde 17 çalışan laboratuvar, test edilmiş Java kodu, mimari karar kayıtları ve bir final sınavı.

[Senior dersleri](../README.md) "bu nasıl çalışır"ı öğretir. Burası **"hangisini seçerim, bedeli ne, nasıl kanıtlarım"** kısmıdır.

## En çarpıcı 8 ölçüm

| Karar | Kötü | İyi |
|---|---|---|
| Stok kontrolünü Java'da yapmak / atomik `UPDATE` | 1.000 ürün **1.600 kez satıldı** | 1.000 |
| Kampanya günü vakası, donanım aynı | 48 tps | **7.119 tps** |
| İş kuyruğu: `FOR UPDATE` / `SKIP LOCKED` | 307 tps | 2.127 tps |
| Dış çağrı transaction içinde / dışında | 189 tps | 1.183 tps |
| 200 bağlantı / 2 bağlantı (2 çekirdek) | 4.964 tps | 19.012 tps |
| Derin sayfa: `OFFSET` / keyset | 13.018 buffer | 4 buffer |
| Eski ayı silmek: `DELETE` / partition düşürmek | 48 MB WAL | 30 kB |
| Unutulmuş tek transaction, 1.000 satırlık tablo | 27 MB | 248 kB |

## Harita

| Alan | Modül |
|---|---|
| **Temel** | [01 Modelleme ve anahtarlar](lab/01-modelleme-ve-anahtarlar/README.md) |
| **Performans** | [02 Sorgu ve index](lab/02-sorgu-ve-index/README.md) · [03 Planner, join, bellek](lab/03-planner-join-bellek/README.md) · [04 Yazma](lab/04-yazma-performansi/README.md) · [05 Eşzamanlılık](lab/05-eszamanlilik/README.md) · [06 Partitioning](lab/06-partitioning/README.md) · [07 Bağlantı havuzu](lab/07-baglanti-ve-havuz/README.md) · [08 Vacuum ve bloat](lab/08-vacuum-ve-bloat/README.md) · [13 Okuma modelleri, JSONB](lab/13-okuma-modelleri/README.md) |
| **Değişim** | [09 Zero-downtime migration](lab/09-zero-downtime-migration/README.md) |
| **Dayanıklılık** | [10 Replikasyon ve HA](lab/10-replikasyon-ve-ha/README.md) · [14 Yedek ve PITR](lab/14-yedek-ve-pitr/README.md) |
| **Entegrasyon** | [11 CDC ve outbox](lab/11-cdc-ve-outbox/README.md) |
| **Güvenlik** | [12 RLS, roller, çok kiracılık](lab/12-guvenlik-ve-cok-kiracilik/README.md) |
| **İşletim** | [15 Gözlemlenebilirlik](lab/15-gozlemlenebilirlik/README.md) · [16 Kapasite](lab/16-kapasite-planlama/README.md) · [17 Vaka: kampanya günü](lab/17-vaka-kampanya-gunu/README.md) |
| **Mimarlık** | [Senior'dan architect'e](mimarlik/01-senior-dan-architecte.md) · [Ölçekleme merdiveni](mimarlik/02-olcekleme-merdiveni.md) · [Tasarım inceleme listesi](mimarlik/03-tasarim-inceleme.md) · [Final sınavı](mimarlik/04-final-sinavi.md) · [Karar kayıtları (ADR)](adr/README.md) |
| **Java** | [kod/](kod/README.md): idempotent sipariş, outbox relay, inbox, tekrar deneme, RLS, keyset, LSN'li replika okuma, toplu yazma |

## Çalıştırma

```bash
# Docker ile (Mac'te en kolayı)
cd architect
docker build -t pg-architect .
docker run --rm -v "$PWD/benim-ciktilarim:/cikti" -e CIKTI=/cikti pg-architect          # hepsi, ~7 dk
docker run --rm -v "$PWD/benim-ciktilarim:/cikti" -e CIKTI=/cikti pg-architect 05 17    # seçtiklerin

# PostgreSQL 16+ kuruluysa doğrudan (root olmadan)
./calistir.sh 05
SAKLA=1 ./calistir.sh 02      # veri dizinini silme, sonra kurcala
```

Script kendi geçici PostgreSQL'ini kurar ve siler; mevcut veritabanlarına dokunmaz. Linux'ta Docker çıktı klasörüne yazamazsa önce `mkdir -p benim-ciktilarim && chmod 777 benim-ciktilarim`.

Tabloların okunuşu: `ms` ikinci (cache'i ısınmış) çalıştırmanın süresi, `buffer` okunan 8 kB'lık sayfa, `temp` diske taşan sayfa, `tahmin/gercek` satır sayısı.

## Dürüst notlar

> - Bütün sayılar **tek bir tam koşudan**: bulut sandbox, PostgreSQL 16.15, **2 çekirdek**, 7 GB RAM, `shared_buffers = 256MB`, istemci ve sunucu aynı makinede. Ham çıktılar [`ciktilar/`](ciktilar) içinde. Senin makinende sayılar değişir; **oranlara ve sebebe** bak.
> - Kısa koşular (4–8 sn) ve küçük veri: bunlar mekanizmayı gösterir, kapasite testi değildir.
> - Java kodu burada derlendi ve 8 testi gerçek PostgreSQL primary + replika üzerinde geçti (`javac` + JUnit). Maven Central erişimim olmadığı için **`mvn verify` denenmedi**. `Dockerfile` da Docker olmadığı için **denenmedi**; laboratuvarları PostgreSQL 17'de çalıştırmadım.
> - Modül yazılarındaki Spring ayarları öneridir, burada çalıştırılmadı.

## 8 haftalık plan (haftada 3–4 saat)

| Hafta | Çalış | Çıktın |
|---|---|---|
| 1 | 01, 02 | Kendi projenden 3 sorgunun önce/sonra ölçümü |
| 2 | 03, 04 | Bir toplu yazma işini hızlandır, WAL'ını ölç |
| 3 | 05, 07 | Projendeki "oku-kontrol et-yaz" kodlarının listesi |
| 4 | 06, 08, 09 | En büyük tablo için saklama ve migration planı |
| 5 | 10, 14 | Yazılı RPO/RTO ve **yapılmış** bir geri yükleme tatbikatı |
| 6 | 11, 12, 13 | Slot alarmı ve tenant sızıntı testi |
| 7 | 15, 16, mimarlık yazıları | Kapasite modeli + 2 ADR |
| 8 | 17, final sınavı | Kendi sistemin için 2 sayfalık tasarım dokümanı |

Asıl öğrenme "Çıktın" sütunundadır. Laboratuvarı izlemek architect yapmaz, kendi sisteminde karar verip savunmak yapar.
