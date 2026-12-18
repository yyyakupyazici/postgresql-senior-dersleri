package dev.yakup.ders07;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.transaction.support.TransactionTemplate;

import java.math.BigDecimal;
import java.util.List;
import java.util.stream.IntStream;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class StatisticsTest extends PostgresTestBase {

    private static final int NEW_IMPORT = 21;

    @Autowired
    ReconciliationService service;
    @Autowired
    TableStatistics statistics;
    @Autowired
    PlanEstimates estimates;
    @Autowired
    TransactionTemplate tx;

    @BeforeEach
    void seedOldImports() {
        jdbc.execute("ALTER TABLE payments SET (autovacuum_enabled = off)");   // test belirlenimci olsun
        jdbc.execute("ALTER TABLE bank_lines SET (autovacuum_enabled = off)");
        jdbc.execute("TRUNCATE payments, bank_lines, orders");
        jdbc.update("INSERT INTO payments SELECT 1 + (g - 1) / 2000, 'R' || g, g % 1000 FROM generate_series(1, 40000) g");
        jdbc.update("INSERT INTO bank_lines SELECT * FROM payments");
        statistics.analyze("payments");
        statistics.analyze("bank_lines");
    }

    @Test
    void plainInsertLeavesPlannerBlind() {
        jdbc.update("INSERT INTO payments SELECT ?, 'N' || g, g FROM generate_series(1, 2000) g", NEW_IMPORT);

        assertThat(scanError("payments")).isGreaterThan(100);
    }

    @Test
    void importRefreshesStatisticsAndAvoidsNestedLoop() {
        List<ReconciliationService.Line> lines = lines(2000);

        service.importLines(NEW_IMPORT, lines, lines);

        assertThat(scanError("payments")).isLessThan(2);
        assertThat(estimates.of(ReconciliationService.MATCH_SQL, NEW_IMPORT))
                .extracting(PlanEstimates.NodeEstimate::node).doesNotContain("Nested Loop");
        assertThat(service.countMatched(NEW_IMPORT)).isEqualTo(2000);
    }

    @Test
    void statisticsRollBackWithTheData() {
        tx.executeWithoutResult(status -> {
            service.importLines(NEW_IMPORT, lines(2000), lines(2000));
            status.setRollbackOnly();
        });

        Integer known = jdbc.queryForObject("""
                SELECT count(*) FROM pg_stats
                WHERE tablename = 'payments' AND attname = 'import_id'
                  AND ? = ANY (most_common_vals::text::int[])
                """, Integer.class, NEW_IMPORT);
        assertThat(known).isZero();
    }

    @Test
    void missingPrivilegeIsNotSwallowed() {
        jdbc.execute("DROP ROLE IF EXISTS ders07_reader");
        jdbc.execute("CREATE ROLE ders07_reader");
        try {
            assertThatThrownBy(() -> tx.executeWithoutResult(status -> {
                jdbc.execute("SET LOCAL ROLE ders07_reader");
                statistics.analyze("payments");
            })).hasMessageContaining("permission denied to analyze");
        } finally {
            jdbc.execute("DROP ROLE ders07_reader");
        }
    }

    @Test
    void extendedStatisticsFixCorrelatedColumns() {
        String sql = "SELECT * FROM orders WHERE country = 'C5' AND city = 'C5-7'";
        jdbc.update("INSERT INTO orders (country, city) SELECT 'C' || g % 20, 'C' || g % 20 || '-' || (g / 20 % 10) "
                + "FROM generate_series(1, 40000) g");
        statistics.analyze("orders");

        assertThat(estimates.of(sql)).first().satisfies(n -> assertThat(n.error()).isLessThan(2));
    }

    private double scanError(String table) {
        return estimates.of("SELECT * FROM " + table + " WHERE import_id = ?", NEW_IMPORT).stream()
                .filter(n -> n.relation().equals(table))
                .findFirst().orElseThrow().error();
    }

    private static List<ReconciliationService.Line> lines(int n) {
        return IntStream.rangeClosed(1, n)
                .mapToObj(i -> new ReconciliationService.Line("N" + i, BigDecimal.valueOf(i)))
                .toList();
    }
}
