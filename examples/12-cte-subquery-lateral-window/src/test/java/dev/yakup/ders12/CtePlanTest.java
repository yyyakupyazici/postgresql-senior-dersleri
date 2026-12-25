package dev.yakup.ders12;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

/** CTE inline/materialize kuralları planda doğrulanıyor (PG12+). */
class CtePlanTest extends PostgresTestBase {

    private static final String BODY = """
            recent AS%s (SELECT * FROM orders WHERE created_at > timestamptz '2026-11-24 12:00+00')
            SELECT (SELECT count(*) FROM recent WHERE customer_id = 42),
                   (SELECT count(*) FROM recent WHERE customer_id = 43)""";

    @Test
    void tekReferansliCte_inlineEdilir() {
        String plan = plan("""
                WITH recent AS (SELECT * FROM orders WHERE created_at > timestamptz '2026-11-24 12:00+00')
                SELECT count(*) FROM recent WHERE customer_id = 42""");
        assertThat(plan).doesNotContain("CTE Scan").contains("orders_customer_created_idx");
    }

    @Test
    void ikiKezReferanslananCte_materializeEdilir_notMaterializedIleInlineOlur() {
        assertThat(plan("WITH " + BODY.formatted(""))).contains("CTE recent", "CTE Scan");
        assertThat(plan("WITH " + BODY.formatted(" NOT MATERIALIZED")))
                .doesNotContain("CTE Scan")
                .contains("orders_customer_created_idx");
    }

    @Test
    void veriDegistirenCte_ayniSnapshotuGorur() {
        // TEMP TABLE değil: JdbcTemplate her çağrıda pool'dan farklı bağlantı alabilir
        jdbc.execute("CREATE TABLE wallet (id int PRIMARY KEY, balance int)");
        try {
            jdbc.update("INSERT INTO wallet VALUES (1, 100)");
            var row = jdbc.queryForMap("""
                    WITH upd AS (UPDATE wallet SET balance = balance - 30 WHERE id = 1 RETURNING balance)
                    SELECT (SELECT balance FROM wallet WHERE id = 1) AS gorulen,
                           (SELECT balance FROM upd)                 AS yeni""");
            assertThat(row).containsEntry("gorulen", 100).containsEntry("yeni", 70);
            assertThat(jdbc.queryForObject("SELECT balance FROM wallet WHERE id = 1", Integer.class)).isEqualTo(70);
        } finally {
            jdbc.execute("DROP TABLE wallet");
        }
    }
}
