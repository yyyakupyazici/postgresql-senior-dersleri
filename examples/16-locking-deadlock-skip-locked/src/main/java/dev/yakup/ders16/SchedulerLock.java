package dev.yakup.ders16;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;

/**
 * Birden çok pod'da aynı @Scheduled job'ı tek seferde bir kez çalıştırmak için transaction-level advisory lock.
 * Kilit transaction bitince kendiliğinden bırakılır: unlock unutulamaz, PgBouncer transaction mode ile de güvenli.
 * Dikkat: iş, kilidin tutulduğu transaction'ın içinde çalışır. Uzun işlerde lease'li kuyruk daha doğrudur.
 */
public final class SchedulerLock {

    public interface Work {
        void run(Connection c) throws SQLException;
    }

    private final DataSource ds;

    public SchedulerLock(DataSource ds) {
        this.ds = ds;
    }

    /** @return işi bu çağrı çalıştırdıysa true; kilit başkasındaysa beklemeden false. */
    public boolean runExclusive(String name, Work work) throws SQLException {
        try (Connection c = ds.getConnection()) {
            boolean auto = c.getAutoCommit();
            c.setAutoCommit(false);
            try {
                boolean got;
                try (PreparedStatement ps = c.prepareStatement("SELECT pg_try_advisory_xact_lock(hashtextextended(?, 0))")) {
                    ps.setString(1, name);
                    try (ResultSet rs = ps.executeQuery()) {
                        rs.next();
                        got = rs.getBoolean(1);
                    }
                }
                if (got) {
                    work.run(c);
                }
                c.commit();
                return got;
            } catch (SQLException | RuntimeException e) {
                c.rollback();
                throw e;
            } finally {
                c.setAutoCommit(auto);
            }
        }
    }
}
