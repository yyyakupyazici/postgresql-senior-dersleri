package dev.yakup.ders08;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.transaction.support.TransactionTemplate;

import java.math.BigDecimal;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class JoinAndWorkMemTest extends PostgresTestBase {

    private static final String ORDERS_OF_CUSTOMER =
            "SELECT o.id, p.amount FROM orders o JOIN payments p ON p.order_id = o.id WHERE o.customer_id = ?";

    @Autowired
    OrderReports reports;
    @Autowired
    WorkMem workMem;
    @Autowired
    PlanShape plans;
    @Autowired
    ForeignKeyIndexes foreignKeys;
    @Autowired
    TransactionTemplate tx;

    @BeforeEach
    void seed() {
        jdbc.execute("TRUNCATE customers, orders, payments");
        jdbc.update("INSERT INTO customers SELECT g, 'Musteri ' || g FROM generate_series(1, 20000) g");
        jdbc.update("INSERT INTO orders SELECT g, 1 + (g * 7919::bigint) % 20000, 10 FROM generate_series(1, 200000) g");
        jdbc.update("INSERT INTO payments (order_id, amount) SELECT id, total FROM orders WHERE id % 20 <> 0");
        jdbc.execute("ANALYZE customers, orders, payments");
    }

    @Test
    void fewRowsUseIndexedNestedLoop() {
        assertThat(plans.of(4, ORDERS_OF_CUSTOMER, 42L).nodes()).contains("Nested Loop").doesNotContain("Seq Scan");
    }

    @Test
    void lowWorkMemSpillsAndHighWorkMemDoesNot() {
        assertThat(plans.of(1, OrderReports.REVENUE_SQL).spilled()).isTrue();
        assertThat(plans.of(64, OrderReports.REVENUE_SQL).spilled()).isFalse();
    }

    @Test
    void unpaidOrdersUseAntiJoin() {
        assertThat(reports.unpaidOrderIds()).hasSize(10_000).startsWith(20L, 40L);
        assertThat(plans.of(4, OrderReports.UNPAID_SQL).nodes()).anyMatch(n -> n.endsWith(" Anti"));
    }

    @Test
    void workMemReturnsToDefaultAfterTransaction() {
        String before = jdbc.queryForObject("SHOW work_mem", String.class);

        assertThat(reports.revenueByCustomer()).hasSize(20_000)
                .first().satisfies(r -> assertThat(r.revenue()).isEqualByComparingTo(BigDecimal.valueOf(100)));

        assertThat(jdbc.queryForObject("SHOW work_mem", String.class)).isEqualTo(before);
        tx.executeWithoutResult(s -> {
            workMem.raiseForCurrentTransaction(64);
            assertThat(jdbc.queryForObject("SHOW work_mem", String.class)).isEqualTo("64MB");
        });
    }

    @Test
    void workMemOutsideTransactionIsRejected() {
        assertThatThrownBy(() -> workMem.raiseForCurrentTransaction(64)).isInstanceOf(IllegalStateException.class);
    }

    @Test
    void everyForeignKeyHasAnIndex() {
        assertThat(foreignKeys.missing()).isEmpty();
    }
}
