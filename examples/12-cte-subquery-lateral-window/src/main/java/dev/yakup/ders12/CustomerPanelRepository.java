package dev.yakup.ders12;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.List;

/**
 * Dersteki alıştırmanın çözümü, uygulama kodunda.
 *
 * <p>Yavaş sürüm: iki kez referanslanan CTE (materialize edilir, her SubPlan onu baştan tarar),
 * SELECT listesinde iki correlated subquery, {@code NOT IN}. Bu sürüm: tek LATERAL aggregate
 * (müşteri başına bir index range scan), {@code NOT EXISTS} (Anti Join, NULL'a dayanıklı).
 *
 * <p>LEFT JOIN LATERAL değil CROSS JOIN LATERAL: aggregate her zaman tek satır döndürür
 * (sipariş yoksa count=0, last_amount=null), müşteri kaybolmaz.
 */
@Repository
public class CustomerPanelRepository {

    static final String PANEL_SQL = """
            SELECT c.id, c.name, s.cnt, s.last_amount
            FROM customers c
            CROSS JOIN LATERAL (
                SELECT count(*) AS cnt,
                       (array_agg(o.amount ORDER BY o.created_at DESC, o.id DESC))[1] AS last_amount
                FROM orders o
                WHERE o.customer_id = c.id
                  AND o.created_at > ?
            ) s
            WHERE c.segment = ?
              AND c.region = ?
              AND NOT EXISTS (SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id)
            ORDER BY s.cnt DESC, c.id
            LIMIT ?
            """;

    private final JdbcTemplate jdbc;

    public CustomerPanelRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<CustomerPanelRow> panel(String segment, String region, Instant since, int limit) {
        return jdbc.query(PANEL_SQL,
                (rs, i) -> new CustomerPanelRow(
                        rs.getLong("id"),
                        rs.getString("name"),
                        rs.getLong("cnt"),
                        rs.getBigDecimal("last_amount")),
                OffsetDateTime.ofInstant(since, ZoneOffset.UTC), segment, region, limit);
    }
}
