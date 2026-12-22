package dev.yakup.ders09;

import org.springframework.jdbc.core.namedparam.MapSqlParameterSource;
import org.springframework.jdbc.core.namedparam.NamedParameterJdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.ArrayList;
import java.util.List;

/**
 * Opsiyonel filtreler. "(:status IS NULL OR status = :status)" tek sorguda her kombinasyonu taşır,
 * ama generic planda hiçbir index'i kullanamaz. Doğrusu: sadece dolu filtreler için koşul üretmek.
 * (Spring Data JPA'da karşılığı Specification / Criteria API; jOOQ'da DSL.noCondition().)
 */
@Repository
public class OrderSearch {

    public record Filter(String status, Long customerId) {
    }

    /** Anti-pattern, karşılaştırma ve test için burada. */
    static final String CATCH_ALL_SQL = OrderListing.COLUMNS
            + "WHERE (CAST(:status AS text) IS NULL OR status = :status) "
            + "AND (CAST(:customerId AS bigint) IS NULL OR customer_id = :customerId) "
            + "ORDER BY created_at DESC, id DESC LIMIT :limit";

    private final NamedParameterJdbcTemplate jdbc;

    public OrderSearch(NamedParameterJdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<OrderRow> search(Filter filter, int limit) {
        MapSqlParameterSource params = new MapSqlParameterSource("limit", limit);
        return jdbc.query(sqlFor(filter, params), params, OrderListing.MAPPER);
    }

    public List<OrderRow> searchCatchAll(Filter filter, int limit) {
        MapSqlParameterSource params = new MapSqlParameterSource("limit", limit)
                .addValue("status", filter.status())
                .addValue("customerId", filter.customerId());
        return jdbc.query(CATCH_ALL_SQL, params, OrderListing.MAPPER);
    }

    /** Kombinasyon sayısı sınırlı (2 filtre = 4 metin), her biri kendi planını alır. Değerler yine bind parametre. */
    static String sqlFor(Filter filter, MapSqlParameterSource params) {
        List<String> where = new ArrayList<>();
        if (filter.status() != null) {
            where.add("status = :status");
            params.addValue("status", filter.status());
        }
        if (filter.customerId() != null) {
            where.add("customer_id = :customerId");
            params.addValue("customerId", filter.customerId());
        }
        String clause = where.isEmpty() ? "" : "WHERE " + String.join(" AND ", where) + " ";
        return OrderListing.COLUMNS + clause + "ORDER BY created_at DESC, id DESC LIMIT :limit";
    }
}
