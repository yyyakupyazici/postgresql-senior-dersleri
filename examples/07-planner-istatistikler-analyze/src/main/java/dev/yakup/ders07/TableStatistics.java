package dev.yakup.ders07;

import org.springframework.jdbc.core.ConnectionCallback;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.sql.SQLWarning;
import java.sql.Statement;
import java.util.List;

@Component
public class TableStatistics {

    public record StaleTable(String name, long rows, long modified) {
    }

    private final JdbcTemplate jdbc;

    public TableStatistics(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /**
     * Çağıranın transaction'ına katılır: yeni istatistik veriyle birlikte commit veya rollback olur.
     * Yetki yoksa PostgreSQL hata değil WARNING döndürüp tabloyu atlar; burada bunu hataya çeviriyoruz.
     */
    public void analyze(String table) {
        String quoted = resolve(table);
        jdbc.execute((ConnectionCallback<Void>) con -> {
            try (Statement st = con.createStatement()) {
                st.execute("ANALYZE " + quoted);
                SQLWarning warning = st.getWarnings();
                if (warning != null) {
                    throw new IllegalStateException("ANALYZE atlandı: " + warning.getMessage());
                }
            }
            return null;
        });
    }

    /** Son ANALYZE'dan beri satırlarının en az {@code ratio} kadarı (0.05 = %5) değişen tablolar. */
    public List<StaleTable> stale(double ratio, long minModified) {
        return jdbc.query("""
                SELECT s.relid::regclass::text, greatest(c.reltuples, 0)::bigint, s.n_mod_since_analyze
                FROM pg_stat_user_tables s
                JOIN pg_class c ON c.oid = s.relid
                WHERE s.n_mod_since_analyze >= ?
                  AND s.n_mod_since_analyze >= ? * greatest(c.reltuples, 0)
                ORDER BY s.n_mod_since_analyze DESC
                """, (rs, n) -> new StaleTable(rs.getString(1), rs.getLong(2), rs.getLong(3)), minModified, ratio);
    }

    /** Ad, SQL'e çağırandan geldiği gibi değil, katalogdan tırnaklanmış olarak girer. */
    private String resolve(String table) {
        List<String> names = jdbc.query("""
                SELECT format('%I.%I', n.nspname, c.relname)
                FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE c.oid = to_regclass(?) AND c.relkind IN ('r', 'p', 'm')
                """, (rs, n) -> rs.getString(1), table);
        if (names.isEmpty()) {
            throw new IllegalArgumentException("Tablo bulunamadı: " + table);
        }
        return names.get(0);
    }
}
