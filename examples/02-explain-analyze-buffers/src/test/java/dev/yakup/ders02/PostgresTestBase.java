package dev.yakup.ders02;

import org.junit.jupiter.api.BeforeEach;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

/**
 * Varsayılan: Testcontainers ile postgres:17 kaldırılır (Docker gerekir).
 * DERS_PG_URL ortam değişkeni verilirse onun yerine o veritabanı kullanılır, ör:
 *   DERS_PG_URL=jdbc:postgresql://localhost:5432/ders02_app mvn -q verify
 * (Boş, ayrı bir veritabanı ver: Flyway orada tablo oluşturur.)
 */
@SpringBootTest
abstract class PostgresTestBase {

    private static final String EXTERNAL_URL = System.getenv("DERS_PG_URL");

    @SuppressWarnings("resource")
    private static final PostgreSQLContainer<?> POSTGRES =
            EXTERNAL_URL != null ? null : new PostgreSQLContainer<>("postgres:17");

    static {
        if (POSTGRES != null) {
            POSTGRES.start();   // tüm test sınıfları için tek container (singleton pattern)
        }
    }

    @DynamicPropertySource
    static void datasource(DynamicPropertyRegistry registry) {
        if (POSTGRES != null) {
            registry.add("spring.datasource.url", POSTGRES::getJdbcUrl);
            registry.add("spring.datasource.username", POSTGRES::getUsername);
            registry.add("spring.datasource.password", POSTGRES::getPassword);
        }
    }

    @Autowired
    protected JdbcTemplate jdbc;

    /** Planlar ancak gerçekçi hacimde anlamlıdır: 20k müşteri, 200k sipariş. */
    @BeforeEach
    void seedOnce() {
        Long count = jdbc.queryForObject("SELECT count(*) FROM orders", Long.class);
        if (count != null && count > 0) {
            return;
        }
        jdbc.execute("""
                INSERT INTO customers
                SELECT g, 'user' || g || '@example.com',
                       (ARRAY['TR','DE','NL','US','GB'])[1 + (g % 5)],
                       now() - (g % 1000) * interval '1 day'
                FROM generate_series(1, 20000) g
                """);
        jdbc.execute("""
                INSERT INTO orders
                SELECT g,
                       1 + (hashint4(g)::bigint & 2147483647) % 20000,
                       CASE WHEN g % 1000 = 0 THEN 'FAILED'
                            WHEN g % 50   = 1 THEN 'PENDING'
                            WHEN g % 12   = 0 THEN 'SHIPPED'
                            ELSE 'DELIVERED' END,
                       round((random() * 500)::numeric, 2),
                       timestamptz '2026-01-01' + g * interval '2 minutes',
                       NULL
                FROM generate_series(1, 200000) g
                """);
        jdbc.execute("VACUUM ANALYZE customers");
        jdbc.execute("VACUUM ANALYZE orders");
    }
}
