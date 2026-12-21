package dev.yakup.ders08;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.List;

@Service
public class OrderReports {

    static final String REVENUE_SQL = """
            SELECT c.id, c.name, sum(o.total) AS revenue
            FROM orders o JOIN customers c ON c.id = o.customer_id
            GROUP BY c.id, c.name
            ORDER BY revenue DESC, c.id
            """;

    /** NOT IN değil NOT EXISTS: planner anti join kurabilir ve NULL tuzağı yoktur. */
    static final String UNPAID_SQL = """
            SELECT o.id FROM orders o
            WHERE NOT EXISTS (SELECT 1 FROM payments p WHERE p.order_id = o.id)
            ORDER BY o.id
            """;

    public record CustomerRevenue(long customerId, String name, BigDecimal revenue) {
    }

    private final JdbcTemplate jdbc;
    private final WorkMem workMem;

    public OrderReports(JdbcTemplate jdbc, WorkMem workMem) {
        this.jdbc = jdbc;
        this.workMem = workMem;
    }

    /** Ağır rapor: sadece bu transaction 64 MB alır, OLTP sorguları düşük varsayılanda kalır. */
    @Transactional(readOnly = true)
    public List<CustomerRevenue> revenueByCustomer() {
        workMem.raiseForCurrentTransaction(64);
        return jdbc.query(REVENUE_SQL,
                (rs, n) -> new CustomerRevenue(rs.getLong(1), rs.getString(2), rs.getBigDecimal(3)));
    }

    @Transactional(readOnly = true)
    public List<Long> unpaidOrderIds() {
        return jdbc.query(UNPAID_SQL, (rs, n) -> rs.getLong(1));
    }
}
