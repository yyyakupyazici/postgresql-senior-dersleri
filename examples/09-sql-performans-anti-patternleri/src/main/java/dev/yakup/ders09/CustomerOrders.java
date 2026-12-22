package dev.yakup.ders09;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** N+1 ve çözümü. ORM'deki lazy collection'ın JDBC karşılığı. */
@Repository
public class CustomerOrders {

    static final String BY_CUSTOMER =
            "SELECT id, customer_id, status, total, created_at FROM orders WHERE customer_id = ? ORDER BY created_at DESC, id DESC";
    /**
     * IN (?, ?, ...) yerine = ANY(?): liste uzunluğu ne olursa olsun TEK sorgu metni.
     * pg_stat_statements'ta tek satır, sunucuda tek prepared statement, 32.767 bind parametre sınırı yok.
     */
    static final String BY_CUSTOMERS =
            "SELECT id, customer_id, status, total, created_at FROM orders WHERE customer_id = ANY (?) "
                    + "ORDER BY customer_id, created_at DESC, id DESC";

    private final JdbcTemplate jdbc;

    public CustomerOrders(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** Anti-pattern: müşteri başına bir round-trip. */
    public Map<Long, List<OrderRow>> nPlusOne(List<Long> customerIds) {
        Map<Long, List<OrderRow>> result = new LinkedHashMap<>();
        for (Long id : customerIds) {
            result.put(id, jdbc.query(BY_CUSTOMER, OrderListing.MAPPER, id));
        }
        return result;
    }

    /** Tek round-trip; gruplama uygulamada. */
    public Map<Long, List<OrderRow>> batched(List<Long> customerIds) {
        Map<Long, List<OrderRow>> result = new LinkedHashMap<>();
        customerIds.forEach(id -> result.put(id, new java.util.ArrayList<>()));
        jdbc.query(BY_CUSTOMERS, rs -> {
            OrderRow row = OrderListing.MAPPER.mapRow(rs, 0);
            result.get(row.customerId()).add(row);
        }, (Object) customerIds.toArray(Long[]::new));
        result.replaceAll((k, v) -> List.copyOf(v));
        return result;
    }
}
