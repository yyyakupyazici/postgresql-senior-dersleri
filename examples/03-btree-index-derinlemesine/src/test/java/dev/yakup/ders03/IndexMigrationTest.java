package dev.yakup.ders03;

import org.junit.jupiter.api.Test;

import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

/** Flyway CONCURRENTLY migration'ı gerçekten geçerli (indisvalid) index'ler bıraktı mı? */
class IndexMigrationTest extends PostgresTestBase {

    @Test
    void concurrentIndexesAreValidAndHaveExpectedShape() {
        Map<String, Object> cov = jdbc.queryForMap("""
                SELECT indisvalid, indnatts, indnkeyatts, pg_get_indexdef(indexrelid) AS def
                FROM pg_index WHERE indexrelid = 'orders_customer_cov'::regclass""");
        assertThat(cov.get("indisvalid")).isEqualTo(true);   // CONCURRENTLY yarıda kalırsa false olur!
        assertThat(((Number) cov.get("indnkeyatts")).intValue()).isEqualTo(1);   // key: customer_id
        assertThat(((Number) cov.get("indnatts")).intValue()).isEqualTo(4);      // + 3 INCLUDE kolonu
        assertThat((String) cov.get("def")).contains("INCLUDE (created_at, status, amount)");

        Integer invalid = jdbc.queryForObject("""
                SELECT count(*) FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid
                WHERE c.relname = 'orders' AND NOT i.indisvalid""", Integer.class);
        assertThat(invalid).isZero();
    }
}
