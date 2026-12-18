# Final sınavı

Her soru için 20–30 dakika ayır. Önce **kendi cevabını yaz**: varsayımlar, sayılar, öneri, bedel, yeniden bakma koşulu. Sonra aç.

## 1. Bilet satışı
50.000 koltuklu konser, satış 10:00'da açılıyor, ilk dakikada 200.000 kişi. Müşteri koltuğu seçip 10 dakika ödeme yapabiliyor. Çift satış olamaz.

## 2. Tek PostgreSQL, 9 servis
9 mikroservis aynı veritabanını, aynı kullanıcıyla paylaşıyor; tablolar arası JOIN'ler var. Yönetim "her servise ayrı veritabanı" istiyor.

## 3. 4 TB'lık `event` tablosu
Partition yok, saklama 13 ay olmalı, hiçbir şey silinmemiş. Disk %82 dolu, günde 12 GB ekleniyor. Kesinti kabul edilmiyor.

## 4. Debezium sabaha kadar durdu
Slot'un tuttuğu WAL 380 GB, diskte 60 GB kaldı, saat 07:30, tepe yük 09:00'da. Connector hata verip duruyor.

## 5. "Elasticsearch'e geçelim"
Ekip ürün araması yavaş diye (p95 1,8 sn, 400.000 ürün, `ILIKE '%...%'`) ayrı arama sistemi öneriyor.

---

<details><summary><b>1. Bilet satışı: örnek cevap</b></summary>

- **Kilidi değil durumu tut.** `koltuk(id, durum, tutan, tutma_bitis)`; transaction milisaniyeler sürer, 10 dakika değil:
  ```sql
  UPDATE koltuk SET durum = 'TUTULDU', tutan = :m, tutma_bitis = now() + interval '10 min'
  WHERE id = :k AND (durum = 'BOS' OR (durum = 'TUTULDU' AND tutma_bitis < now())) RETURNING id;
  ```
- Süresi dolanı ayrı job beklemeden bu koşul zaten geri alır. Ödeme tamamlanırken `tutan = :m AND tutma_bitis > now()` tekrar kontrol edilir; geç gelen ödeme iade edilir.
- 200.000 kişi veritabanına ulaşmamalı: önde sanal bekleme odası; koltuk haritası 1–2 sn bayat cache'ten.
- "Kalan koltuk" sayacı sıcak satırdır: tam sayı yerine yaklaşık göster.
- Ödeme sağlayıcısına idempotency key; event'ler outbox ile.
- **Bedel:** harita bayat olabilir, kullanıcı "az önce alındı" görür.

</details>

<details><summary><b>2. Tek PostgreSQL, 9 servis: örnek cevap</b></summary>

- Asıl sorun veritabanı sayısı değil **sahiplik**. Bugün 9 veritabanına bölmek, JOIN ve transaction'ları kod içinde yeniden yazmak demektir.
- Sıra: (1) servis başına rol + şema, yetkiyi gerçek kullanıma göre daralt; (2) şemalar arası erişimi `pg_stat_statements` ve loglardan çıkar, tablo sahiplerini ata; (3) JOIN'leri API/event ile taşınan okuma kopyasına çevir; (4) şemalar arası FK'leri kaldır; (5) yalnız gerekçesi olanı (yük, uyumluluk, farklı RPO) ayrı veritabanına logical replication ile taşı.
- Her adım tek başına değerli ve geri alınabilir.
- **Gürültülü komşu** şimdiden: rol başına `CONNECTION LIMIT`, `statement_timeout`.
- **Bedel:** ortak arıza noktası bir süre daha kalır. Yeniden bakma: bir servisin yükü toplamın %50'sini geçerse.

</details>

<details><summary><b>3. 4 TB event tablosu: örnek cevap</b></summary>

- Zaman hesabı önce: toplam disk D ise boş %18. Veri diskin çoğuysa D ≈ 5 TB, boş ≈ 900 GB, 12 GB/gün ile ~75 gün. Acele var, panik yok. Önce diski büyütüp nefes al.
- `DELETE` ile başlama: WAL üretir, replikayı ve slot'u şişirir, disk **geri gelmez**.
- Modül 06'daki yol: `CHECK NOT VALID` → `VALIDATE` → kısa transaction'da mevcut tabloyu tek partition olarak `ATTACH`. Yeni aylar ayrı partition. Partition key'i içeren `UNIQUE` index önceden `CONCURRENTLY` kurulmalı; 4 TB'ta saatler sürer ve ek disk ister.
- Eski dev partition 13 ay sonra tek seferde düşer. O kadar beklenemiyorsa aylık parçalara arka planda kopyala, parça parça geçiş yap ya da saklanacak son 13 ayı yeni tabloya taşıyıp eskisini düşür.
- Eski ayları silmeden önce nesne deposuna (Parquet) arşivle; hukuki saklama süresini teyit et.
- Alarm: gelecek partition'lar açık mı, `DEFAULT`'ta satır var mı?

</details>

<details><summary><b>4. Debezium durdu: örnek cevap</b></summary>

- Öncelik sırası: **primary'nin ayakta kalması > CDC**. Disk dolarsa sipariş de durur.
- İlk 10 dk: `pg_replication_slots` ve connector logu; WAL üretim hızını ölç (`pg_current_wal_lsn()` farkı). 60 GB kaç dakika eder?
- Aynı anda disk büyüt (yönetilen serviste çoğu zaman en hızlı kurtuluş). WAL üreten ertelenebilir işleri durdur (REINDEX, toplu job).
- Hata connector tarafındaysa (tek bozuk kayıt, şema, yetki) düzeltip devam ettir: 380 GB'ı eritme süresini ölç.
- Karar eşiğini **önceden** söyle: "Boş disk 20 GB'a inerse slot'u düşüreceğim." Slot düşerse o aralıktaki değişiklikler slot'tan okunamaz. Outbox satırları saklanıyorsa yeniden yayınlanır, saklanmıyorsa incremental snapshot gerekir.
- `pg_wal` içinden dosyayı elle **asla** silme.
- Kalıcı: `max_slot_wal_keep_size`, slot alarmı, heartbeat, connector için nöbet runbook'u.

</details>

<details><summary><b>5. Elasticsearch: örnek cevap</b></summary>

- 400.000 satır küçüktür. `ILIKE '%...%'` index'siz Seq Scan yapar; önce `pg_trgm` GIN ([Ders 05](../../lessons/05-gin-gist-brin-hash/README.md): 300.000 üründe 199 ms → 0,10 ms). Yarım günlük iş.
- Ölçüt: prod kopyasında gerçek arama kelimeleriyle p95 < 200 ms oluyor mu?
- Ayrı sistemin gizli bedeli: CDC hattı, tutarsızlık, yeniden indeksleme, yedek, nöbet, yetki modelinin ikinci kopyası.
- Geçiş gerekçesi **hız değil özellik** olur: yazım hatası toleransı, facet, alaka ayarı, çok dillilik. Bunlar ürün hedefiyse outbox/CDC ile besleyerek geç.
- ADR'ye yaz: "pg_trgm ile kaldık; alaka sıralaması ürün önceliği olursa yeniden bakılır."

</details>

## Kendini puanla
Her soru için 1'er puan: varsayımını sayıyla yazdım · en az iki seçenek kıyasladım · bedelini söyledim · arıza anını düşündüm · yeniden bakma koşulu koydum. **20/25 ve üstü:** bu kararı bir toplantıda savunabilirsin.
