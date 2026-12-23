package dev.yakup.ders10;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.Collections;
import java.util.List;

/** pg_stat_statements'ta farklı "iz" bırakan sorgu kalıpları. */
@Repository
public class CustomerQueries {

    private final JdbcTemplate jdbc;

    public CustomerQueries(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** N+1: her id için bir sorgu. pg_stat_statements'ta calls = ids.size(), rows/calls = 1. */
    public List<String> namesOneByOne(List<Long> ids) {
        return ids.stream()
                .map(id -> jdbc.queryForObject("SELECT name FROM customers WHERE id = ?", String.class, id))
                .toList();
    }

    /** Tek sorgu, dizi parametresi: liste uzunluğu ne olursa olsun TEK queryid. */
    public List<String> namesBatched(List<Long> ids) {
        return jdbc.queryForList("SELECT name FROM customers WHERE id = ANY(?) ORDER BY id",
                String.class, (Object) ids.toArray(Long[]::new));   // pgjdbc Long[] -> int8[]
    }

    /** IN (?, ?, ...): her farklı liste uzunluğu ayrı bir queryid (PG 17 ve öncesi). */
    public long countOrdersInList(List<Long> orderIds) {
        String placeholders = String.join(", ", Collections.nCopies(orderIds.size(), "?"));
        return jdbc.queryForObject("SELECT count(*) FROM orders WHERE id IN (" + placeholders + ")",
                Long.class, orderIds.toArray());
    }

    public long countOrdersAny(List<Long> orderIds) {
        return jdbc.queryForObject("SELECT count(*) FROM orders WHERE id = ANY(?)",
                Long.class, (Object) orderIds.toArray(Long[]::new));
    }

    /** "Müşterinin son 10 siparişi": customer_id index'i yoksa her çağrı tabloyu tarar. */
    public List<Long> lastOrderIds(long customerId) {
        return jdbc.queryForList("""
                SELECT id FROM orders
                WHERE customer_id = ?
                ORDER BY created_at DESC
                LIMIT 10
                """, Long.class, customerId);
    }
}
