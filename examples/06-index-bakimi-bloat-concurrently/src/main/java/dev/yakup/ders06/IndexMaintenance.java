package dev.yakup.ders06;

import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

/**
 * REINDEX INDEX CONCURRENTLY'yi güvenli çalıştırır. PgBouncer transaction modunun ARKASINDAN çağırma:
 * session ayarı ve session advisory lock kullanır, PostgreSQL'e doğrudan bağlanan bir DataSource ister.
 */
@Service
public class IndexMaintenance {

    private static final long ADVISORY_LOCK_KEY = 6_006_006L;

    private final DataSource dataSource;

    public IndexMaintenance(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    /** @return false: başka bir pod zaten bakım yapıyor. */
    public boolean rebuild(String indexName, Duration maxDuration) {
        if (TransactionSynchronizationManager.isActualTransactionActive()) {
            throw new IllegalStateException("REINDEX CONCURRENTLY @Transactional içinden çağrılamaz");
        }
        try (Connection con = dataSource.getConnection()) {
            con.setAutoCommit(true);
            if (!tryLock(con)) {
                return false;
            }
            try {
                reindex(con, indexName, maxDuration);
                return true;
            } finally {
                execute(con, "RESET statement_timeout");
                execute(con, "RESET lock_timeout");
                execute(con, "SELECT pg_advisory_unlock(" + ADVISORY_LOCK_KEY + ")");
            }
        } catch (SQLException e) {
            throw new IllegalStateException("REINDEX başarısız: " + indexName, e);
        }
    }

    private void reindex(Connection con, String indexName, Duration maxDuration) throws SQLException {
        String quoted = resolve(con, indexName);
        execute(con, "SET lock_timeout = 0");      // CONCURRENTLY'nin beklemesi de lock bekleyişidir
        execute(con, "SET statement_timeout = " + maxDuration.toMillis());
        try {
            execute(con, "REINDEX INDEX CONCURRENTLY " + quoted);
        } catch (SQLException failure) {
            try {
                for (String leftover : leftovers(con, indexName)) {
                    execute(con, "DROP INDEX CONCURRENTLY IF EXISTS " + leftover);
                }
            } catch (SQLException cleanup) {
                failure.addSuppressed(cleanup);
            }
            throw failure;
        }
    }

    /** Ad, SQL'e kullanıcıdan geldiği gibi değil, katalogdan tırnaklanmış olarak girer. */
    private String resolve(Connection con, String indexName) throws SQLException {
        List<String> names = strings(con, """
                SELECT format('%I.%I', n.nspname, c.relname)
                FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE c.oid = to_regclass(?) AND c.relkind = 'i'
                """, indexName);
        if (names.isEmpty()) {
            throw new IllegalArgumentException("Index bulunamadı: " + indexName);
        }
        return names.getFirst();
    }

    /** Aynı tablodaki yarım kalmış kopyalar. _ccold'a dokunmaz: o durumda REINDEX asıl işi bitirmiştir, insan baksın. */
    private List<String> leftovers(Connection con, String indexName) throws SQLException {
        return strings(con, """
                SELECT format('%I.%I', n.nspname, c.relname)
                FROM pg_index i
                JOIN pg_class c ON c.oid = i.indexrelid
                JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE i.indrelid = (SELECT indrelid FROM pg_index WHERE indexrelid = to_regclass(?))
                  AND NOT i.indisvalid AND c.relname ~ '_ccnew[0-9]*$'
                """, indexName);
    }

    private static boolean tryLock(Connection con) throws SQLException {
        try (Statement st = con.createStatement();
             ResultSet rs = st.executeQuery("SELECT pg_try_advisory_lock(" + ADVISORY_LOCK_KEY + ")")) {
            rs.next();
            return rs.getBoolean(1);
        }
    }

    private static List<String> strings(Connection con, String sql, String param) throws SQLException {
        try (PreparedStatement ps = con.prepareStatement(sql)) {
            ps.setString(1, param);
            try (ResultSet rs = ps.executeQuery()) {
                List<String> out = new ArrayList<>();
                while (rs.next()) {
                    out.add(rs.getString(1));
                }
                return out;
            }
        }
    }

    private static void execute(Connection con, String sql) throws SQLException {
        try (Statement st = con.createStatement()) {
            st.execute(sql);
        }
    }
}
