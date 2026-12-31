package dev.yakup.ders16;

import java.sql.SQLException;

/** PostgreSQL SQLState'leri: cause zincirinde arar (Spring exception'ları SQLException'ı sarar). */
public final class PgErrors {
    public static final String DEADLOCK = "40P01";
    public static final String SERIALIZATION = "40001";
    public static final String LOCK_NOT_AVAILABLE = "55P03";   // NOWAIT ve lock_timeout
    public static final String QUERY_CANCELED = "57014";       // statement_timeout

    private PgErrors() {
    }

    public static String sqlState(Throwable t) {
        for (Throwable c = t; c != null; c = c.getCause()) {
            if (c instanceof SQLException e && e.getSQLState() != null) {
                return e.getSQLState();
            }
        }
        return null;
    }

    public static boolean is(Throwable t, String state) {
        return state.equals(sqlState(t));
    }

    /** Transaction'ı baştan tekrar denemek güvenli mi? (deadlock kurbanı / serialization failure) */
    public static boolean isRetryable(Throwable t) {
        String s = sqlState(t);
        return DEADLOCK.equals(s) || SERIALIZATION.equals(s);
    }
}
