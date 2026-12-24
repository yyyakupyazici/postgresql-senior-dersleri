package dev.yakup.ders11;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.Optional;

/** "Bu veri ne kadar eski?" sorusunun cevabı: health check, metrik ya da ekrandaki "son güncelleme" etiketi. */
@Component
public class MatviewFreshness {

    private final JdbcTemplate jdbc;

    public MatviewFreshness(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public Optional<Instant> lastRefresh(String matview) {
        Timestamp ts = jdbc.queryForObject(
                "SELECT max(finished_at) FROM matview_refresh_log WHERE matview = ?", Timestamp.class, matview);
        return Optional.ofNullable(ts).map(Timestamp::toInstant);
    }

    /** Hiç tazelenmediyse ya da maxAge'den eskiyse true: alarm eşiği tipik olarak 2 × refresh periyodu. */
    public boolean isStale(String matview, Duration maxAge) {
        return lastRefresh(matview)
                .map(last -> last.isBefore(Instant.now().minus(maxAge)))
                .orElse(true);
    }
}
