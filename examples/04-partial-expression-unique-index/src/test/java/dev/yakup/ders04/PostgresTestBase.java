package dev.yakup.ders04;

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
 *   DERS_PG_URL=jdbc:postgresql://localhost:5432/ders04_app mvn -q verify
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

    /** 200k sipariş (1000'i PENDING) ve 100k kullanıcı (%10'u silinmiş). */
    @BeforeEach
    void seedOnce() {
        Long count = jdbc.queryForObject("SELECT count(*) FROM orders", Long.class);
        if (count != null && count > 0) {
            return;
        }
        jdbc.execute("""
                INSERT INTO orders
                SELECT g, 1 + g % 20000, CASE WHEN g % 200 = 1 THEN 'PENDING' ELSE 'DELIVERED' END,
                       (g % 50000) / 100.0, timestamptz '2026-01-01' + g * interval '1 minute'
                FROM generate_series(1, 200000) g
                """);
        jdbc.execute("""
                INSERT INTO app_user (email, full_name, deleted_at)
                SELECT CASE WHEN g % 3 = 0 THEN 'User' ELSE 'user' END || g || '@Example.com', 'Kullanici ' || g,
                       CASE WHEN g % 10 = 0 THEN timestamptz '2026-06-01' END
                FROM generate_series(1, 100000) g
                """);
        jdbc.execute("VACUUM ANALYZE orders");
        jdbc.execute("VACUUM ANALYZE app_user");
    }
}
