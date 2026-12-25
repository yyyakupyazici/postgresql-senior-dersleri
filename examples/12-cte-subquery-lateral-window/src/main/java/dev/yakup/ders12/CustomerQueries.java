package dev.yakup.ders12;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.List;

@Repository
public class CustomerQueries {

    /**
     * Belirli bir tarihten beri siparişi olmayan, kara listede de olmayan müşteriler.
     * İkisi de NOT EXISTS: Anti Join olur ve blocked_customers'ta NULL olsa bile doğru çalışır.
     * NOT IN yazsaydık tek bir NULL bütün sonucu boşaltırdı.
     */
    static final String INACTIVE_SQL = """
            SELECT c.id
            FROM customers c
            WHERE NOT EXISTS (SELECT 1 FROM orders o
                              WHERE o.customer_id = c.id AND o.created_at > ?)
              AND NOT EXISTS (SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id)
            ORDER BY c.id
            """;

    /**
     * Bölge başına ciroya göre ilk N müşteri. rank() &lt;= N, PG15+ planda "Run Condition" olur:
     * WindowAgg her partition'da N'i geçince o partition için satır üretmeyi bırakır.
     * Önce GROUP BY ile müşteri başına tek satıra indiriyoruz; window o küçük kümede çalışıyor.
     */
    static final String TOP_PER_REGION_SQL = """
            SELECT region, customer_id, revenue, rnk
            FROM (
                SELECT c.region, o.customer_id, sum(o.amount) AS revenue,
                       rank() OVER (PARTITION BY c.region ORDER BY sum(o.amount) DESC) AS rnk
                FROM orders o
                JOIN customers c ON c.id = o.customer_id
                WHERE o.created_at > ?
                GROUP BY c.region, o.customer_id
            ) t
            WHERE rnk <= ?
            ORDER BY region, rnk, customer_id
            """;

    private final JdbcTemplate jdbc;

    public CustomerQueries(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<Long> inactiveSince(Instant since) {
        return jdbc.queryForList(INACTIVE_SQL, Long.class, OffsetDateTime.ofInstant(since, ZoneOffset.UTC));
    }

    public List<RegionRanking> topCustomersPerRegion(Instant since, int topN) {
        return jdbc.query(TOP_PER_REGION_SQL,
                (rs, i) -> new RegionRanking(
                        rs.getString("region"),
                        rs.getLong("customer_id"),
                        rs.getBigDecimal("revenue"),
                        rs.getInt("rnk")),
                OffsetDateTime.ofInstant(since, ZoneOffset.UTC), topN);
    }
}
