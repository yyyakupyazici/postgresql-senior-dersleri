package dev.yakup.ders11;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.sql.Date;
import java.time.LocalDate;
import java.util.List;

/** Dashboard okumaları ham tablodan değil matview'dan: 2M satırlık join+group by yerine birkaç sayfa. */
@Repository
public class DailySalesRepository {

    private final JdbcTemplate jdbc;

    public DailySalesRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<DailySales> since(LocalDate from) {
        return jdbc.query(
                "SELECT day, region, order_count, revenue FROM mv_daily_sales WHERE day >= ? ORDER BY day, region",
                (rs, i) -> new DailySales(rs.getDate("day").toLocalDate(), rs.getString("region"),
                        rs.getLong("order_count"), rs.getBigDecimal("revenue")),
                Date.valueOf(from));
    }
}
