package dev.yakup.ders15;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicInteger;

import static java.sql.Connection.TRANSACTION_READ_COMMITTED;
import static java.sql.Connection.TRANSACTION_REPEATABLE_READ;
import static java.sql.Connection.TRANSACTION_SERIALIZABLE;
import static org.assertj.core.api.Assertions.assertThat;

/** Gerçek eşzamanlılık: 8 thread. Sonuçlar dersteki pgbench ölçümüyle aynı yönde olmalı. */
class TxRetryTest extends PostgresTestBase {

    private static final int THREADS = 8;
    private static final int PER_THREAD = 100;

    private static long readModifyWrite(Connection c) throws SQLException {
        long v = queryLong(c, "SELECT value FROM counters WHERE name = 'stok'");
        try (PreparedStatement ps = c.prepareStatement("UPDATE counters SET value = ? WHERE name = 'stok'")) {
            ps.setLong(1, v + 1);
            ps.executeUpdate();
        }
        return v + 1;
    }

    private void hammer(TxRetry tx, int isolation) throws Exception {
        try (ExecutorService pool = Executors.newFixedThreadPool(THREADS)) {
            List<Future<?>> fs = new ArrayList<>();
            for (int t = 0; t < THREADS; t++) {
                fs.add(pool.submit(() -> {
                    for (int i = 0; i < PER_THREAD; i++) {
                        tx.run(isolation, TxRetryTest::readModifyWrite);
                    }
                    return null;
                }));
            }
            for (Future<?> f : fs) {
                f.get();
            }
        }
    }

    @Test
    void readCommitted_readModifyWrite_losesIncrementsUnderLoad() throws Exception {
        TxRetry tx = new TxRetry(DS, 1);
        hammer(tx, TRANSACTION_READ_COMMITTED);
        long value = queryLong("SELECT value FROM counters WHERE name = 'stok'");
        assertThat(value).isLessThan(THREADS * PER_THREAD);       // sessiz veri kaybı, hata yok
        assertThat(tx.retryCount()).isZero();
    }

    @Test
    void repeatableRead_withRetry_isExact() throws Exception {
        TxRetry tx = new TxRetry(DS, 1000);
        hammer(tx, TRANSACTION_REPEATABLE_READ);
        assertThat(queryLong("SELECT value FROM counters WHERE name = 'stok'")).isEqualTo(THREADS * PER_THREAD);
        assertThat(tx.retryCount()).isPositive();                 // bedel: retry'lar
    }

    @Test
    void serializableOnCall_concurrentRequests_neverLeaveShiftEmpty() throws Exception {
        TxRetry tx = new TxRetry(DS, 50);
        OnCallRepository repo = new OnCallRepository();
        AtomicInteger rejected = new AtomicInteger();
        try (ExecutorService pool = Executors.newFixedThreadPool(THREADS)) {
            List<Future<?>> fs = new ArrayList<>();
            for (int shift = 1; shift <= 200; shift++) {
                for (String doctor : List.of("alice", "bob")) {
                    int s = shift;
                    fs.add(pool.submit(() -> {
                        var r = tx.run(TRANSACTION_SERIALIZABLE, c -> repo.goOffDuty(c, s, doctor));
                        if (r == OnCallRepository.Result.REJECTED_LAST_ON_DUTY) {
                            rejected.incrementAndGet();
                        }
                        return null;
                    }));
                }
            }
            for (Future<?> f : fs) {
                f.get();
            }
        }
        assertThat(queryLong("""
                SELECT count(*) FROM (SELECT shift_id FROM on_call WHERE shift_id <= 200
                GROUP BY shift_id HAVING count(*) FILTER (WHERE on_duty) = 0) x""")).isZero();
        assertThat(rejected.get()).isEqualTo(200);               // her vardiyada tam bir istek reddedildi
    }

    @Test
    void nonRetryableErrorsAreNotRetried() {
        TxRetry tx = new TxRetry(DS, 5);
        org.assertj.core.api.Assertions.assertThatThrownBy(() -> tx.run(TRANSACTION_READ_COMMITTED,
                        c -> update(c, "UPDATE accounts SET balance = -1 WHERE id = 1")))
                .extracting(e -> ((SQLException) e).getSQLState()).isEqualTo("23514");
        assertThat(tx.retryCount()).isZero();
    }
}
