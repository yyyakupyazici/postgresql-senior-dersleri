package dev.yakup.ders16;

import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/**
 * Spring'siz JDBC: para transferi. Bağlantının transaction'ını çağıran yönetir.
 * {@code ordered=false}: from önce, to sonra kilitlenir (ters yönde eşzamanlı iki transfer deadlock olur).
 * {@code ordered=true}: önce iki satır id sırasıyla FOR NO KEY UPDATE ile kilitlenir, döngü kurulamaz.
 */
public final class TransferDao {

    public void transfer(Connection c, long from, long to, BigDecimal amount, boolean ordered) throws SQLException {
        if (ordered) {
            try (PreparedStatement ps = c.prepareStatement(
                    "SELECT id FROM accounts WHERE id IN (?, ?) ORDER BY id FOR NO KEY UPDATE")) {
                ps.setLong(1, from);
                ps.setLong(2, to);
                ps.executeQuery().close();
            }
        }
        addBalance(c, from, amount.negate());
        addBalance(c, to, amount);
    }

    void addBalance(Connection c, long id, BigDecimal delta) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("UPDATE accounts SET balance = balance + ? WHERE id = ?")) {
            ps.setBigDecimal(1, delta);
            ps.setLong(2, id);
            if (ps.executeUpdate() != 1) {
                throw new IllegalArgumentException("hesap yok: " + id);
            }
        }
    }
}
