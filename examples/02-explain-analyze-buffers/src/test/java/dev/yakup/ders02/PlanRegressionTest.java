package dev.yakup.ders02;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * "Plan regresyon testi": kritik sorgunun planı bozulursa (index silindi, sorgu değişti,
 * istatistik bayatladı) build kırmızıya döner. Süreye değil, buffer ve node tipine bakar:
 * süre makineden makineye değişir, buffer sayısı değişmez.
 */
class PlanRegressionTest extends PostgresTestBase {

    @Autowired
    PlanInspector inspector;

    @Autowired
    OrderQueries orderQueries;

    @Test
    void recentOrdersOfCustomerUsesIndexAndTouchesFewPages() {
        PlanReport plan = inspector.analyze(OrderQueries.RECENT_ORDERS_SQL, 42L, 20);

        System.out.println(plan.rawJson());
        assertThat(plan.hasSeqScanOn("orders")).as("orders üzerinde Seq Scan olmamalı").isFalse();
        assertThat(plan.nodes()).anyMatch(n -> "orders_customer_id_idx".equals(n.indexName()));
        assertThat(plan.totalSharedBlocks()).as("okunan sayfa (hit+read)").isLessThan(100);
        assertThat(plan.totalTempWrittenBlocks()).isZero();

        assertThat(orderQueries.recentOrders(42L, 20)).isNotEmpty();
    }

    @Test
    void staleStatisticsShowUpAsHugeEstimateError() {
        jdbc.execute("ALTER TABLE orders SET (autovacuum_enabled = false)");
        try {
            // İstatistikte olmayan yeni bir değer: 10.000 satır
            jdbc.update("UPDATE orders SET status = 'REFUNDED' WHERE id % 20 = 3");

            PlanReport stale = inspector.analyze(OrderQueries.REVENUE_BY_COUNTRY_SQL, "REFUNDED");
            PlanNode worst = stale.worstEstimate();
            System.out.printf("ANALYZE öncesi en kötü tahmin: %s plan=%.0f gerçek=%.0f (x%.0f)%n",
                    worst.nodeType(), worst.planRows(), worst.actualRows(), worst.estimateErrorFactor());
            assertThat(worst.estimateErrorFactor()).isGreaterThan(100);

            jdbc.execute("ANALYZE orders");

            PlanReport fresh = inspector.analyze(OrderQueries.REVENUE_BY_COUNTRY_SQL, "REFUNDED");
            System.out.printf("ANALYZE sonrası en kötü tahmin: x%.1f, shared blocks %d -> %d%n",
                    fresh.worstEstimate().estimateErrorFactor(),
                    stale.totalSharedBlocks(), fresh.totalSharedBlocks());
            assertThat(fresh.worstEstimate().estimateErrorFactor()).isLessThan(10);
        } finally {
            jdbc.update("""
                    UPDATE orders SET status = CASE WHEN id % 1000 = 0 THEN 'FAILED'
                                                    WHEN id % 50 = 1  THEN 'PENDING'
                                                    WHEN id % 12 = 0  THEN 'SHIPPED'
                                                    ELSE 'DELIVERED' END
                    WHERE status = 'REFUNDED'
                    """);
            jdbc.execute("ALTER TABLE orders RESET (autovacuum_enabled)");
            jdbc.execute("ANALYZE orders");
        }
    }

    @Test
    void explainAnalyzeOnDmlIsRolledBack() {
        PlanReport plan = inspector.analyze("UPDATE orders SET note = 'explain-ile-yazildi' WHERE id = ?", 7L);

        assertThat(plan.root().nodeType()).isEqualTo("ModifyTable");
        String note = jdbc.queryForObject("SELECT note FROM orders WHERE id = 7", String.class);
        assertThat(note).as("EXPLAIN ANALYZE'ın yaptığı UPDATE geri alınmış olmalı").isNull();
    }
}
