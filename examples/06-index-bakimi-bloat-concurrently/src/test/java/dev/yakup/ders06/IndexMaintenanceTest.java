package dev.yakup.ders06;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.transaction.support.TransactionTemplate;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.Statement;
import java.time.Duration;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class IndexMaintenanceTest extends PostgresTestBase {

    private static final String INDEX = "orders_customer_created_idx";

    @Autowired
    IndexMaintenance maintenance;
    @Autowired
    IndexHealth health;
    @Autowired
    DataSource dataSource;
    @Autowired
    TransactionTemplate tx;

    @Test
    void rebuildShrinksBloatedIndex() {
        jdbc.execute("TRUNCATE orders");
        jdbc.update("INSERT INTO orders (customer_id, status) SELECT g, 'NEW' FROM generate_series(1, 100000) g");
        jdbc.update("DELETE FROM orders WHERE customer_id % 10 <> 0");
        long before = size();

        assertThat(maintenance.rebuild(INDEX, Duration.ofMinutes(1))).isTrue();

        assertThat(size()).isLessThan(before / 5);
        assertThat(health.invalid()).isEmpty();
    }

    /** Başka tablodaki eski bir snapshot REINDEX'i bekletir; süre dolunca geriye _ccnew kalmamalı. */
    @Test
    void timeoutLeavesNoInvalidIndexBehind() throws Exception {
        jdbc.execute("CREATE TABLE IF NOT EXISTS unrelated (x int)");
        try (Connection old = dataSource.getConnection(); Statement st = old.createStatement()) {
            old.setAutoCommit(false);
            old.setTransactionIsolation(Connection.TRANSACTION_REPEATABLE_READ);
            st.execute("SELECT count(*) FROM unrelated");

            assertThatThrownBy(() -> maintenance.rebuild(INDEX, Duration.ofSeconds(2)))
                    .hasRootCauseMessage("ERROR: canceling statement due to statement timeout");
            old.rollback();
        }
        assertThat(health.invalid()).isEmpty();
    }

    @Test
    void refusesToRunInsideTransaction() {
        assertThatThrownBy(() -> tx.executeWithoutResult(s -> maintenance.rebuild(INDEX, Duration.ofSeconds(5))))
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("@Transactional");
    }

    private long size() {
        Long bytes = jdbc.queryForObject("SELECT pg_relation_size(to_regclass(?))", Long.class, INDEX);
        return bytes == null ? 0 : bytes;
    }
}
