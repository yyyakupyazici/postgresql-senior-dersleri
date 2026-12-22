package dev.yakup.ders09;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Repository;

import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.List;

/** "Son siparişler" ekranı: OFFSET (anti-pattern) ve keyset (doğrusu) yan yana. */
@Repository
public class OrderListing {

    public record Page(List<OrderRow> rows, String nextCursor) {
        public boolean hasNext() {
            return nextCursor != null;
        }
    }

    static final String COLUMNS = "SELECT id, customer_id, status, total, created_at FROM orders ";
    static final String ORDER = " ORDER BY created_at DESC, id DESC LIMIT ?";
    /** Satır karşılaştırması: index'te tek bir aralık taraması olur. AND/OR açılımı Filter'a düşer. */
    static final String KEYSET_SQL = COLUMNS + "WHERE (created_at, id) < (?, ?)" + ORDER;
    static final String OFFSET_SQL = COLUMNS + ORDER.replace("LIMIT ?", "LIMIT ? OFFSET ?");

    static final RowMapper<OrderRow> MAPPER = (rs, i) -> new OrderRow(
            rs.getLong("id"), rs.getLong("customer_id"), rs.getString("status"),
            rs.getBigDecimal("total"), rs.getTimestamp("created_at").toInstant());

    private final JdbcTemplate jdbc;

    public OrderListing(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** cursor == null ise ilk sayfa. Bir fazla satır isteyerek "sonraki sayfa var mı" bilgisini COUNT(*) olmadan öğreniriz. */
    public Page page(String cursor, int size) {
        List<OrderRow> rows;
        if (cursor == null) {
            rows = jdbc.query(COLUMNS + ORDER, MAPPER, size + 1);
        } else {
            OrderCursor c = OrderCursor.decode(cursor);
            rows = jdbc.query(KEYSET_SQL, MAPPER, Timestamp.from(c.createdAt()), c.id(), size + 1);
        }
        if (rows.size() <= size) {
            return new Page(rows, null);
        }
        List<OrderRow> pageRows = rows.subList(0, size);
        return new Page(List.copyOf(pageRows), OrderCursor.of(pageRows.get(size - 1)).encode());
    }

    /** Anti-pattern: sayfa numarası büyüdükçe atlanan satırların hepsi okunur; araya kayıt girerse satır tekrar eder. */
    public List<OrderRow> offsetPage(int pageNo, int size) {
        return jdbc.query(OFFSET_SQL, MAPPER, size, (long) pageNo * size);
    }

    /** Bir günün siparişleri: kolonu dönüştürme (created_at::date), sabiti yarı açık aralığa çevir. */
    public long countForDay(LocalDate day, ZoneId zone) {
        DayRange r = DayRange.of(day, zone);
        return jdbc.queryForObject(
                "SELECT count(*) FROM orders WHERE created_at >= ? AND created_at < ?",
                Long.class, Timestamp.from(r.from()), Timestamp.from(r.to()));
    }
}
