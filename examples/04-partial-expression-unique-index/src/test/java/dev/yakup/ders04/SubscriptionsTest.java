package dev.yakup.ders04;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.dao.DuplicateKeyException;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SubscriptionsTest extends PostgresTestBase {

    @Autowired
    Subscriptions subscriptions;

    @BeforeEach
    void clean() {
        jdbc.execute("TRUNCATE subscription");
    }

    @Test
    void concurrentActivationsLeaveExactlyOneActiveRow() throws Exception {
        List<Future<Boolean>> results = new ArrayList<>();
        try (ExecutorService pool = Executors.newFixedThreadPool(16)) {
            for (int i = 0; i < 100; i++) {
                String plan = "PLAN-" + i;
                results.add(pool.submit(() -> subscriptions.activate(1, plan)));
            }
        }
        int inserted = 0;
        for (Future<Boolean> result : results) {
            inserted += result.get() ? 1 : 0;
        }
        assertThat(inserted).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT count(*) FROM subscription WHERE status = 'ACTIVE'", Long.class))
                .isEqualTo(1);
    }

    @Test
    void plainInsertFailsButCancelledRowsDoNotCount() {
        String insert = "INSERT INTO subscription (customer_id, plan, status) VALUES (?, 'PRO', ?)";
        jdbc.update(insert, 2, "CANCELLED");
        jdbc.update(insert, 2, "CANCELLED");
        jdbc.update(insert, 2, "ACTIVE");
        assertThatThrownBy(() -> jdbc.update(insert, 2, "ACTIVE"))
                .isInstanceOf(DuplicateKeyException.class)
                .hasMessageContaining("subscription_one_active");
    }
}
