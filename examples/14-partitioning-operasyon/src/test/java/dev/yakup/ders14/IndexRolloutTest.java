package dev.yakup.ders14;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.Statement;
import java.time.YearMonth;
import java.util.ArrayList;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class IndexRolloutTest extends PostgresTestBase {

    @Test
    void plainCreateIndexTakesShareLockOnEveryPartition() throws Exception {
        try (Connection c = newConnection()) {
            c.setAutoCommit(false);
            try (Statement st = c.createStatement()) {
                st.execute("CREATE INDEX events_tmp_idx ON events (event_type, created_at)");
                ResultSet rs = st.executeQuery("""
                        SELECT count(*) FROM pg_locks l JOIN pg_class t ON t.oid = l.relation
                        WHERE l.pid = pg_backend_pid() AND l.mode = 'ShareLock' AND t.relkind IN ('r','p')""");
                rs.next();
                assertThat(rs.getLong(1)).isEqualTo(13);          // parent + 12 partition: hepsinde yazma durur
            }
            c.rollback();
        }
    }

    @Test
    void rolloutBuildsValidPartitionedIndexAndIsIdempotent() throws Exception {
        PartitionOps.RolloutResult first = ops.rolloutIndex("events", "type_created", "event_type, created_at", false);
        assertThat(first.parentValid()).isTrue();
        assertThat(first.attached()).isEqualTo(12);
        assertThat(first.failed()).isEmpty();

        long indexes = queryLong("SELECT count(*) FROM pg_class WHERE relname LIKE '%type_created_idx'");
        PartitionOps.RolloutResult second = ops.rolloutIndex("events", "type_created", "event_type, created_at", false);
        assertThat(second.attached()).isEqualTo(12);
        assertThat(queryLong("SELECT count(*) FROM pg_class WHERE relname LIKE '%type_created_idx'")).isEqualTo(indexes);

        exec("VACUUM ANALYZE events");                                   // visibility map: index-only scan mümkün
        assertThat(plan("SELECT created_at FROM events WHERE event_type = 'order' AND created_at >= '2026-03-01 00:00+00'"
                + " AND created_at < '2026-03-02 00:00+00'"))
                .contains("events_2026_03_type_created_idx");
    }

    @Test
    void failedPartitionLeavesParentInvalidUntilRerun() throws Exception {
        // Mayıs'ta (customer_id, created_at) tekrar eden bir satır: o partition'da UNIQUE CONCURRENTLY patlar
        exec("""
                INSERT INTO events (created_at, customer_id, event_type, payload)
                SELECT created_at, customer_id, 'dup', 'dup' FROM events
                WHERE created_at >= '2026-05-10 00:00+00' ORDER BY created_at LIMIT 1""");

        PartitionOps.RolloutResult broken = ops.rolloutIndex("events", "cust_created_uq", "customer_id, created_at", true);
        assertThat(broken.parentValid()).isFalse();
        assertThat(broken.attached()).isEqualTo(11);
        assertThat(broken.failed()).hasSize(1);
        assertThat(broken.failed().get(0)).startsWith("events_2026_05");
        assertThat(ops.invalidIndexCount()).isEqualTo(1);                 // sadece parent; partition'daki çöp temizlendi

        exec("DELETE FROM events WHERE event_type = 'dup'");
        PartitionOps.RolloutResult fixed = ops.rolloutIndex("events", "cust_created_uq", "customer_id, created_at", true);
        assertThat(fixed.parentValid()).isTrue();
        assertThat(fixed.attached()).isEqualTo(12);
        assertThat(ops.invalidIndexCount()).isZero();
    }

    @Test
    void partitionCreatedAfterRolloutGetsTheIndexAutomatically() throws Exception {
        ops.rolloutIndex("events", "type_created", "event_type, created_at", false);
        ops.createMonthViaAttach("events", YearMonth.of(2027, 1));
        assertThat(queryLong("""
                SELECT count(*) FROM pg_inherits WHERE inhparent = 'events_type_created_idx'::regclass""")).isEqualTo(13);
    }

    private String plan(String sql) throws Exception {
        try (Connection c = newConnection(); Statement st = c.createStatement()) {
            List<String> lines = new ArrayList<>();
            try (ResultSet rs = st.executeQuery("EXPLAIN (COSTS OFF) " + sql)) {
                while (rs.next()) {
                    lines.add(rs.getString(1));
                }
            }
            return String.join("\n", lines);
        }
    }
}
