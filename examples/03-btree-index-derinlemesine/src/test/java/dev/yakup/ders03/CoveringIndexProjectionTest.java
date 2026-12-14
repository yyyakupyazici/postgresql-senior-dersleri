package dev.yakup.ders03;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Hibernate'ın ürettiği SQL'i yakalayıp planını test ediyoruz:
 * entity dönen metot covering index'ten faydalanamaz, DTO projection index-only scan yapar.
 */
class CoveringIndexProjectionTest extends PostgresTestBase {

    @Autowired
    OrderRepository repository;

    @Test
    void dtoProjectionIsAnIndexOnlyScan() {
        SqlCapture.clear();
        assertThat(repository.findSummariesByCustomerId(4711)).isNotEmpty();
        String sql = SqlCapture.last();
        assertThat(sql).doesNotContain("note");

        PlanInspector.Plan plan = plans.analyze(sql, 4711);
        assertThat(plan.uses("Index Only Scan", "orders_customer_cov")).as(plan.types().toString()).isTrue();
        assertThat(plan.heapFetches()).isZero();
    }

    @Test
    void entityQueryHasToVisitTheHeap() {
        SqlCapture.clear();
        assertThat(repository.findByCustomerId(4711)).isNotEmpty();
        String sql = SqlCapture.last();
        assertThat(sql).contains("note");

        PlanInspector.Plan plan = plans.analyze(sql, 4711);
        assertThat(plan.has("Index Only Scan")).isFalse();
    }

    @Test
    void indexOnlyScanDependsOnTheVisibilityMap() {
        String sql = "SELECT sum(amount) FROM orders WHERE customer_id BETWEEN 1000 AND 2999";

        // Tablonun ~%2.7'sine dağınık update: neredeyse her sayfanın all-visible biti düşer
        jdbc.update("UPDATE orders SET status = 'SHIPPED' WHERE id % 37 = 0");
        PlanInspector.Plan dirty = plans.analyze(sql);

        jdbc.execute("VACUUM orders");
        PlanInspector.Plan clean = plans.analyze(sql);

        assertThat(dirty.uses("Index Only Scan", "orders_customer_cov")).isTrue();
        assertThat(dirty.heapFetches()).isGreaterThan(1000);
        assertThat(clean.heapFetches()).isZero();
        assertThat(clean.totalBuffers()).isLessThan(dirty.totalBuffers() / 10);
    }
}
