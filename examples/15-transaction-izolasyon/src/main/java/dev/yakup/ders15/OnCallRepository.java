package dev.yakup.ders15;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;

/** Nöbet kuralı: vardiyada en az 1 nöbetçi kalmalı. Kontrol + yazma aynı transaction'da. */
public final class OnCallRepository {

    public enum Result { OFF_DUTY, REJECTED_LAST_ON_DUTY }

    /** Bağlantının izolasyonu çağıranın sorumluluğu. RR/RC'de write skew'e açıktır! */
    public Result goOffDuty(Connection c, int shiftId, String doctor) throws SQLException {
        long onDuty;
        try (PreparedStatement ps = c.prepareStatement(
                "SELECT count(*) FROM on_call WHERE shift_id = ? AND on_duty")) {
            ps.setInt(1, shiftId);
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                onDuty = rs.getLong(1);
            }
        }
        if (onDuty < 2) {
            return Result.REJECTED_LAST_ON_DUTY;
        }
        try (PreparedStatement ps = c.prepareStatement(
                "UPDATE on_call SET on_duty = false WHERE shift_id = ? AND doctor = ?")) {
            ps.setInt(1, shiftId);
            ps.setString(2, doctor);
            ps.executeUpdate();
        }
        return Result.OFF_DUTY;
    }
}
