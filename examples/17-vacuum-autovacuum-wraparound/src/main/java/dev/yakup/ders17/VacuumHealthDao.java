package dev.yakup.ders17;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * VACUUM sağlığı için okuma sorguları. Düz JDBC: Spring'li de Spring'siz de kullanılabilir.
 */
public class VacuumHealthDao {

    /** xmin horizon'ı tutan bir şey: backend, replication slot veya prepared transaction. */
    public record HorizonHolder(String source, String who, String detail, long xidAge, Duration duration) {}

    public record TableVacuumStats(String table, long liveTuples, long deadTuples, long threshold,
                                   boolean autovacuumEnabled, long autovacuumCount) {
        /** Autovacuum eşiğine göre doluluk: 1.0 = bu naptime'da tetiklenmeli. */
        public double thresholdRatio() {
            return threshold == 0 ? 0 : (double) deadTuples / threshold;
        }
    }

    public record DatabaseXidAge(String database, long xidAge, long mxidAge) {}

    private static final String HORIZON_SQL = """
            SELECT 'backend' AS source, pid::text AS who, coalesce(application_name, '') || ' / ' || state AS detail,
                   age(backend_xmin) AS xid_age, extract(epoch FROM now() - xact_start)::bigint AS secs
            FROM pg_stat_activity
            WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid()
            UNION ALL
            SELECT 'slot', slot_name, slot_type || CASE WHEN active THEN ' (active)' ELSE ' (INACTIVE)' END,
                   greatest(age(xmin), age(catalog_xmin)), NULL
            FROM pg_replication_slots WHERE xmin IS NOT NULL OR catalog_xmin IS NOT NULL
            UNION ALL
            SELECT 'prepared_xact', gid, owner::text, age(transaction), extract(epoch FROM now() - prepared)::bigint
            FROM pg_prepared_xacts
            ORDER BY xid_age DESC NULLS LAST
            """;

    // reloptions dahil autovacuum eşiği: threshold + scale_factor * reltuples
    private static final String TABLE_STATS_SQL = """
            WITH o AS (
              SELECT c.oid, c.reltuples,
                     (SELECT split_part(x, '=', 2) FROM unnest(c.reloptions) x WHERE x LIKE 'autovacuum_vacuum_threshold=%') AS thr,
                     (SELECT split_part(x, '=', 2) FROM unnest(c.reloptions) x WHERE x LIKE 'autovacuum_vacuum_scale_factor=%') AS sf,
                     (SELECT split_part(x, '=', 2) FROM unnest(c.reloptions) x WHERE x LIKE 'autovacuum_enabled=%') AS en
              FROM pg_class c WHERE c.oid = ?::regclass
            )
            SELECT s.schemaname || '.' || s.relname, s.n_live_tup, s.n_dead_tup,
                   round(coalesce(o.thr, current_setting('autovacuum_vacuum_threshold'))::float8
                       + coalesce(o.sf, current_setting('autovacuum_vacuum_scale_factor'))::float8 * greatest(o.reltuples, 0))::bigint,
                   coalesce(o.en, 'true')::boolean, s.autovacuum_count
            FROM o JOIN pg_stat_user_tables s ON s.relid = o.oid
            """;

    private final DataSource dataSource;

    public VacuumHealthDao(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    public List<HorizonHolder> horizonHolders() {
        List<HorizonHolder> out = new ArrayList<>();
        try (Connection c = dataSource.getConnection();
             PreparedStatement ps = c.prepareStatement(HORIZON_SQL);
             ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                long secs = rs.getLong(5);
                Duration d = rs.wasNull() ? null : Duration.ofSeconds(secs);
                out.add(new HorizonHolder(rs.getString(1), rs.getString(2), rs.getString(3), rs.getLong(4), d));
            }
            return out;
        } catch (SQLException e) {
            throw new IllegalStateException("horizon sorgusu başarısız", e);
        }
    }

    public Optional<TableVacuumStats> tableStats(String qualifiedTable) {
        try (Connection c = dataSource.getConnection();
             PreparedStatement ps = c.prepareStatement(TABLE_STATS_SQL)) {
            ps.setString(1, qualifiedTable);
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return Optional.empty();
                }
                return Optional.of(new TableVacuumStats(rs.getString(1), rs.getLong(2), rs.getLong(3),
                        rs.getLong(4), rs.getBoolean(5), rs.getLong(6)));
            }
        } catch (SQLException e) {
            throw new IllegalStateException("tablo istatistiği okunamadı: " + qualifiedTable, e);
        }
    }

    public List<DatabaseXidAge> databaseXidAges() {
        List<DatabaseXidAge> out = new ArrayList<>();
        try (Connection c = dataSource.getConnection();
             PreparedStatement ps = c.prepareStatement(
                     "SELECT datname, age(datfrozenxid), mxid_age(datminmxid) FROM pg_database ORDER BY 2 DESC");
             ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                out.add(new DatabaseXidAge(rs.getString(1), rs.getLong(2), rs.getLong(3)));
            }
            return out;
        } catch (SQLException e) {
            throw new IllegalStateException("xid yaşı okunamadı", e);
        }
    }
}
