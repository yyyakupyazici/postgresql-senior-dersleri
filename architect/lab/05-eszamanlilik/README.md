# 05 — Eşzamanlılık

**Architect sorusu:** İki istek aynı milisaniyede gelirse hangi iş kuralı bozulur? Testte görünmez, kampanya gününde görünür.

## Ölçüm: stok 1.000, talep 1.600, 16 istemci

| Yöntem | Satılan | Kalan stok | tps |
|---|---|---|---|
| Oku → Java'da kontrol et → yaz | **1.600** | 870 | 1.912 |
| `SELECT ... FOR UPDATE` | 1.000 | 0 | 2.067 |
| `SERIALIZABLE` + tekrar deneme | 1.000 | 0 | 1.102 |
| `UPDATE ... WHERE adet > 0` (atomik) | 1.000 | 0 | **4.452** |

İlk satır çoğu kod tabanında `@Transactional` içinde durur ve doğru görünür. `READ COMMITTED` onu korumaz.

**Write skew:** "Nöbette en az 1 kişi kalsın" kuralında iki kişi aynı anda çıktı. `REPEATABLE READ`'de 0 kişi kaldı, `SERIALIZABLE` birini geri çevirdi.

| Desen | Kötü | İyi |
|---|---|---|
| İş kuyruğu, 8 worker | `FOR UPDATE`: 307 tps | `SKIP LOCKED`: **2.127 tps** |
| Sıcak sayaç, 16 istemci | Tek satır: 322 tps | 16 parça: 3.225 · sadece INSERT: **5.261** |
| İki satır kilitleme | Rastgele sıra: 42 tps, 76 deadlock | Küçük id önce: **4.143 tps, 0 deadlock** |

## Karar

| Kural | Araç |
|---|---|
| Tek satırda sayı (stok, bakiye) | Koşullu atomik `UPDATE`, arkada `CHECK` |
| Tekillik | `UNIQUE` + `ON CONFLICT` |
| Aralık çakışması | `EXCLUDE` |
| Kullanıcı formu düzenliyor | Optimistic lock (`@Version`) |
| Birden çok satıra yayılan kural | `SERIALIZABLE` + tekrar, ya da kuralı temsil eden satırı kilitle |
| Sıcak sayaç | Parçala ya da olay ekle, sonra topla |

## Spring tarafı
- Tekrar deneme transaction'ın **dışında** olmalı: `@Retryable` dış bean'de, `@Transactional` içtekinde. Sadece `40001` ve `40P01` tekrar denenir ([`Tx.tekrarli`](../../kod/src/main/java/dev/yakup/architect/Tx.java)).
- `spring.jpa.open-in-view=false`.

**Düşün:** Uçakta 180 koltuk var, müşteri koltuk seçip 10 dakika ödeme ekranında bekliyor. Kilidi 10 dakika tutmadan nasıl çözersin?
