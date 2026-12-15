package dev.yakup.ders04;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.transaction.support.TransactionTemplate;

import static org.assertj.core.api.Assertions.assertThat;

class PendingOrdersPlanTest extends PostgresTestBase {

    @Autowired
    PendingOrders pendingOrders;

    @Autowired
    TransactionTemplate tx;

    @Test
    void queueQueryUsesTheSmallPartialIndex() {
        assertThat(pendingOrders.next(20)).hasSize(20).isSorted();

        PlanInspector.Plan plan = plans.analyze(PendingOrders.NEXT_SQL, 20);
        assertThat(plan.has("Seq Scan")).as(plan.types().toString()).isFalse();
        assertThat(plan.has("Sort")).isFalse();
        assertThat(plan.totalBuffers()).isLessThan(40);
    }

    /** Aynı bağlantıda PREPARE + force_generic_plan: parametreli status partial index'i kaybeder. */
    @Test
    void genericPlanOnlyKeepsThePartialIndexWhenStatusIsALiteral() {
        assertThat(genericPlan("(int) AS SELECT id FROM orders WHERE status = 'PENDING' "
                + "ORDER BY created_at, id LIMIT $1", "(20)")).contains("orders_pending_created");
        assertThat(genericPlan("(text, int) AS SELECT id FROM orders WHERE status = $1 "
                + "ORDER BY created_at, id LIMIT $2", "('PENDING', 20)")).doesNotContain("orders_pending_created");
    }

    private String genericPlan(String prepareBody, String args) {
        return tx.execute(status -> {
            jdbc.execute("SET LOCAL plan_cache_mode = force_generic_plan");
            jdbc.execute("PREPARE ders04_q " + prepareBody);
            try {
                return String.join("\n", jdbc.queryForList("EXPLAIN EXECUTE ders04_q" + args, String.class));
            } finally {
                jdbc.execute("DEALLOCATE ders04_q");
            }
        });
    }
}
