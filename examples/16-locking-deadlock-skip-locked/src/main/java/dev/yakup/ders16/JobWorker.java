package dev.yakup.ders16;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

import java.time.Duration;
import java.util.List;
import java.util.UUID;
import java.util.function.Consumer;

/**
 * Lease'li worker: (1) kısa transaction'da claim + commit, (2) iş transaction DIŞINDA, (3) complete.
 * Böylece HTTP çağrısı / PDF üretimi süresince ne satır kilidi ne açık transaction ne de Hikari bağlantısı tutulur.
 */
@Component
public class JobWorker {

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;
    private final String workerId = "worker-" + UUID.randomUUID();
    private final int batchSize;
    private final Duration lease;

    public JobWorker(JdbcTemplate jdbc, TransactionTemplate tx,
                     @Value("${ders16.worker.batch-size:10}") int batchSize,
                     @Value("${ders16.worker.lease:5m}") Duration lease) {
        this.jdbc = jdbc;
        this.tx = tx;
        this.batchSize = batchSize;
        this.lease = lease;
    }

    public record ClaimedJob(long id, String payload) {
    }

    /** @return işlenen iş sayısı */
    public int pollOnce(String queue, Consumer<ClaimedJob> handler) {
        List<ClaimedJob> jobs = tx.execute(status -> jdbc.query(JobQueueDao.CLAIM_SQL,
                (rs, i) -> new ClaimedJob(rs.getLong("id"), rs.getString("payload")),
                queue, batchSize, workerId, lease.toSeconds()));
        int done = 0;
        for (ClaimedJob job : jobs == null ? List.<ClaimedJob>of() : jobs) {
            handler.accept(job);  // transaction yok, bağlantı havuzda
            int updated = jdbc.update("""
                    UPDATE jobs SET status = 'done', done_at = now(), lease_until = NULL
                    WHERE id = ? AND status = 'running' AND locked_by = ?""", job.id(), workerId);
            done += updated;  // 0 ise lease'i kaybettik: iş başka worker'a geçti, sonucu idempotent yazmak şart
        }
        return done;
    }

    public String workerId() {
        return workerId;
    }
}
