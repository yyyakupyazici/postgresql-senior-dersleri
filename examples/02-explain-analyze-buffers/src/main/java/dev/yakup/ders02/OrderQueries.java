package dev.yakup.ders02;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.math.BigDecimal;
import java.time.OffsetDateTime;
import java.util.List;

@Repository
public class OrderQueries {

    /** Testlerde planı kontrol edilebilsin diye SQL sabit olarak dışarı açık. */
    public static final String RECENT_ORDERS_SQL = """
            SELECT id, status, amount, created_at
            FROM orders
            WHERE customer_id = ?
            ORDER BY created_at DESC
            LIMIT ?
            """;

    public static final String REVENUE_BY_COUNTRY_SQL = """
            SELECT c.country, count(*) AS order_count, sum(o.amount) AS revenue
            FROM orders o
            JOIN customers c ON c.id = o.customer_id
            WHERE o.status = ?
            GROUP BY c.country
            """;

    private final JdbcTemplate jdbc;

    public OrderQueries(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<OrderRow> recentOrders(long customerId, int limit) {
        return jdbc.query(RECENT_ORDERS_SQL, (rs, i) -> new OrderRow(
                rs.getLong("id"),
                rs.getString("status"),
                rs.getBigDecimal("amount"),
                rs.getObject("created_at", OffsetDateTime.class)), customerId, limit);
    }

    public record OrderRow(long id, String status, BigDecimal amount, OffsetDateTime createdAt) {}
}
