package dev.yakup.ders12;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

import static org.assertj.core.api.Assertions.assertThat;

class CustomerQueriesTest extends PostgresTestBase {

    @Autowired CustomerQueries queries;

    @Test
    void notInTuzagi_tekNullSonucuBosaltir_notExistsDogruKalir() {
        String notIn = "SELECT count(*) FROM customers WHERE id NOT IN (SELECT customer_id FROM blocked_customers)";
        assertThat(jdbc.queryForObject(notIn, Long.class)).isEqualTo(998L);

        jdbc.update("INSERT INTO blocked_customers VALUES (NULL, 'id girilmemis')");
        assertThat(jdbc.queryForObject(notIn, Long.class)).isZero();

        List<Long> inactive = queries.inactiveSince(Instant.parse("2026-01-01T00:00:00Z"));
        assertThat(inactive).containsExactly(991L, 992L, 993L, 994L, 995L, 996L, 997L, 998L, 999L, 1000L);
    }

    @Test
    void notExists_antiJoinOlarakPlanlanir_notIn_degil() {
        assertThat(plan("SELECT id FROM customers c WHERE NOT EXISTS " +
                        "(SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id)"))
                .contains("Anti Join");
        assertThat(plan("SELECT id FROM customers WHERE id NOT IN (SELECT customer_id FROM blocked_customers)"))
                .doesNotContain("Anti Join")
                .contains("SubPlan");
    }

    @Test
    void bolgeBasinaTopN_rankIleBagliSatirlar_runCondition() {
        Instant since = Instant.parse("2026-11-24T12:00:00Z");
        List<RegionRanking> top = queries.topCustomersPerRegion(since, 3);

        Map<String, List<RegionRanking>> byRegion = top.stream().collect(Collectors.groupingBy(RegionRanking::region));
        assertThat(byRegion).hasSize(7);
        byRegion.values().forEach(rows -> {
            assertThat(rows).allMatch(r -> r.rank() <= 3);
            assertThat(rows.get(0).revenue()).isGreaterThanOrEqualTo(rows.get(rows.size() - 1).revenue());
        });

        assertThat(plan(CustomerQueries.TOP_PER_REGION_SQL, OffsetDateTime.ofInstant(since, ZoneOffset.UTC), 3))
                .contains("WindowAgg", "Run Condition");
    }
}
