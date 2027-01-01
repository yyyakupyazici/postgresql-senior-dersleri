package dev.yakup.ders17;

import org.junit.jupiter.api.Test;

import java.time.Duration;
import java.time.Instant;
import java.time.temporal.ChronoUnit;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class ChunkedPurgerTest extends PostgresTestBase {

    @Test
    void eskiSatirlariParcaParcaSilerYenileriKorur() throws Exception {
        seedSessions(12_345, "now() - interval '40 days'");
        seedSessions(1_000, "now() - interval '1 day'");

        ChunkedPurger purger = new ChunkedPurger(DS, 1_000, Duration.ZERO);
        ChunkedPurger.Result r = purger.purgeSessionsOlderThan(Instant.now().minus(30, ChronoUnit.DAYS));

        assertThat(r.deleted()).isEqualTo(12_345);
        assertThat(r.transactions()).isEqualTo(13);            // 12 tam parça + 1 kısmi
        assertThat(queryLong("SELECT count(*) FROM sessions")).isEqualTo(1_000);
    }

    @Test
    void silinenSatirlarVacuumIleHemenGeriKazanilir() throws Exception {
        seedSessions(5_000, "now() - interval '40 days'");
        exec("UPDATE sessions SET created_at = now() - interval '50 days' WHERE id <= 2000");
        exec("VACUUM sessions");

        ChunkedPurger purger = new ChunkedPurger(DS, 1_000, Duration.ZERO);
        ChunkedPurger.Result r = purger.purgeSessionsOlderThan(Instant.now().minus(45, ChronoUnit.DAYS));
        assertThat(r.deleted()).isEqualTo(2_000);
        assertThat(r.transactions()).isEqualTo(3);             // 1000 + 1000 + 0 (son boş parça döngüyü bitirir)

        // Purger'ın açık transaction'ı kalmadı: VACUUM silinenleri hemen temizleyebilir
        exec("VACUUM sessions");
        assertThat(queryLong("SELECT dead_tuple_count FROM public.pgstattuple('sessions')")).isZero();
        assertThat(queryLong("SELECT count(*) FROM sessions")).isEqualTo(3_000);
    }

    @Test
    void gecersizBatchSizeReddedilir() {
        assertThatThrownBy(() -> new ChunkedPurger(DS, 0, Duration.ZERO))
                .isInstanceOf(IllegalArgumentException.class);
    }
}
