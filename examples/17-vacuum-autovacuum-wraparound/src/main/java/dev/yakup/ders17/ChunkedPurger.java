package dev.yakup.ders17;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;

/**
 * Eski satırları tek dev DELETE yerine küçük parçalarla siler. Her parça KENDİ transaction'ıdır:
 * <ul>
 *   <li>xmin horizon'ı saatlerce tutmaz (VACUUM diğer tablolarda da çalışabilir),</li>
 *   <li>satır kilitleri kısa sürer,</li>
 *   <li>WAL ve replika/CDC tarafına tek seferde dev bir transaction gitmez,</li>
 *   <li>yarıda kalırsa yapılan iş kaybolmaz (kaldığı yerden devam eder).</li>
 * </ul>
 * Tablo adı sabit (SQL injection yok). Spring'de {@link PurgeJob} çağırır.
 */
public class ChunkedPurger {

    public record Result(long deleted, int transactions) {}

    private static final String DELETE_CHUNK = """
            DELETE FROM sessions
            WHERE id IN (SELECT id FROM sessions WHERE created_at < ? ORDER BY id LIMIT ?)
            """;

    private final DataSource dataSource;
    private final int batchSize;
    private final Duration pause;

    public ChunkedPurger(DataSource dataSource, int batchSize, Duration pause) {
        if (batchSize <= 0) {
            throw new IllegalArgumentException("batchSize > 0 olmalı");
        }
        this.dataSource = dataSource;
        this.batchSize = batchSize;
        this.pause = pause;
    }

    public Result purgeSessionsOlderThan(Instant cutoff) {
        long total = 0;
        int txCount = 0;
        try (Connection c = dataSource.getConnection()) {
            c.setAutoCommit(false);
            try (PreparedStatement ps = c.prepareStatement(DELETE_CHUNK)) {
                while (true) {
                    ps.setTimestamp(1, Timestamp.from(cutoff));
                    ps.setInt(2, batchSize);
                    int n = ps.executeUpdate();
                    c.commit();                 // parça bitti: kilitler bırakıldı, horizon ilerleyebilir
                    txCount++;
                    total += n;
                    if (n < batchSize) {
                        return new Result(total, txCount);
                    }
                    sleep();
                }
            } catch (SQLException e) {
                c.rollback();
                throw e;
            } finally {
                c.setAutoCommit(true);
            }
        } catch (SQLException e) {
            throw new IllegalStateException("purge başarısız (o ana kadar silinen: " + total + ")", e);
        }
    }

    private void sleep() {
        if (pause.isZero()) {
            return;
        }
        try {
            Thread.sleep(pause);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("purge kesildi", e);
        }
    }
}
