package dev.yakup.ders05;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.time.OffsetDateTime;

import static org.assertj.core.api.Assertions.assertThat;

class EventStatsTest extends PostgresTestBase {

    private static final OffsetDateTime FROM = OffsetDateTime.parse("2026-01-15T10:00:00+03:00");

    @Autowired
    EventStats stats;

    @Test
    void oneHourWindowReadsOnlyAFewRanges() {
        assertThat(stats.average(FROM, FROM.plusHours(1))).isNotNull();

        PlanInspector.Plan plan = plans.analyze(EventStats.AVG_SQL, FROM, FROM.plusHours(1));
        assertThat(plan.uses("Bitmap Index Scan", "event_ts_brin")).as(plan.types().toString()).isTrue();
        assertThat(plan.totalBuffers()).isLessThan(100);

        Long brin = jdbc.queryForObject("SELECT pg_relation_size('event_ts_brin')", Long.class);
        assertThat(brin).isLessThan(100_000L);
    }
}
