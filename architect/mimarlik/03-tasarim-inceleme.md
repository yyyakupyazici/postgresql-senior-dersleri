# Tasarım inceleme listesi

Yeni bir servis ya da büyük özellik için. Cevabı **sayı ya da kanıt** olmayan madde açık sayılır.

## Veri
- [ ] Her tablonun sahibi ve saklama süresi yazılı
- [ ] PK tipi gerekçeli; `int` yok
- [ ] İş kuralları constraint olarak var (`UNIQUE`, `CHECK`, `EXCLUDE`, FK)
- [ ] 12 ay sonraki satır sayısı ve GB
- [ ] Kişisel veri işaretli; silme ve maskeleme yolu belli

## Performans
- [ ] En sık 5 sorgu yazılı, her birinin `EXPLAIN (ANALYZE, BUFFERS)` çıktısı **gerçekçi hacimde** alınmış
- [ ] Liste uçları sınırlı ve keyset
- [ ] Her index'in karşılığında bir sorgu var
- [ ] Tepe yük, çarpan ve p99 hedefi sayı olarak

## Eşzamanlılık
- [ ] "İki istek aynı anda gelirse" sorusu her yazma ucu için cevaplı
- [ ] Yazma uçları idempotent
- [ ] Transaction içinde ağ çağrısı yok
- [ ] Kilit sırası tanımlı, `40001`/`40P01` tekrar deneniyor
- [ ] Sıcak satır var mı? (sayaç, stok, bakiye)

## Entegrasyon
- [ ] Çift yazma yok, outbox var
- [ ] Event şeması sürümlü, tüketici idempotent
- [ ] Debezium 1 gün kapalı kalırsa disk yetiyor mu?

## Dayanıklılık
- [ ] RPO/RTO iş birimi tarafından onaylı
- [ ] Geri yükleme son 30 günde **denendi**, süresi yazılı
- [ ] Replika düşerse, primary düşerse, bağımlı servis yavaşlarsa ne olur?
- [ ] `statement_timeout`, `lock_timeout`, `idle_in_transaction_session_timeout` ayarlı

## Güvenlik
- [ ] Uygulama tablo sahibi değil
- [ ] Tenant izolasyonu veritabanında; uygulama rolüyle test edilmiş
- [ ] Sırlar kasada, TLS açık, yedekler şifreli

## Değişim ve işletim
- [ ] Migration eski ve yeni kodla uyumlu; `lock_timeout` var
- [ ] Geri dönüş planı yazılı
- [ ] Pano, alarm ve runbook var; alarmın sahibi belli
- [ ] Aylık maliyet tahmini
