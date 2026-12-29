package dev.yakup.ders14;

import org.junit.jupiter.api.Test;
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
import java.time.ZoneOffset;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Spring Boot kablolaması: Flyway V1 parent'ı kurar, PartitionMaintenanceJob açılışta (saat 2026-12-29)
 * 2026-12 .. 2027-03 partition'larını ATTACH ile açar. Diğer testler Spring'siz (PostgresTestBase).
 */
@SpringBootTest
class ApplicationStartupTest {

    private static final String EXTERNAL_URL = System.getenv("DERS_PG_URL");

    @SuppressWarnings("resource")
    private static final PostgreSQLContainer<?> POSTGRES = EXTERNAL_URL != null ? null
            : new PostgreSQLContainer<>("postgres:17");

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
            return Clock.fixed(Instant.parse("2026-12-29T18:00:00Z"), ZoneOffset.UTC);
        }
    }

    @Autowired
    JdbcTemplate jdbc;

    @Autowired
    PartitionOps ops;

    @Test
    void startupCreatesMonthsAheadViaAttach() throws Exception {
        assertThat(ops.partitions("events")).extracting(PartitionOps.Partition::name)
                .containsExactly("events_2026_12", "events_2027_01", "events_2027_02", "events_2027_03");
        assertThat(jdbc.queryForObject(
                "SELECT count(*) FROM pg_index i JOIN pg_inherits h ON h.inhrelid = i.indexrelid "
                        + "WHERE i.indrelid = 'public.events_2027_03'::regclass", Long.class)).isEqualTo(3);
    }
}
