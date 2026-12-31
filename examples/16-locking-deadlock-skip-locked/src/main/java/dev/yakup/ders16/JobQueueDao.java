package dev.yakup.ders16;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

/**
 * Lease'li iş kuyruğu (Spring'siz JDBC). claim kısa bir transaction'da çalışır ve commit edilir;
 * iş transaction DIŞINDA yapılır, sonunda complete çağrılır. Worker ölürse reaper işi geri verir.
 */
public final class JobQueueDao {

    public record Job(long id, String payload, int attempts) {
    }

    static final String CLAIM_SQL = """
            WITH c AS (
              SELECT id FROM jobs
              WHERE status = 'pending' AND queue = ? AND run_after <= now()
              ORDER BY run_after, id
              LIMIT ?
              FOR UPDATE SKIP LOCKED
            )
            UPDATE jobs j
            SET status = 'running', locked_by = ?, attempts = j.attempts + 1,
                lease_until = now() + make_interval(secs => ?)
            FROM c WHERE j.id = c.id
            RETURNING j.id, j.payload, j.attempts
            """;

    public List<Job> claim(Connection c, String queue, String worker, int n, Duration lease) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement(CLAIM_SQL)) {
            ps.setString(1, queue);
            ps.setInt(2, n);
            ps.setString(3, worker);
            ps.setLong(4, lease.toSeconds());
            List<Job> jobs = new ArrayList<>(n);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    jobs.add(new Job(rs.getLong(1), rs.getString(2), rs.getInt(3)));
                }
            }
            return jobs;
        }
    }

    /** Sadece işi hâlâ bu worker tutuyorsa 'done' yapar. Lease'i kaybetmiş zombi worker false alır. */
    public boolean complete(Connection c, long id, String worker) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("""
                UPDATE jobs SET status = 'done', done_at = now(), lease_until = NULL
                WHERE id = ? AND status = 'running' AND locked_by = ?""")) {
            ps.setLong(1, id);
            ps.setString(2, worker);
            return ps.executeUpdate() == 1;
        }
    }

    /** Lease'i dolmuş işleri geri kuyruğa (üstel backoff) ya da maxAttempts'te 'dead'e alır. */
    public int reap(Connection c, int maxAttempts) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("""
                WITH c AS (
                  SELECT id FROM jobs
                  WHERE status = 'running' AND lease_until < now()
                  FOR UPDATE SKIP LOCKED
                )
                UPDATE jobs j
                SET status      = CASE WHEN j.attempts >= ? THEN 'dead' ELSE 'pending' END,
                    run_after   = now() + interval '30 seconds' * power(2, j.attempts),
                    locked_by   = NULL,
                    lease_until = NULL
                FROM c WHERE j.id = c.id""")) {
            ps.setInt(1, maxAttempts);
            return ps.executeUpdate();
        }
    }
}
