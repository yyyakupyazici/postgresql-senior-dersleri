package dev.yakup.ders05;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.time.OffsetDateTime;

@Repository
public class EventStats {

    /** Kolona fonksiyon uygulanmıyor (date_trunc(ts) yok): BRIN ham kolon aralığını eler. */
    public static final String AVG_SQL = "SELECT avg(val) FROM event WHERE ts >= ? AND ts < ?";

    private final JdbcTemplate jdbc;

    public EventStats(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** @return aralıkta kayıt yoksa null */
    public Double average(OffsetDateTime from, OffsetDateTime to) {
        return jdbc.queryForObject(AVG_SQL, Double.class, from, to);
    }
}
