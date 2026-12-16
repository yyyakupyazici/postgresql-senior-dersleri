package dev.yakup.ders05;

import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.sql.SQLException;
import java.time.OffsetDateTime;

/**
 * Çakışma kuralını EXCLUDE constraint korur; burada yalnızca hata iş diline çevrilir.
 * book() açık bir transaction içinden çağrılmamalı: hatadan sonra o transaction devam edemez, tekrar deneme de çalışmaz.
 */
@Repository
public class Bookings {

    private static final String EXCLUSION_VIOLATION = "23P01";
    private static final String DEADLOCK_DETECTED = "40P01";
    private static final int MAX_ATTEMPTS = 3;

    public static class RoomNotAvailableException extends RuntimeException {
        public RoomNotAvailableException(int roomId, Throwable cause) {
            super("Oda bu aralıkta dolu: " + roomId, cause);
        }
    }

    private final JdbcTemplate jdbc;

    public Bookings(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public long book(int roomId, OffsetDateTime from, OffsetDateTime to) {
        for (int attempt = 1; ; attempt++) {
            try {
                return jdbc.queryForObject("""
                        INSERT INTO booking (room_id, during)
                        VALUES (?, tstzrange(?, ?, '[)'))
                        RETURNING id""", Long.class, roomId, from, to);
            } catch (DataAccessException e) {
                String state = sqlState(e);
                if (EXCLUSION_VIOLATION.equals(state)) {
                    throw new RoomNotAvailableException(roomId, e);
                }
                // Eşzamanlı çakışan INSERT'ler birbirini bekleyip deadlock'a düşebilir: güvenle tekrar denenir.
                if (!DEADLOCK_DETECTED.equals(state) || attempt == MAX_ATTEMPTS) {
                    throw e;
                }
            }
        }
    }

    private static String sqlState(DataAccessException e) {
        return e.getMostSpecificCause() instanceof SQLException sql ? sql.getSQLState() : null;
    }
}
