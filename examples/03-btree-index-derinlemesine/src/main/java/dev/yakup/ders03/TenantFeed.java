package dev.yakup.ders03;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.math.BigDecimal;
import java.time.OffsetDateTime;
import java.util.List;

/**
 * Kiracının sipariş akışı: keyset pagination, (tenant_id, created_at) index'ine birebir oturur.
 * Index'in kolon sırası = WHERE'deki eşitlik + ORDER BY. Sort node'u oluşmaz, LIMIT erken durur.
 */
@Repository
public class TenantFeed {

    public static final String FIRST_PAGE_SQL = """
            SELECT id, created_at, amount FROM orders
            WHERE tenant_id = ?
            ORDER BY created_at DESC, id DESC
            LIMIT ?""";

    /** (created_at, id) çifti ile devam: aynı created_at'e sahip satırlar atlanmaz/tekrarlanmaz. */
    public static final String NEXT_PAGE_SQL = """
            SELECT id, created_at, amount FROM orders
            WHERE tenant_id = ?
              AND (created_at, id) < (?, ?)
            ORDER BY created_at DESC, id DESC
            LIMIT ?""";

    public record FeedRow(long id, OffsetDateTime createdAt, BigDecimal amount) {
    }

    private final JdbcTemplate jdbc;

    public TenantFeed(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<FeedRow> firstPage(int tenantId, int size) {
        return jdbc.query(FIRST_PAGE_SQL, this::map, tenantId, size);
    }

    public List<FeedRow> nextPage(int tenantId, FeedRow last, int size) {
        return jdbc.query(NEXT_PAGE_SQL, this::map, tenantId, last.createdAt(), last.id(), size);
    }

    private FeedRow map(java.sql.ResultSet rs, int rowNum) throws java.sql.SQLException {
        return new FeedRow(rs.getLong("id"), rs.getObject("created_at", OffsetDateTime.class),
                rs.getBigDecimal("amount"));
    }
}
