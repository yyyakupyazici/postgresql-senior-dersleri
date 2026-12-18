# Ölçekleme merdiveni

Bir basamağı bitirmeden sonrakine çıkma. Her basamak kalıcı karmaşıklık ekler.

| # | Basamak | Çıkış kanıtı | Eklediği bedel |
|---|---|---|---|
| 1 | Sorgu ve index ([02](../lab/02-sorgu-ve-index/README.md), [03](../lab/03-planner-join-bellek/README.md)) | İlk 10 sorgu ölçüldü | Yazma bedeli |
| 2 | Kilit ve transaction süresi ([05](../lab/05-eszamanlilik/README.md)) | Lock beklemesi düşük | Kod disiplini |
| 3 | Havuz ([07](../lab/07-baglanti-ve-havuz/README.md)) | CPU dolmadan kuyruk yok | PgBouncer kısıtları |
| 4 | Vacuum, checkpoint, donanım ([08](../lab/08-vacuum-ve-bloat/README.md), [04](../lab/04-yazma-performansi/README.md)) | Çalışma kümesi RAM'de | Para |
| 5 | Partitioning ([06](../lab/06-partitioning/README.md)) | Saklama ucuz | Global tekillik yok |
| 6 | Okuma modeli, cache ([13](../lab/13-okuma-modelleri/README.md)) | Bayatlık kabul edildi | Tutarlılık borcu |
| 7 | Okuma replikası ([10](../lab/10-replikasyon-ve-ha/README.md)) | Okuma baskın | Replikasyon gecikmesi |
| 8 | Servis/alan bazında ayrı veritabanı | Sahiplik net | Dağıtık transaction yok, outbox şart |
| 9 | Sharding (Citus, uygulama seviyesi) | **Yazma** tek makineyi aştı | Shard key kalıcı, şardlar arası sorgu pahalı |

**Replika yazmayı ölçeklemez:** her replika bütün yazmayı tekrar uygular. Yazma darboğazında 7. basamak işe yaramaz.

## Sharding'den önce cevaplanacaklar
1. Yazma darboğazı gerçekten CPU/disk mi, yoksa tek bir sıcak satır mı? Vakada ikincisiydi.
2. Sorguların %95'i shard key içeriyor mu?
3. En büyük tenant tek şarda sığıyor mu? (Bizde tenant 1 = %40)
4. Şardlar arası tekillik, rapor ve yeniden dengeleme nasıl olacak?

## Ne zaman PostgreSQL değil?

| İhtiyaç | PostgreSQL ne zaman yeter | Ayrı sistem sinyali |
|---|---|---|
| Tam metin arama | `tsvector` + GIN, `pg_trgm` | Karmaşık sıralama, facet, yazım hatası toleransı merkezdeyse |
| Analitik | Özet tablo, BRIN, replika | TB'larca veride serbest sorgu → kolon tabanlı sistem |
| Kuyruk | `SKIP LOCKED` (burada 2.127 iş/sn) | Çok tüketici grubu, tekrar okuma, yüksek hacim → Kafka |
| Cache | `shared_buffers` + iyi index | Mikrosaniye, TTL, rate limit sayaçları → Redis |
| Vektör | `pgvector` | Çok büyük koleksiyon + yüksek QPS; önce ölç |
| Zaman serisi | Partition + BRIN | Sıkıştırma ve downsampling merkezdeyse |

Varsayılan cevap "PostgreSQL'de kal"dır. Ayrı sistem isteyen taraf **ölçülmüş** sınırı gösterir.
