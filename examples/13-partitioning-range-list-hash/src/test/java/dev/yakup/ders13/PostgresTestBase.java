package dev.yakup.ders13;

import org.junit.jupiter.api.BeforeEach;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

import java.time.Clock;
import java.time.Instant;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.util.List;

/**
 * Varsayılan: Testcontainers ile postgres:17.
 * DERS_PG_URL verilirse o (boş) veritabanı kullanılır:
 *   DERS_PG_URL=jdbc:postgresql://localhost:5444/ders13_app mvn -q verify
 *
 * Saat 2026-12-28'e sabit: açılışta 2026-12 .. 2027-03 partition'ları açılır.
 */
@SpringBootTest
abstract class PostgresTestBase {

    static final Instant NOW = Instant.parse("2026-12-28T18:00:00Z");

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

    @TestConfiguration
    static class FixedClock {
        @Bean
        @Primary
        Clock testClock() {
            return Clock.fixed(NOW, ZoneOffset.UTC);
        }
    }

    @Autowired
    protected JdbcTemplate jdbc;

    @Autowired
    protected PartitionMaintenance maintenance;

    /**
     * Her test temiz başlar: 2026-01 .. 2027-03 arası 15 aylık partition, 2026 yılına yayılmış 36.500 olay
     * (her 4 saatte 1 x 5 müşteri ~ günde 30, toplam 365 gün * 100 = 36.500), olay tipleri sırayla.
     */
    @BeforeEach
    void seed() {
        jdbc.execute("TRUNCATE events");
        maintenance.ensureMonthlyPartitions("events", YearMonth.of(2026, 1), 14);
        jdbc.execute("""
                INSERT INTO events (created_at, customer_id, event_type, payload)
                SELECT timestamptz '2026-01-01 00:00+00' + (g * interval '864 seconds'),
                       1 + g % 50,
                       (ARRAY['login','view','order'])[1 + g % 3],
                       'p' || g
                FROM generate_series(0, 36499) g""");
        jdbc.execute("ANALYZE events");
    }

    protected String plan(String sql, Object... args) {
        List<String> lines = jdbc.queryForList("EXPLAIN (COSTS OFF) " + sql, String.class, args);
        return String.join("\n", lines);
    }

    protected String analyzedPlan(String sql, Object... args) {
        List<String> lines = jdbc.queryForList("EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) " + sql, String.class, args);
        return String.join("\n", lines);
    }

    /** Plandaki partition (heap) taraması sayısı. Index satırları ("on events_2026_05_..._idx") sayılmaz. */
    protected static long scannedPartitions(String plan) {
        return plan.lines().filter(l -> PARTITION_SCAN.matcher(l).find()).count();
    }

    private static final java.util.regex.Pattern PARTITION_SCAN =
            java.util.regex.Pattern.compile(" on events_\\d{4}_\\d{2}( |$)");
}
