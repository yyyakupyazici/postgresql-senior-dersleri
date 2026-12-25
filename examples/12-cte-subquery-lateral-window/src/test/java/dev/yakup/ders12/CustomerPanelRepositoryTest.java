package dev.yakup.ders12;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.time.OffsetDateTime;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class CustomerPanelRepositoryTest extends PostgresTestBase {

    /** Dersteki alıştırmanın "yavaş" sürümü: referans sonuç için. */
    private static final String SLOW_SQL = """
            WITH recent AS (
                SELECT * FROM orders WHERE created_at > ?
            )
            SELECT c.id,
                   (SELECT count(*) FROM recent r WHERE r.customer_id = c.id) AS cnt,
                   (SELECT r.amount FROM recent r WHERE r.customer_id = c.id
                    ORDER BY r.created_at DESC, r.id DESC LIMIT 1)          AS last_amount
            FROM customers c
            WHERE c.segment = 'kurumsal' AND c.region = ?
              AND c.id NOT IN (SELECT customer_id FROM blocked_customers)
            ORDER BY cnt DESC, c.id
            LIMIT 20""";

    @Autowired CustomerPanelRepository repository;

    @Test
    void lateralSurum_yavasSurumleAyniSonucuVerir() {
        OffsetDateTime since = OffsetDateTime.parse("2026-11-24T12:00:00Z");   // NOW - 30 gün
        for (String region : List.of("marmara", "ege", "dogu")) {
            List<CustomerPanelRow> fast = repository.panel("kurumsal", region, since.toInstant(), 20);
            List<Map<String, Object>> slow = jdbc.queryForList(SLOW_SQL, since, region);

            assertThat(fast).extracting(CustomerPanelRow::customerId)
                    .containsExactlyElementsOf(slow.stream().map(r -> ((Number) r.get("id")).longValue()).toList());
            assertThat(fast).extracting(CustomerPanelRow::orderCount90d)
                    .containsExactlyElementsOf(slow.stream().map(r -> ((Number) r.get("cnt")).longValue()).toList());
        }
    }

    @Test
    void karaListedekiMusteriGelmez_blockedTablosundaNullOlsaBile() {
        jdbc.update("INSERT INTO blocked_customers VALUES (NULL, 'id girilmemis')");
        OffsetDateTime since = OffsetDateTime.parse("2026-11-24T12:00:00Z");

        // 10 kara listede ve kurumsal (10 % 7 = 3 -> 'ic-anadolu')
        List<CustomerPanelRow> rows = repository.panel("kurumsal", "ic-anadolu", since.toInstant(), 50);
        assertThat(rows).isNotEmpty();
        assertThat(rows).extracting(CustomerPanelRow::customerId).doesNotContain(10L);

        // Aynı durumda NOT IN'li yavaş sürüm hiç satır döndürmez: NULL tuzağı
        assertThat(jdbc.queryForList(SLOW_SQL, since, "ic-anadolu")).isEmpty();
    }

    @Test
    void siparisiOlmayanMusteriCount0IleGelir() {
        // 1000 kurumsal, siparişi yok (991..1000), 1000 % 7 = 6 -> 'guneydogu'
        List<CustomerPanelRow> rows = repository.panel("kurumsal", "guneydogu",
                OffsetDateTime.parse("2026-11-24T12:00:00Z").toInstant(), 500);
        CustomerPanelRow noOrders = rows.stream().filter(r -> r.customerId() == 1000L).findFirst().orElseThrow();
        assertThat(noOrders.orderCount90d()).isZero();
        assertThat(noOrders.lastAmount()).isNull();
    }
}
