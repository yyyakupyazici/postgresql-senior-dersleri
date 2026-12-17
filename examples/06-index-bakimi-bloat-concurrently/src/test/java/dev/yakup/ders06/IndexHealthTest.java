package dev.yakup.ders06;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.dao.DataAccessException;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class IndexHealthTest extends PostgresTestBase {

    @Autowired
    IndexHealth health;

    @AfterEach
    void cleanup() {
        jdbc.execute("DROP INDEX IF EXISTS orders_status_uq, orders_customer_dup");
        jdbc.execute("TRUNCATE orders");
    }

    /** Migration'lar bittiğinde şemada INVALID veya gereksiz index kalmamalı: CI bekçisi. */
    @Test
    void migrationsLeaveCleanIndexes() {
        assertThat(health.invalid()).isEmpty();
        assertThat(health.redundant()).isEmpty();
    }

    @Test
    void failedConcurrentBuildIsReported() {
        jdbc.update("INSERT INTO orders (customer_id, status) VALUES (1, 'NEW'), (2, 'NEW')");

        assertThatThrownBy(() -> jdbc.execute(
                "CREATE UNIQUE INDEX CONCURRENTLY orders_status_uq ON orders (status)"))
                .isInstanceOf(DataAccessException.class);

        assertThat(health.invalid()).extracting(IndexHealth.InvalidIndex::name).containsExactly("orders_status_uq");
    }

    @Test
    void prefixIndexIsReportedWithItsCover() {
        jdbc.execute("CREATE INDEX orders_customer_dup ON orders (customer_id)");

        assertThat(health.redundant()).singleElement().satisfies(r -> {
            assertThat(r.name()).isEqualTo("orders_customer_dup");
            assertThat(r.coveredBy()).isEqualTo("orders_customer_created_idx");
        });
    }
}
