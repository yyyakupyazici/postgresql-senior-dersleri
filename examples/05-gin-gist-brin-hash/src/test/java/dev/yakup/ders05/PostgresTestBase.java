package dev.yakup.ders05;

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
 *   DERS_PG_URL=jdbc:postgresql://localhost:5432/ders05_app mvn -q verify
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

    /** 100k ürün (500 marka) ve zaman sıralı 500k olay. */
    @BeforeEach
    void seedOnce() {
        Long count = jdbc.queryForObject("SELECT count(*) FROM product", Long.class);
        if (count != null && count > 0) {
            return;
        }
        jdbc.execute("""
                INSERT INTO product
                SELECT g, 'Ürün RUN-' || g,
                       jsonb_build_object('brand', 'marka' || g % 500,
                                          'color', (ARRAY['siyah','beyaz','mavi'])[1 + g % 3], 'stock', g % 1000)
                FROM generate_series(1, 100000) g
                """);
        jdbc.execute("""
                INSERT INTO event
                SELECT g, g % 5000, timestamptz '2026-01-01 00:00+03' + g * interval '5 seconds', g % 100
                FROM generate_series(1, 500000) g
                """);
        jdbc.execute("VACUUM ANALYZE product");   // GIN pending list'i de boşaltır
        jdbc.execute("VACUUM ANALYZE event");     // BRIN'de özetlenmemiş aralıkları özetler
    }
}
