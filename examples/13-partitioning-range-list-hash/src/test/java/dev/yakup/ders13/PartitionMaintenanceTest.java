package dev.yakup.ders13;

import org.junit.jupiter.api.Test;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.Statement;
import java.time.YearMonth;
import java.util.List;

import org.springframework.beans.factory.annotation.Autowired;

import static org.assertj.core.api.Assertions.assertThat;

class PartitionMaintenanceTest extends PostgresTestBase {

    @Autowired DataSource dataSource;

    @Test
    void idempotent_ikinciCagriHicbirSeyAcmaz() {
        List<String> again = maintenance.ensureMonthlyPartitions("events", YearMonth.of(2026, 1), 14);
        assertThat(again).isEmpty();
        assertThat(partitionCount()).isEqualTo(15);
    }

    @Test
    void yeniAylariAcar_veIndexlerOtomatikGelir() {
        List<String> created = maintenance.ensureMonthlyPartitions("events", YearMonth.of(2027, 3), 2);
        assertThat(created).containsExactly("events_2027_04", "events_2027_05");

        List<String> indexes = jdbc.queryForList(
                "SELECT indexrelid::regclass::text FROM pg_index WHERE indrelid = 'events_2027_05'::regclass ORDER BY 1",
                String.class);
        assertThat(indexes).hasSize(3); // pkey + (customer_id, created_at) + (event_type, created_at)
    }

    @Test
    void sinirlarUtcAyBasi_altSinirDahil_ustSinirHaric() {
        assertThat(partitionOf("2027-01-31 23:59:59.999999+00")).isEqualTo("events_2027_01");
        assertThat(partitionOf("2027-02-01 00:00:00+00")).isEqualTo("events_2027_02");
        // İstanbul'da 1 Şubat 02:00 = UTC 31 Ocak 23:00 → Ocak partition'ı
        assertThat(partitionOf("2027-02-01 02:00:00+03")).isEqualTo("events_2027_01");
    }

    @Test
    void kapsamAlarmi_bugundenItibarenKacAyVar() {
        // Saat 2026-12-28'e sabit; seed 2027-03'e kadar açtı → Aralık, Ocak, Şubat, Mart
        assertThat(maintenance.monthsCovered("events")).isEqualTo(4);
    }

    @Test
    void parentUzerindeAcikTransactionVarsa_lockTimeoutIleVazgecer_sonraAcar() throws Exception {
        try (Connection other = dataSource.getConnection(); Statement st = other.createStatement()) {
            other.setAutoCommit(false);
            st.executeQuery("SELECT count(*) FROM events").close(); // ACCESS SHARE, transaction açık kalıyor

            long start = System.nanoTime();
            List<String> created = maintenance.ensureMonthlyPartitions("events", YearMonth.of(2027, 6), 0);
            long waitedMs = (System.nanoTime() - start) / 1_000_000;

            assertThat(created).isEmpty();
            assertThat(waitedMs).isBetween(1_500L, 10_000L); // lock_timeout = 2s
            assertThat(exists("events_2027_06")).isFalse();
            other.rollback();
        }
        assertThat(maintenance.ensureMonthlyPartitions("events", YearMonth.of(2027, 6), 0))
                .containsExactly("events_2027_06");
    }

    private int partitionCount() {
        Integer n = jdbc.queryForObject("SELECT count(*) FROM pg_inherits WHERE inhparent = 'events'::regclass", Integer.class);
        return n == null ? 0 : n;
    }

    private boolean exists(String name) {
        return Boolean.TRUE.equals(jdbc.queryForObject("SELECT to_regclass(?) IS NOT NULL", Boolean.class, name));
    }

    private String partitionOf(String ts) {
        return jdbc.queryForObject("""
                WITH ins AS (
                    INSERT INTO events (created_at, customer_id, event_type) VALUES (?::timestamptz, 1, 'sinir')
                    RETURNING tableoid
                ) SELECT tableoid::regclass::text FROM ins""", String.class, ts);
    }
}
