package dev.yakup.architect;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.concurrent.ThreadLocalRandom;

/**
 * Transaction sınırı ve tekrar deneme. Spring'deki karşılığı: TransactionTemplate + @Retryable.
 * Tekrar, transaction'ın DIŞINDA olmalı: hata almış bir transaction'ın içinde tekrar denenemez.
 */
public final class Tx {

    @FunctionalInterface
    public interface Is<T> {
        T calistir(Connection con) throws SQLException;
    }

    private final DataSource dataSource;

    public Tx(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    public <T> T calistir(int izolasyon, Is<T> is) throws SQLException {
        try (Connection con = dataSource.getConnection()) {
            con.setAutoCommit(false);
            con.setTransactionIsolation(izolasyon);
            try {
                T sonuc = is.calistir(con);
                con.commit();
                return sonuc;
            } catch (SQLException | RuntimeException e) {
                con.rollback();
                throw e;
            }
        }
    }

    public <T> T calistir(Is<T> is) throws SQLException {
        return calistir(Connection.TRANSACTION_READ_COMMITTED, is);
    }

    /** Sadece serialization_failure (40001) ve deadlock (40P01) tekrar denenir; iş hatası denenmez. */
    public <T> T tekrarli(int izolasyon, int enFazla, Is<T> is) throws SQLException {
        for (int deneme = 1; ; deneme++) {
            try {
                return calistir(izolasyon, is);
            } catch (SQLException e) {
                boolean gecici = "40001".equals(e.getSQLState()) || "40P01".equals(e.getSQLState());
                if (!gecici || deneme == enFazla) {
                    throw e;
                }
                try {
                    long tavan = Math.min(200, 5L << Math.min(deneme, 10));
                    Thread.sleep(ThreadLocalRandom.current().nextLong(1, tavan + 1));   // full jitter
                } catch (InterruptedException ie) {
                    Thread.currentThread().interrupt();
                    throw e;
                }
            }
        }
    }
}
