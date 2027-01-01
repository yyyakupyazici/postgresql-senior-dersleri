package dev.yakup.ders17;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.actuate.health.Health;
import org.springframework.boot.actuate.health.Status;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.jdbc.core.JdbcTemplate;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;

import java.time.Instant;
import java.time.temporal.ChronoUnit;

import static org.assertj.core.api.Assertions.assertThat;

@SpringBootTest
@Testcontainers
class ApplicationStartupTest {

    @Container
    @ServiceConnection
    static PostgreSQLContainer<?> postgres = new PostgreSQLContainer<>("postgres:17");

    @Autowired
    JdbcTemplate jdbc;
    @Autowired
    ChunkedPurger purger;
    @Autowired
    VacuumHealthIndicator vacuum;

    @Test
    void flywayHikariOptionsPurgerVeHealthCalisir() {
        assertThat(jdbc.queryForObject("SHOW idle_in_transaction_session_timeout", String.class)).isEqualTo("1min");
        assertThat(jdbc.queryForObject("SHOW statement_timeout", String.class)).isEqualTo("30s");
        assertThat(jdbc.queryForObject("SELECT array_to_string(reloptions, ',') FROM pg_class WHERE relname = 'sessions'",
                String.class)).contains("fillfactor=90", "autovacuum_vacuum_scale_factor=0.02");

        jdbc.update("INSERT INTO sessions (user_id, token, created_at) "
                + "SELECT g, 't' || g, now() - interval '40 days' FROM generate_series(1, 12000) g");
        ChunkedPurger.Result r = purger.purgeSessionsOlderThan(Instant.now().minus(30, ChronoUnit.DAYS));
        assertThat(r.deleted()).isEqualTo(12_000);
        assertThat(r.transactions()).isEqualTo(3);              // batch-size 5000

        Health h = vacuum.health();
        assertThat(h.getStatus()).isEqualTo(Status.UP);
        assertThat(h.getDetails()).containsEntry("warning", false);
    }
}
