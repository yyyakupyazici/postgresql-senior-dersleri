package dev.yakup.ders04;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.List;

@Repository
public class PendingOrders {

    /**
     * 'PENDING' bilerek parametre DEĞİL, sabit. Böylece plan generic'e dönse bile
     * planner partial index'in predicate'ini ispatlayabilir.
     */
    public static final String NEXT_SQL = """
            SELECT id FROM orders
            WHERE status = 'PENDING'
            ORDER BY created_at, id
            LIMIT ?""";

    private final JdbcTemplate jdbc;

    public PendingOrders(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<Long> next(int limit) {
        return jdbc.queryForList(NEXT_SQL, Long.class, limit);
    }
}
