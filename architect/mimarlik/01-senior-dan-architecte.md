# Senior'dan architect'e

Senior sorunu **doğru çözer**. Architect doğru sorunun çözüldüğünden, bedelinin bilindiğinden ve kararın 2 yıl sonra da anlaşılacağından sorumludur.

| Konu | Senior | Architect |
|---|---|---|
| Yavaş sorgu | Index ekler | Bu sorgu neden var, kaç kez çalışacak, yazma bedelini kim ödüyor? |
| Yeni teknoloji | "Daha hızlı" | "Hangi ölçülmüş sorunu çözüyor, kim işletecek, nasıl geri döneriz?" |
| Gereksinim | Uygular | Eksik sayıyı sorar: kaç istek, ne kadar bayat, ne kadar kayıp? |
| Hata | Düzeltir | O hata sınıfını imkânsız kılar (constraint, CI testi, alarm) |
| Anlaşmazlık | Haklı çıkar | Kararı yazılı, ölçülebilir ve geri alınabilir yapar |

## 1. Kalite niteliklerini sayıya çevir

"Hızlı ve güvenilir olsun" gereksinim değildir.

| Belirsiz | Ölçülebilir |
|---|---|
| Hızlı | Sipariş listesi p99 < 200 ms, 500 istek/sn altında |
| Güvenilir | Ayda %99,9 (43 dk kesinti), RPO 1 dk, RTO 15 dk |
| Ölçeklenebilir | 12 ayda 3x yük, mimari değişmeden |
| Güvenli | Tenant sızıntısı uygulama hatasıyla bile mümkün değil |

İş birimine sormanın yolu: "Sunucu yanarsa son 1 dakikanın siparişlerini kaybetmek kaça mal olur?"

## 2. Kararı geri alınabilirliğine göre tart

| Geri alması kolay: hızlı karar ver | Zor: yavaşla, prototip yap, ADR yaz |
|---|---|
| Index, havuz boyutu, `work_mem` | Anahtar tipi, partition key |
| Cache eklemek | Tenant izolasyon modeli |
| Özet tablo | Servis ve veritabanı sınırları, shard key |
| Okuma replikası | Dışarı açılan event şeması |

## 3. Veri sahipliği, servis sınırından önce gelir
- Her tablonun **tek sahibi** vardır; başkası API ya da event ile erişir.
- Tek PostgreSQL'i birden çok servis kullanabilir: servis başına ayrı şema + ayrı rol. Şemalar arası FK ve JOIN yasak. Böylece ileride ayırmak mümkün kalır.
- İki veriyi **hep aynı transaction'da** değiştiriyorsan muhtemelen aynı servise aittirler.

## 4. Tutarlılığı iş diliyle seç

| Soru | Evetse |
|---|---|
| Yanlış olması para/hukuk sorunu mu? | Tek transaction, constraint |
| Birkaç saniye geç görünse olur mu? | Outbox + event |
| Bir gün bayat olsa olur mu? | Özet tablo, toplu iş |

## 5. İletişim
- **Bir sayfa kuralı:** sorun, seçenekler, öneri, bedel, geri dönüş planı.
- En az iki gerçek alternatif göster; biri "hiçbir şey yapmamak" olsun.
- "Bilmiyorum, şöyle ölçerim" demek otoriteyi artırır. Vakadaki 3. ve 5. adım bunun örneğidir: beklenen kazanç gelmedi, yazıldı.
- Kararı ver, yaz, **hangi koşulda yeniden bakılacağını** ekle.

## Sık görülen architect hataları
1. Ölçmeden dağıtmak: 48 tps'lik sistem sharding değil, index istiyordu.
2. Çözümle başlamak ("Kafka kullanalım"), sorunla değil.
3. Koddan kopmak: kendi ölçmediğin şeyi savunamazsın.
4. İşletme bedelini saymamak: her yeni sistem nöbet, yedek, yükseltme ve izleme ister.
5. Karar vermemek. O da karardır, sadece sahibi yoktur.
