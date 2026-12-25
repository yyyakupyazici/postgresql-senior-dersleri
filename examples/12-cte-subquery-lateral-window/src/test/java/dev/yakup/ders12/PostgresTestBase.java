package dev.yakup.ders12;

import org.junit.jupiter.api.BeforeEach;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

import java.util.List;

/**
 * Varsayılan: Testcontainers ile postgres:17.
 * DERS_PG_URL verilirse o (boş) veritabanı kullanılır:
 *   DERS_PG_URL=jdbc:postgresql://localhost:5443/ders12_app mvn -q verify
 */
@SpringBootTest
abstract class PostgresTestBase {

    /** Seed'deki "şimdi": testler saate bağlı olmasın. */
    static final String NOW = "2026-12-24 12:00+00";

    private static final String EXTERNAL_URL = System.getenv("DERS_PG_URL");

    @SuppressWarnings("resource")
    private static final PostgreSQLContainer<?> POSTGRES = EXTERNAL_URL != null ? null
            : new PostgreSQLContainer<>("postgres:17").withCommand("postgres", "-c", "fsync=off");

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

    /**
     * 1000 müşteri (991..1000'in hiç siparişi yok), 7 bölge, her 10. müşteri kurumsal;
     * 341 düğümlük 5 seviyeli kategori ağacı; 20.000 sipariş, NOW'dan geriye 7'şer dakika (~97 gün);
     * kara listede 5 ve 10.
     */
    @BeforeEach
    void seed() {
        jdbc.execute("TRUNCATE orders, blocked_customers, categories, customers");
        jdbc.execute("""
                INSERT INTO customers
                SELECT g, 'musteri-' || g,
                       (ARRAY['marmara','ege','akdeniz','ic-anadolu','karadeniz','dogu','guneydogu'])[1 + g % 7],
                       CASE WHEN g % 10 = 0 THEN 'kurumsal' ELSE 'bireysel' END
                FROM generate_series(1, 1000) g""");
        jdbc.execute("INSERT INTO categories VALUES (1, NULL, 'kok')");
        jdbc.execute("INSERT INTO categories SELECT g, (g - 2) / 4 + 1, 'kategori-' || g FROM generate_series(2, 341) g");
        jdbc.execute("""
                INSERT INTO orders
                SELECT g, 1 + g % 990, 1 + g % 341, (g % 1000) + 0.50,
                       timestamptz '%s' - g * interval '7 minutes'
                FROM generate_series(1, 20000) g""".formatted(NOW));
        jdbc.execute("INSERT INTO blocked_customers VALUES (5, 'chargeback'), (10, 'fraud')");
        jdbc.execute("ANALYZE customers, categories, orders, blocked_customers");
    }

    protected String plan(String sql, Object... args) {
        List<String> lines = jdbc.queryForList("EXPLAIN (COSTS OFF) " + sql, String.class, args);
        return String.join("\n", lines);
    }
}
