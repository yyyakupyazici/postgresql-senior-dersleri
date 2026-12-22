package dev.yakup.ders09;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;

import javax.sql.DataSource;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.stream.LongStream;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class AntiPatternTest extends PostgresTestBase {

    static final ZoneId ISTANBUL = ZoneId.of("Europe/Istanbul");
    static final int ORDERS = 40_000;

    @Autowired
    OrderListing listing;
    @Autowired
    OrderSearch search;
    @Autowired
    Plans plans;
    @Autowired
    DataSource dataSource;

    @BeforeEach
    void seed() {
        jdbc.execute("TRUNCATE customers, orders RESTART IDENTITY CASCADE");
        jdbc.update("INSERT INTO customers SELECT g, 'm' || g || '@ornek.com' FROM generate_series(1, 2000) g");
        // Her created_at değeri iki satırda tekrar ediyor: keyset'te tie-breaker şart.
        jdbc.update("""
                INSERT INTO orders (customer_id, status, total, created_at)
                SELECT 1 + (g * 7919::bigint) % 2000,
                       CASE WHEN g % 100 = 0 THEN 'FAILED' WHEN g % 10 = 0 THEN 'NEW' ELSE 'DONE' END,
                       g % 1000, timestamptz '2026-01-01 00:00+03' + (g / 2) * interval '30 seconds'
                FROM generate_series(1, ?) g""", ORDERS);
        jdbc.execute("ANALYZE customers, orders");
    }

    // ---------- 1. Keyset pagination ----------

    @Test
    void keysetVisitsEveryRowExactlyOnceInOrder() {
        List<OrderRow> all = new ArrayList<>();
        String cursor = null;
        do {
            OrderListing.Page page = listing.page(cursor, 49);
            all.addAll(page.rows());
            cursor = page.nextCursor();
        } while (cursor != null);

        assertThat(all).hasSize(ORDERS);
        assertThat(new HashSet<>(all.stream().map(OrderRow::id).toList())).hasSize(ORDERS);
        assertThat(all).isSortedAccordingTo(
                Comparator.comparing(OrderRow::createdAt).thenComparingLong(OrderRow::id).reversed());
    }

    @Test
    void offsetRepeatsRowsWhenNewOrderArrivesKeysetDoesNot() {
        List<OrderRow> offsetPage1 = listing.offsetPage(0, 5);
        OrderListing.Page keysetPage1 = listing.page(null, 5);

        jdbc.update("INSERT INTO orders (customer_id, status, total, created_at) VALUES (1, 'NEW', 1, now() + interval '1 day')");

        List<OrderRow> offsetPage2 = listing.offsetPage(1, 5);
        OrderListing.Page keysetPage2 = listing.page(keysetPage1.nextCursor(), 5);

        assertThat(offsetPage2.get(0).id()).isEqualTo(offsetPage1.get(4).id());       // aynı satır iki sayfada
        assertThat(keysetPage2.rows()).extracting(OrderRow::id)
                .doesNotContainAnyElementsOf(keysetPage1.rows().stream().map(OrderRow::id).toList());
    }

    @Test
    void keysetQueryIsSingleIndexRangeWithoutSort() {
        String plan = plans.explain(OrderListing.KEYSET_SQL,
                Timestamp.from(Instant.parse("2026-01-03T00:00:00Z")), 20_000L, 21);
        assertThat(plan).contains("orders_created_id_idx").contains("Index Cond").doesNotContain("Sort");
    }

    @Test
    void cursorKeepsMicrosecondsAndRejectsGarbage() {
        OrderCursor c = new OrderCursor(Instant.parse("2026-03-01T10:15:30.123456Z"), 42);
        assertThat(OrderCursor.decode(c.encode())).isEqualTo(c);
        assertThatThrownBy(() -> OrderCursor.decode("bozuk!")).isInstanceOf(IllegalArgumentException.class);
    }

    // ---------- 2. Kolonda fonksiyon ----------

    @Test
    void dayRangeMatchesDateCastButUsesIndex() {
        long expected = jdbc.queryForObject(
                "SELECT count(*) FROM orders WHERE (created_at AT TIME ZONE 'Europe/Istanbul')::date = date '2026-01-05'",
                Long.class);
        assertThat(listing.countForDay(LocalDate.of(2026, 1, 5), ISTANBUL)).isEqualTo(expected).isEqualTo(5760);

        DayRange r = DayRange.of(LocalDate.of(2026, 1, 5), ISTANBUL);
        assertThat(plans.explain("SELECT count(*) FROM orders WHERE created_at >= ? AND created_at < ?",
                Timestamp.from(r.from()), Timestamp.from(r.to()))).contains("Index Cond");
        assertThat(plans.explain("SELECT count(*) FROM orders WHERE created_at::date = ?", java.sql.Date.valueOf("2026-01-05")))
                .doesNotContain("Index Cond");
    }

    // ---------- 3. Opsiyonel filtre ----------

    @Test
    void dynamicSqlAndCatchAllReturnSameRows() {
        for (OrderSearch.Filter f : List.of(
                new OrderSearch.Filter(null, null), new OrderSearch.Filter("FAILED", null),
                new OrderSearch.Filter(null, 42L), new OrderSearch.Filter("DONE", 42L))) {
            assertThat(search.search(f, 20)).as(f.toString()).isEqualTo(search.searchCatchAll(f, 20));
        }
    }

    @Test
    void catchAllGenericPlanCannotUseCustomerIndex() {
        String catchAll = plans.genericPlan("text, bigint", """
                SELECT id FROM orders
                WHERE ($1 IS NULL OR status = $1) AND ($2 IS NULL OR customer_id = $2)
                ORDER BY created_at DESC, id DESC LIMIT 20""");
        String dynamic = plans.genericPlan("bigint", """
                SELECT id FROM orders WHERE customer_id = $1
                ORDER BY created_at DESC, id DESC LIMIT 20""");

        assertThat(catchAll).contains("IS NULL").doesNotContain("orders_customer_idx");
        assertThat(dynamic).contains("orders_customer_idx");
    }

    // ---------- 4. N+1 ----------

    @Test
    void batchedLoadUsesOneStatementInsteadOfN() {
        StatementCounter counter = new StatementCounter(dataSource);
        CustomerOrders orders = new CustomerOrders(new JdbcTemplate(counter.dataSource()));
        List<Long> ids = LongStream.rangeClosed(1, 50).boxed().toList();

        var slow = orders.nPlusOne(ids);
        assertThat(counter.count()).isEqualTo(50);

        counter.reset();
        var fast = orders.batched(ids);
        assertThat(counter.count()).isEqualTo(1);

        assertThat(fast).isEqualTo(slow);
        assertThat(fast.get(1L)).hasSize(20);
    }
}
