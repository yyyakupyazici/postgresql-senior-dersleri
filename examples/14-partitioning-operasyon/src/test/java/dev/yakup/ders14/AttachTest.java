package dev.yakup.ders14;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.YearMonth;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class AttachTest extends PostgresTestBase {

    @Test
    void attachSucceedsWhileLongReaderHoldsParent() throws Exception {
        Connection reader = openLongReader();                         // rapor sorgusu açık transaction'da

        assertThat(ops.createMonthViaAttach("events", YearMonth.of(2027, 1))).isTrue();   // beklemeden

        assertThat(partitionNames()).contains("events_2027_01");
        // LIKE + ATTACH: parent'ın 3 index'i yeni partition'da otomatik kuruldu ve bağlandı
        assertThat(queryLong("""
                SELECT count(*) FROM pg_index i JOIN pg_inherits h ON h.inhrelid = i.indexrelid
                WHERE i.indrelid = 'events_2027_01'::regclass""")).isEqualTo(3);
        reader.commit();
    }

    @Test
    void createTablePartitionOfTimesOutWhileLongReaderHoldsParent() throws Exception {
        Connection reader = openLongReader();
        try (Connection c = newConnection(); Statement st = c.createStatement()) {
            st.execute("SET lock_timeout = '500ms'");
            assertThatThrownBy(() -> st.execute("""
                    CREATE TABLE events_2027_02 PARTITION OF events
                    FOR VALUES FROM ('2027-02-01 00:00+00') TO ('2027-03-01 00:00+00')"""))
                    .isInstanceOf(SQLException.class)
                    .satisfies(e -> assertThat(((SQLException) e).getSQLState()).isEqualTo("55P03"));  // lock_not_available
        }
        reader.commit();
    }

    @Test
    void attachIsIdempotentAndRoutesRows() throws Exception {
        assertThat(ops.createMonthViaAttach("events", YearMonth.of(2027, 1))).isTrue();
        assertThat(ops.createMonthViaAttach("events", YearMonth.of(2027, 1))).isFalse();

        exec("INSERT INTO events (created_at, customer_id, event_type, payload) VALUES ('2027-01-31 23:59:59+00', 1, 'x', 'y')");
        assertThat(queryStrings("SELECT tableoid::regclass::text FROM events WHERE created_at >= '2027-01-01 00:00+00'"))
                .containsExactly("events_2027_01");
    }

    @Test
    void monthsCoveredCountsContiguousMonthsFromNow() throws Exception {
        ops.createMonthViaAttach("events", YearMonth.of(2027, 1));
        ops.createMonthViaAttach("events", YearMonth.of(2027, 3));    // 2027-02 boşluk
        assertThat(ops.monthsCovered("events", YearMonth.of(2026, 12))).isEqualTo(2);  // 2026-12, 2027-01
    }
}
