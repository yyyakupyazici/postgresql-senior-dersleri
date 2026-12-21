# Ders 08 örneği — Join algoritmaları ve work_mem (Spring Boot)

Java 21, Spring Boot 3.5, JdbcTemplate, Flyway, Testcontainers (PostgreSQL 17).

| Dosya | Ne gösterir |
|---|---|
| `WorkMem` | `SET LOCAL work_mem`: yalnızca aktif transaction için, transaction yoksa hata |
| `OrderReports` | Ağır raporda bellek yükseltme, `NOT IN` yerine `NOT EXISTS` |
| `PlanShape` | Join türü, temp blok ve hash batch sayısını testte okuma |
| `ForeignKeyIndexes` | Index'i olmayan foreign key'leri bulma |
| `JoinAndWorkMemTest` | Bunların CI bekçileri |

## Çalıştırma

```bash
# 1) Testcontainers ile (Docker gerekir)
mvn -q verify

# 2) Projedeki compose.yaml ile (5439 portu)
docker compose up -d --wait
DERS_PG_URL=jdbc:postgresql://localhost:5439/ders08_app mvn -q verify
docker compose down -v
```

> Ders hazırlanırken Maven Central ve Docker Hub'a erişim olmadığı için `mvn verify` **çalıştırılamadı**.
> Ana sınıflar başka kütüphane sürümleriyle derlenip PostgreSQL 16'ya karşı denendi; ayrıntı dersin 6.4 bölümünde.
