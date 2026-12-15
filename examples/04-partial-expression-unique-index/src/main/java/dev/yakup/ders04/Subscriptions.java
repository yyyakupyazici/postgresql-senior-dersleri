package dev.yakup.ders04;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

@Repository
public class Subscriptions {

    /**
     * ON CONFLICT hedefi partial index olduğu için predicate'i yazmak zorundayız; predicate sabit olmalı.
     * (xmax = 0): satır INSERT edildiyse true, UPDATE edildiyse false (yaygın bir teknik, resmi API değil).
     */
    public static final String ACTIVATE_SQL = """
            INSERT INTO subscription (customer_id, plan, status)
            VALUES (?, ?, 'ACTIVE')
            ON CONFLICT (customer_id) WHERE status = 'ACTIVE'
            DO UPDATE SET plan = EXCLUDED.plan
            RETURNING (xmax = 0) AS inserted""";

    private final JdbcTemplate jdbc;

    public Subscriptions(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** @return yeni abonelik açıldıysa true, mevcut aktif abonelik güncellendiyse false */
    public boolean activate(int customerId, String plan) {
        return Boolean.TRUE.equals(jdbc.queryForObject(ACTIVATE_SQL, Boolean.class, customerId, plan));
    }
}
