package dev.yakup.ders11;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;

/**
 * Materialized view'ı güvenli tazeler:
 * <ul>
 *   <li>İsim pg_matviews'ta doğrulanır ve {@code format('%I.%I')} ile quote edilir (REFRESH bind parametre almaz).</li>
 *   <li>Transaction'a bağlı advisory lock: iki pod aynı anda tazelemez, ikincisi beklemeden atlar.</li>
 *   <li>{@code SET LOCAL lock_timeout}: uzun bir okuma varken kilit kuyruğuna girip tüm okuyucuları bekletmez.</li>
 *   <li>{@code SET LOCAL statement_timeout}: takılan refresh sonsuza kadar sürmez.</li>
 *   <li>Başarılı refresh {@code matview_refresh_log}'a aynı transaction'da yazılır (tazelik alarmı için).</li>
 * </ul>
 */
@Component
public class MatviewRefresher {

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;

    public MatviewRefresher(JdbcTemplate jdbc, PlatformTransactionManager txManager) {
        this.jdbc = jdbc;
        this.tx = new TransactionTemplate(txManager);
    }

    public RefreshResult refresh(String matview, boolean concurrently, Duration lockTimeout, Duration statementTimeout) {
        RefreshResult result = tx.execute(status -> {
            String qualified = jdbc.queryForObject(
                    "SELECT format('%I.%I', schemaname, matviewname) FROM pg_matviews " +
                    "WHERE matviewname = ? AND schemaname = ANY (current_schemas(false))",
                    String.class, matview);

            Boolean locked = jdbc.queryForObject(
                    "SELECT pg_try_advisory_xact_lock(hashtextextended(?, 11))", Boolean.class, qualified);
            if (!Boolean.TRUE.equals(locked)) {
                return RefreshResult.SKIPPED_ALREADY_RUNNING;
            }

            // SET LOCAL: sadece bu transaction için, havuzdaki bağlantıya sızmaz
            jdbc.execute("SET LOCAL lock_timeout = '" + lockTimeout.toMillis() + "ms'");
            jdbc.execute("SET LOCAL statement_timeout = '" + statementTimeout.toMillis() + "ms'");

            Instant started = jdbc.queryForObject("SELECT clock_timestamp()", Timestamp.class).toInstant();
            jdbc.execute("REFRESH MATERIALIZED VIEW " + (concurrently ? "CONCURRENTLY " : "") + qualified);
            jdbc.update("INSERT INTO matview_refresh_log (matview, is_concurrent, started_at, finished_at) " +
                        "VALUES (?, ?, ?, clock_timestamp())",
                    matview, concurrently, Timestamp.from(started));
            return RefreshResult.REFRESHED;
        });
        return result;
    }
}
