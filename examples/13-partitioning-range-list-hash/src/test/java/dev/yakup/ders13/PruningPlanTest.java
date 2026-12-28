package dev.yakup.ders13;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.transaction.support.TransactionTemplate;

import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.YearMonth;
import java.time.ZoneOffset;

import static org.assertj.core.api.Assertions.assertThat;

/** Repository SQL'lerinin planlarında pruning'i kontrol eder: "doğru sonuç" yetmez, "doğru partition" da lazım. */
class PruningPlanTest extends PostgresTestBase {

    @Autowired TransactionTemplate tx;

    @Test
    void aylikSayim_tekPartitionaIner() {
        YearMonth may = YearMonth.of(2026, 5);
        String plan = plan(EventRepository.COUNT_BY_TYPE_IN_RANGE_SQL,
                "order", MonthlyPartitions.from(may), MonthlyPartitions.to(may));

        assertThat(scannedPartitions(plan)).isEqualTo(1);
        assertThat(plan).contains("events_2026_05").doesNotContain("Append");
    }

    @Test
    void sadeceIdIleArama_butunPartitionlariGezer_keyIleArama_tekPartition() {
        Long id = jdbc.queryForObject("SELECT id FROM events WHERE created_at = '2026-06-10 12:00+00'", Long.class);
        OffsetDateTime createdAt = OffsetDateTime.parse("2026-06-10T12:00:00Z");

        String byIdOnly = plan(EventRepository.FIND_BY_ID_ONLY_SQL, id);
        String byKey = plan(EventRepository.FIND_BY_KEY_SQL, id, createdAt);

        assertThat(scannedPartitions(byIdOnly)).isEqualTo(15);
        assertThat(scannedPartitions(byKey)).isEqualTo(1);
    }

    @Test
    void genericPlan_pruningCalismaAninaKayar_subplansRemoved() {
        String plan = tx.execute(status -> {
            jdbc.execute("SET LOCAL plan_cache_mode = force_generic_plan");
            jdbc.execute("PREPARE ay_say(text, timestamptz, timestamptz) AS " +
                    "SELECT count(*) FROM events WHERE event_type = $1 AND created_at >= $2 AND created_at < $3");
            try {
                return String.join("\n", jdbc.queryForList(
                        "EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) " +
                        "EXECUTE ay_say('order', '2026-05-01 00:00+00', '2026-06-01 00:00+00')", String.class));
            } finally {
                jdbc.execute("DEALLOCATE ay_say");
            }
        });
        assertThat(plan).contains("Subplans Removed: 14");
        assertThat(scannedPartitions(plan)).isEqualTo(1);
    }

    @Test
    void localDateTimeParametre_oturumSaatDilimineGoreFarkliSatirlar_vePlanTimePruningYok() {
        LocalDateTime from = LocalDateTime.of(2026, 5, 1, 0, 0);
        LocalDateTime to = from.plusDays(1);
        String sql = "SELECT min(created_at) FROM events WHERE created_at >= ? AND created_at < ?";

        OffsetDateTime minIstanbul = tx.execute(status -> {
            jdbc.execute("SET LOCAL TimeZone = 'Europe/Istanbul'");
            return jdbc.queryForObject(sql, OffsetDateTime.class, from, to);
        });
        OffsetDateTime minUtc = tx.execute(status -> {
            jdbc.execute("SET LOCAL TimeZone = 'UTC'");
            return jdbc.queryForObject(sql, OffsetDateTime.class, from, to);
        });
        // Aynı Java değeri, farklı oturum → 3 saat kayık sonuç
        assertThat(minUtc.withOffsetSameInstant(ZoneOffset.UTC)).isEqualTo(OffsetDateTime.parse("2026-05-01T00:00:00Z"));
        // İstanbul oturumunda aralık UTC 30 Nisan 21:00'de başlar (seed 864 sn'de bir, ilk satır 21:07:12)
        assertThat(minIstanbul).isAfterOrEqualTo(OffsetDateTime.parse("2026-04-30T21:00:00Z"))
                .isBefore(OffsetDateTime.parse("2026-04-30T21:14:24Z"));

        // timestamp → timestamptz dönüşümü STABLE: planlama anında budanamaz, executor başında budanır
        String plan = tx.execute(status -> {
            jdbc.execute("SET LOCAL TimeZone = 'Europe/Istanbul'");
            return analyzedPlan(sql, from, to);
        });
        assertThat(plan).contains("Subplans Removed").contains("events_2026_04").contains("events_2026_05");

        // OffsetDateTime ile: planlama anında tek partition
        String good = plan(sql, OffsetDateTime.parse("2026-05-01T00:00:00Z"), OffsetDateTime.parse("2026-05-02T00:00:00Z"));
        assertThat(good).doesNotContain("Subplans Removed").contains("events_2026_05").doesNotContain("events_2026_04");
    }

    @Test
    void kolondaFonksiyon_pruningYok() {
        String plan = plan("SELECT count(*) FROM events WHERE created_at::date = DATE '2026-05-15'");
        assertThat(scannedPartitions(plan)).isEqualTo(15);
    }
}
