package dev.yakup.ders12;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class LatestOrdersRepositoryTest extends PostgresTestBase {

    @Autowired LatestOrdersRepository repository;

    @Test
    void herMusteriIcinSonNSiparis_windowFunctionIleAyniSonuc() {
        List<LatestOrder> lateral = repository.latestOrders(List.of(7L, 42L, 500L), 3);

        List<Long> expectedIds = jdbc.queryForList("""
                SELECT id FROM (
                    SELECT customer_id, id, created_at,
                           row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC, id DESC) AS rn
                    FROM orders WHERE customer_id IN (7, 42, 500)
                ) t WHERE rn <= 3
                ORDER BY customer_id, created_at DESC, id DESC""", Long.class);

        assertThat(lateral).hasSize(9);
        assertThat(lateral).extracting(LatestOrder::orderId).containsExactlyElementsOf(expectedIds);
        assertThat(lateral.get(0).createdAt()).isAfter(lateral.get(1).createdAt());
    }

    @Test
    void siparisiOlmayanMusteriSonuctaYok_bosListeSorguAtmaz() {
        assertThat(repository.latestOrders(List.of(995L), 3)).isEmpty();   // CROSS JOIN LATERAL
        assertThat(repository.latestOrders(List.of(), 3)).isEmpty();
        assertThatThrownBy(() -> repository.latestOrders(List.of(1L), 0))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void plan_musteriBasinaLimitliIndexScan_sortVeWindowYok() {
        String plan = plan("""
                SELECT c.customer_id, o.id
                FROM unnest('{7,42,500}'::bigint[]) AS c(customer_id)
                CROSS JOIN LATERAL (
                    SELECT id, created_at FROM orders
                    WHERE customer_id = c.customer_id
                    ORDER BY created_at DESC, id DESC LIMIT 3
                ) o""");
        assertThat(plan)
                .contains("Nested Loop", "Limit", "orders_customer_created_idx")
                .doesNotContain("WindowAgg")
                .doesNotContain("Sort");
    }
}
