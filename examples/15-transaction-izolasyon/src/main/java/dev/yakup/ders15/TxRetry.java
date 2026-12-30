package dev.yakup.ders15;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Spring'siz, düz JDBC: bir iş birimini verilen izolasyonda çalıştırır, 40001/40P01 gelirse
 * transaction'ı BAŞTAN (yeni snapshot ile) tekrar dener. Kurallar:
 * <ul>
 *   <li>Retry her zaman transaction'ın DIŞINDA olur: hata alan transaction'ın içinde tekrar denenemez.</li>
 *   <li>İş birimi yan etkisiz olmalı (HTTP çağrısı, Kafka publish yok) — tekrar çalışacak.</li>
 *   <li>Jitter'lı backoff: aynı anda çakışan istekler aynı anda tekrar çakışmasın.</li>
 * </ul>
 */
public final class TxRetry {

    @FunctionalInterface
    public interface Work<T> {
        T run(Connection c) throws SQLException;
    }

    public static final String SERIALIZATION_FAILURE = "40001";
    public static final String DEADLOCK_DETECTED = "40P01";

    private final DataSource ds;
    private final int maxAttempts;
    private final AtomicLong retries = new AtomicLong();

    public TxRetry(DataSource ds, int maxAttempts) {
        this.ds = ds;
        this.maxAttempts = maxAttempts;
    }

    public <T> T run(int isolation, Work<T> work) throws SQLException {
        for (int attempt = 1; ; attempt++) {
            try (Connection c = ds.getConnection()) {
                c.setAutoCommit(false);
                c.setTransactionIsolation(isolation);
                try {
                    T result = work.run(c);
                    c.commit();                 // SERIALIZABLE'da 40001 commit anında da gelebilir!
                    return result;
                } catch (SQLException e) {
                    rollbackQuietly(c);
                    if (!isRetryable(e) || attempt >= maxAttempts) {
                        throw e;
                    }
                    retries.incrementAndGet();
                }
            }
            backoff(attempt);
        }
    }

    public long retryCount() {
        return retries.get();
    }

    public static boolean isRetryable(Throwable t) {
        for (Throwable cur = t; cur != null; cur = cur.getCause()) {
            if (cur instanceof SQLException sql) {
                String state = sql.getSQLState();
                if (SERIALIZATION_FAILURE.equals(state) || DEADLOCK_DETECTED.equals(state)) {
                    return true;
                }
            }
        }
        return false;
    }

    private static void backoff(int attempt) {
        long maxMs = Math.min(200, 5L << Math.min(attempt, 5));   // 10, 20, 40 ... 160, 200 ms tavan
        try {
            Thread.sleep(ThreadLocalRandom.current().nextLong(1, maxMs + 1));
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
        }
    }

    private static void rollbackQuietly(Connection c) {
        try {
            c.rollback();
        } catch (SQLException ignored) {
            // bağlantı zaten kopmuş olabilir; asıl hatayı yutmayalım
        }
    }
}
