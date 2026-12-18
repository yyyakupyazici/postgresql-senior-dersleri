package dev.yakup.architect;

import java.sql.PreparedStatement;
import java.sql.SQLException;

/** Idempotent consumer: event kaydı ile iş etkisi aynı transaction'da. */
public final class Inbox {

    private final Tx tx;
    private final String tuketici;

    public Inbox(Tx tx, String tuketici) {
        this.tx = tx;
        this.tuketici = tuketici;
    }

    /** @return false: bu event daha önce işlenmiş, iş çalıştırılmadı. */
    public boolean isle(long eventId, Tx.Is<?> is) throws SQLException {
        return tx.calistir(con -> {
            try (PreparedStatement ps = con.prepareStatement(
                    "INSERT INTO inbox (tuketici, event_id) VALUES (?, ?) ON CONFLICT DO NOTHING")) {
                ps.setString(1, tuketici);
                ps.setLong(2, eventId);
                if (ps.executeUpdate() == 0) {
                    return false;
                }
            }
            is.calistir(con);
            return true;
        });
    }
}
