package dev.yakup.ders14;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Duration;
import java.time.YearMonth;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class DetachTest extends PostgresTestBase {

    private static final String DECEMBER_QUERY =
            "SELECT count(*) FROM events WHERE created_at >= '2026-12-01' AND created_at < '2026-12-02'";

    @Test
    void plainDetachQueuesEveryNewQueryBehindIt() throws Exception {
        Connection reader = openLongReader();
        CompletableFuture<Void> detach = CompletableFuture.runAsync(() -> {
            try (Connection c = DS.getConnection(); Statement st = c.createStatement()) {
                st.execute("ALTER TABLE events DETACH PARTITION events_2026_01");   // ACCESS EXCLUSIVE ister
            } catch (SQLException e) {
                throw new RuntimeException(e);
            }
        });
        Thread.sleep(300);

        try (Connection c = newConnection(); Statement st = c.createStatement()) {
            st.execute("SET statement_timeout = '1s'");
            // Ocak'la hiç ilgisi olmayan, normalde 1 ms'lik sorgu: DETACH'in arkasında kuyrukta kalır
            assertThatThrownBy(() -> st.executeQuery(DECEMBER_QUERY))
                    .satisfies(e -> assertThat(((SQLException) e).getSQLState()).isEqualTo("57014"));  // query_canceled
        }
        reader.commit();
        detach.get(10, TimeUnit.SECONDS);
    }

    @Test
    void detachConcurrentlyDoesNotBlockNewQueries() throws Exception {
        Connection reader = openLongReader();
        CompletableFuture<PartitionOps.DetachResult> detach = CompletableFuture.supplyAsync(() -> {
            try {
                return ops.detachConcurrently("events", "events_2026_01", Duration.ofSeconds(20));
            } catch (SQLException e) {
                throw new RuntimeException(e);
            }
        });
        Thread.sleep(300);

        try (Connection c = newConnection(); Statement st = c.createStatement()) {
            st.execute("SET statement_timeout = '1s'");
            long start = System.nanoTime();
            st.executeQuery(DECEMBER_QUERY).close();                          // beklemeden çalışır
            assertThat(Duration.ofNanos(System.nanoTime() - start)).isLessThan(Duration.ofMillis(500));
        }
        assertThat(detach).isNotDone();                                       // eski snapshot'ı (reader) bekliyor

        reader.commit();
        assertThat(detach.get(10, TimeUnit.SECONDS)).isEqualTo(PartitionOps.DetachResult.DETACHED);
        assertThat(partitionNames()).doesNotContain("events_2026_01");
        // Ayrılan tabloda veri ve partition sınırını koruyan CHECK duruyor: yeniden ATTACH taramasız olur
        assertThat(queryLong("SELECT count(*) FROM events_2026_01")).isEqualTo(3100);
        assertThat(queryLong("""
                SELECT count(*) FROM pg_constraint WHERE conrelid = 'events_2026_01'::regclass AND contype = 'c'"""))
                .isEqualTo(1);
    }

    @Test
    void interruptedDetachLeavesPendingStateUntilFinalize() throws Exception {
        Connection reader = openLongReader();

        assertThat(ops.detachConcurrently("events", "events_2026_01", Duration.ofSeconds(1)))
                .isEqualTo(PartitionOps.DetachResult.PENDING);

        assertThat(ops.partitions("events")).anySatisfy(p -> {
            assertThat(p.name()).isEqualTo("events_2026_01");
            assertThat(p.detachPending()).isTrue();
        });
        // Yeni sorgular pending partition'ı görmez, insert'ler hata alır
        assertThat(queryLong("SELECT count(*) FROM events WHERE created_at < '2026-02-01 00:00+00'")).isZero();
        assertThatThrownBy(() -> exec(
                "INSERT INTO events (created_at, customer_id, event_type, payload) VALUES ('2026-01-05 00:00+00', 1, 'x', 'y')"))
                .satisfies(e -> assertThat(((SQLException) e).getSQLState()).isEqualTo("23514"));
        // Aynı parent'ta başka bir DETACH yapılamaz
        assertThatThrownBy(() -> exec("ALTER TABLE events DETACH PARTITION events_2026_02 CONCURRENTLY"))
                .hasMessageContaining("already pending detach");

        reader.commit();
        assertThat(ops.finalizePendingDetaches("events", Duration.ofSeconds(10))).containsExactly("events_2026_01");
        assertThat(partitionNames()).doesNotContain("events_2026_01").hasSize(11);
    }

    @Test
    void detachConcurrentlyRefusesToRunInsideTransaction() throws Exception {
        try (Connection c = newConnection()) {
            c.setAutoCommit(false);                                           // @Transactional'ın yaptığı
            try (Statement st = c.createStatement()) {
                assertThatThrownBy(() -> st.execute("ALTER TABLE events DETACH PARTITION events_2026_01 CONCURRENTLY"))
                        .satisfies(e -> assertThat(((SQLException) e).getSQLState()).isEqualTo("25001"));  // active_sql_transaction
            }
            c.rollback();
        }
    }

    @Test
    void retentionDropsOnlyOlderMonths() throws Exception {
        assertThat(ops.dropMonthsBefore("events", YearMonth.of(2026, 4), Duration.ofSeconds(10)))
                .containsExactly("events_2026_01", "events_2026_02", "events_2026_03");
        assertThat(partitionNames()).hasSize(9);
        assertThat(partitionNames().get(0)).isEqualTo("events_2026_04");
        assertThat(queryLong("SELECT count(*) FROM pg_class WHERE relname = 'events_2026_01'")).isZero();
        assertThat(queryLong("SELECT (min(created_at) >= '2026-04-01 00:00+00')::int FROM events")).isEqualTo(1);
    }
}
