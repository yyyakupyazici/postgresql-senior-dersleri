# 17 — Vaka: kampanya günü

Her şeyin birleştiği yer. 1M siparişlik platform, 32 eşzamanlı istemci, 2 okuma : 1 yazma. Sistem sürünüyor. Önce [lab.sh](lab.sh) içindeki başlangıç senaryosuna bak ve kendi teşhisini yaz, sonra aşağıyı oku.

| Adım | tps | p95 | Ne öğretti |
|---|---|---|---|
| 0. Başlangıç | **48** | 1.107 ms | `pg_stat_statements`: sürenin neredeyse tamamı liste sorgusu |
| 1. Doğru index | 465 | 371 ms | Darboğaz **yer değiştirdi**: artık sıcak sayaç (247 sn bekleme) |
| 2. Sıcak sayaç → ekleme | 5.031 | 17,7 ms | Transaction'ın sonuna kadar tutulan tek satır kilidi herkesi sıraya dizmiş |
| 3. Dış çağrı transaction dışında | 4.817 | 18,7 ms | **Kazanç yok**: burada her istemcinin kendi bağlantısı var. Havuz darsa fark büyür (modül 07) |
| 4. Keyset | 7.002 | 13,3 ms | Derin sayfalar ucuzladı |
| 5. `updated_at` index'i silindi | 7.119 | 13,0 ms | Ölçüm gürültüsü içinde; asıl kazancı WAL ve bloat |

**48 → 7.119 tps, p95 1.107 → 13 ms. Donanım aynı.**

## Çıkarımlar
1. **Önce ölç, tek şey değiştir, tekrar ölç.** 3. ve 5. adım ezbere "kazanç" diye sunulurdu; sayılar öyle demiyor.
2. Darboğaz hep bir tanedir ve çözülünce yer değiştirir.
3. İlk iki düzeltme kazancın çoğunu getirdi, ikisi de donanım ya da yeni teknoloji istemedi.

## Postmortem ödevi
Bu olay için yaz: zaman çizelgesi, etki, kök neden, neden daha önce yakalanmadı, kalıcı önlemler. "Dikkat edeceğiz" önlem değildir; CI'da plan testi, yük testi, alarm önlemdir.
