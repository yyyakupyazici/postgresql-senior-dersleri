# 09 — Kesintisiz şema değişikliği

**Architect sorusu:** Bu migration çalışırken eski **ve** yeni kod aynı anda ayaktaysa ikisi de çalışır mı? Rolling deploy'da cevap "evet" olmak zorunda.

## Ölçüm 1: kilit kuyruğu

```
 bekleyen  |  bekleten   | sure
 migration | {rapor}     | 1 sn       ← ADD COLUMN, normalde 1 ms
 api       | {migration} | 0,5 sn     ← basit SELECT, migration'ın arkasında
```

Rapor API'yi engellemiyor. Sırada bekleyen `ALTER` engelliyor. `SET lock_timeout = '300ms'` ile migration vazgeçti, API 1,6 ms'de cevap aldı.

## Ölçüm 2: hangi ALTER tehlikeli? (1M satır)

| İşlem | Süre | Tabloyu yeniden yazar |
|---|---|---|
| `ADD COLUMN ... DEFAULT 5` | 0,7 ms | Hayır |
| `ADD COLUMN ... DEFAULT random()` | 858 ms | **Evet** |
| `varchar(50)` → `varchar(100)` | 0,3 ms | Hayır |
| `int` → `bigint` | 1.090 ms | **Evet** |
| `SET NOT NULL` | 207 ms, tam kilit | Hayır ama tarar |
| `CHECK NOT VALID` + `VALIDATE` + `SET NOT NULL` | 0,5 + 92 + 0,2 ms | Hayır; uzun kısım yazmayı durdurmaz |
| `FK NOT VALID` + `VALIDATE` | 0,7 + 290 ms | Hayır |

1 milyar satırda 1.090 ms kabaca 18 dakikalık **tam kilit** olur.

## Ölçüm 3: canlı trafikte `int` → `bigint`

800 yazma/sn altında genişlet → trigger → parti parti doldur → `CONCURRENTLY` index → tek kısa transaction'da geçiş: 9.462 yazmanın **0'ı** başarısız, en uzun bekleme **36 ms**.

> 🐛 **Bu laboratuvarın ilk sürümü bozuktu.** Backfill'i 300.000. satıra kadar yapmıştım; script başlarken, trigger kurulmadan önce giren satırlar `NULL` kaldı ve `VALIDATE` bunu yakaladı. Doğrusu: üst sınırı **trigger'dan sonra** oku. Prod'da da seni `VALIDATE` adımı kurtarır, atlama.

## Karar: genişlet → taşı → daralt
1. Genişlet (yeni kolon, nullable) → deploy: iki yere yaz
2. Doldur → deploy: yeniden oku
3. Daralt → **ayrı sürümde** eskiyi sil

## Spring tarafı
- Migration kullanıcısında `lock_timeout = '2s'`, başarısızlıkta tekrar. `CONCURRENTLY` için `lock_timeout = 0` ([Ders 06](../../../lessons/06-index-bakimi-bloat-concurrently/README.md)).
- Büyük backfill'i Flyway'e koyma, ayrı job yap. `ddl-auto=validate`.
- Kolon silmeden önce entity'den kaldır ve deploy et; Hibernate bütün kolonları adıyla seçer.

**Düşün:** `status` kolonunun adı `state` olacak. Kaç deploy gerekir?
