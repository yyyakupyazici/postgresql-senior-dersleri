# 12 — Güvenlik ve çok kiracılık

**Architect sorusu:** Bir geliştirici `WHERE tenant_id = ?` yazmayı unutursa ne olur? Cevap "code review yakalar" ise tasarım eksik.

## Ölçüm

| Deneme | Sonuç |
|---|---|
| Tenant ayarlanmamış bağlantı | 0 satır (güvenli varsayılan) |
| Tenant 7 iken `WHERE tenant_id = 1` | 0 satır |
| Başka tenant adına INSERT | `violates row-level security policy` |
| Tablo sahibi / superuser | **1.000.000 satır**: RLS'i atlar |
| Normal view üzerinden | **1.000.000 satır**: RLS'i deler |
| `security_invoker = true` view (PG15+) | 4.946 satır, doğru |

**RLS performansı politikanın yazımına bağlı:**

| Politika | Buffer | Süre |
|---|---|---|
| `tenant_id = (SELECT current_setting(...)::int)` | 54 | **0,85 ms** |
| `tenant_id = volatile_fonksiyon()` | 7.137 | 406 ms |

## Karar: kiracı izolasyonu

| Model | Uygun | Bedel |
|---|---|---|
| Ortak tablo + `tenant_id` + RLS | Çok sayıda küçük müşteri | Gürültülü komşu; tek tenant'ı geri yüklemek zor |
| Tenant başına şema | Onlarca, en fazla birkaç yüz | Migration N kez, katalog şişer |
| Tenant başına veritabanı | Az, büyük, regülasyonlu müşteri | Bağlantı ve operasyon maliyeti |

Karma model yaygındır: küçükler ortak, büyük müşteri (buradaki tenant 1) ayrı.

- **Üç rol:** şema sahibi (sadece migration), uygulama (DML), rapor (salt okunur, kolon bazlı yetki, `statement_timeout`). Uygulama asla tablo sahibi olarak bağlanmasın.
- `SECURITY DEFINER` fonksiyonda `SET search_path` zorunlu.
- Denetim izini ayrı tabloya, uygulama rolünün silemeyeceği şekilde yaz. Laboratuvardaki trigger yalnız değişen alanı saklar.

## Spring tarafı
- Tenant'ı her transaction'ın başında `set_config('app.tenant_id', ?, true)` ile ver. `true` = transaction'a özel; `false` verirsen havuzdaki sonraki isteğe sızar (modül 07'de ölçüldü).
- Testte iki tenant yarat ve **uygulama rolüyle** bağlan; superuser ile yazılan RLS testi hiçbir şeyi kanıtlamaz.

**Düşün:** KVKK silme talebi geldi. Yedekler, WAL arşivi, Kafka topic'i ve replika için cevabın ne?
