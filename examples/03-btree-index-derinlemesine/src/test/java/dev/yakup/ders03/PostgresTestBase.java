package dev.yakup.ders03;

import org.junit.jupiter.api.BeforeEach;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

/**
 * Varsayılan: Testcontainers ile postgres:17 kaldırılır (Docker gerekir).
 * DERS_PG_URL verilirse o veritabanı kullanılır (boş, ayrı bir veritabanı ver):
 *   DERS_PG_URL=jdbc:postgresql://localhost:5432/ders03_app mvn -q verify
 */
@SpringBootTest
abstract class PostgresTestBase {

    private static final String EXTERNAL_URL = System.getenv("DERS_PG_URL");

    @SuppressWarnings("resource")
    private static final PostgreSQLContainer<?> POSTGRES =
            EXTERNAL_URL != null ? null : new PostgreSQLContainer<>("postgres:17");

    static {
        if (POSTGRES != null) {
            POSTGRES.start();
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

    @Autowired
    protected PlanInspector plans;

    /** 300k sipariş, 300 kiracı, 60k müşteri. Planlar ancak gerçekçi hacimde anlamlıdır. */
    @BeforeEach
    void seedOnce() {
        Long count = jdbc.queryForObject("SELECT count(*) FROM orders", Long.class);
        if (count != null && count > 0) {
            return;
        }
        jdbc.execute("""
                INSERT INTO orders
                SELECT g,
                       1 + (hashint4(g)::bigint & 2147483647) % 300,
                       1 + (hashint4(g + 7)::bigint & 2147483647) % 60000,
                       CASE WHEN g % 50 = 1 THEN 'PENDING' WHEN g % 12 = 0 THEN 'SHIPPED'
                            ELSE 'DELIVERED' END,
                       round(((hashint4(g + 13)::bigint & 2147483647) % 50000 / 100.0)::numeric, 2),
                       timestamptz '2026-01-01' + (g / 2) * interval '1 minute',  -- bilerek eşit created_at'ler
                       repeat(md5(g::text), 2)
                FROM generate_series(1, 300000) g
                """);
        jdbc.execute("VACUUM ANALYZE orders");
    }
}
