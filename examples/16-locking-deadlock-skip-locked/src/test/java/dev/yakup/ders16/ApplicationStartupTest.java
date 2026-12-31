package dev.yakup.ders16;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.jdbc.core.JdbcTemplate;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;

import java.math.BigDecimal;
import java.util.concurrent.ConcurrentLinkedQueue;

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
    TransferService transfers;
    @Autowired
    JobWorker worker;

    @Test
    void flywayHikariOptionsTransferVeWorkerCalisir() {
        // Hikari data-source-properties.options ile gelen oturum ayarları:
        assertThat(jdbc.queryForObject("SHOW lock_timeout", String.class)).isEqualTo("5s");
        assertThat(jdbc.queryForObject("SHOW idle_in_transaction_session_timeout", String.class)).isEqualTo("1min");

        jdbc.update("INSERT INTO accounts VALUES (1, 100), (2, 100)");
        transfers.transfer(2, 1, new BigDecimal("30"));
        assertThat(jdbc.queryForObject("SELECT balance FROM accounts WHERE id = 1", BigDecimal.class))
                .isEqualByComparingTo("130");

        jdbc.update("INSERT INTO jobs (queue, payload) SELECT 'mail', 'm' || g FROM generate_series(1, 25) g");
        ConcurrentLinkedQueue<String> seen = new ConcurrentLinkedQueue<>();
        int total = 0;
        int n;
        while ((n = worker.pollOnce("mail", job -> seen.add(job.payload()))) > 0) {
            total += n;
        }
        assertThat(total).isEqualTo(25);
        assertThat(seen).hasSize(25).doesNotHaveDuplicates();
    }
}
