package dev.yakup.ders12;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.sql.Array;
import java.time.OffsetDateTime;
import java.util.Collection;
import java.util.List;

/**
 * "Her müşterinin son N siparişi": LATERAL + LIMIT.
 *
 * <ul>
 *   <li>Müşteri listesi tek bir bigint[] parametresi olarak gider ({@code unnest(?)}):
 *       {@code IN (?, ?, ...)} gibi liste boyuna göre farklı SQL üretmez, pg_stat_statements'ta tek satırdır.</li>
 *   <li>Her müşteri için index'ten sadece N satır okunur. Window function (row_number() &lt;= N)
 *       ise o müşterilerin <b>bütün</b> siparişlerini okuyup sıralar.</li>
 *   <li>ORDER BY'da tie-breaker (id DESC) var; index de aynı sırada, Sort adımı çıkmaz.</li>
 * </ul>
 */
@Repository
public class LatestOrdersRepository {

    static final String LATEST_ORDERS_SQL = """
            SELECT c.customer_id, o.id, o.amount, o.created_at
            FROM unnest(?::bigint[]) AS c(customer_id)
            CROSS JOIN LATERAL (
                SELECT id, amount, created_at
                FROM orders
                WHERE customer_id = c.customer_id
                ORDER BY created_at DESC, id DESC
                LIMIT ?
            ) o
            ORDER BY c.customer_id, o.created_at DESC, o.id DESC
            """;

    private final JdbcTemplate jdbc;

    public LatestOrdersRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<LatestOrder> latestOrders(Collection<Long> customerIds, int perCustomer) {
        if (perCustomer <= 0) {
            throw new IllegalArgumentException("perCustomer > 0 olmalı");
        }
        if (customerIds.isEmpty()) {
            return List.of();
        }
        return jdbc.query(LATEST_ORDERS_SQL,
                ps -> {
                    Array ids = ps.getConnection().createArrayOf("bigint", customerIds.toArray());
                    ps.setArray(1, ids);
                    ps.setInt(2, perCustomer);
                },
                (rs, i) -> new LatestOrder(
                        rs.getLong("customer_id"),
                        rs.getLong("id"),
                        rs.getBigDecimal("amount"),
                        rs.getObject("created_at", OffsetDateTime.class)));
    }
}
