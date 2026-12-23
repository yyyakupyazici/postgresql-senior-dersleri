package dev.yakup.ders10;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.util.List;
import java.util.Map;
import java.util.stream.LongStream;

import static org.assertj.core.api.Assertions.assertThat;

class QueryStatsTest extends PostgresTestBase {

    @Autowired
    QueryStatsRepository stats;

    @Autowired
    CustomerQueries queries;

    @Autowired
    AutoExplainCapture autoExplain;

    private static List<Long> ids(long from, long count) {
        return LongStream.range(from, from + count).boxed().toList();
    }

    @Test
    void nPlusOne_snapshotFarkindaCallsOlarakGorunur() {
        List<Long> customerIds = ids(1, 50);

        Map<Long, QueryStat> before = stats.snapshot();
        queries.namesOneByOne(customerIds);
        QueryStatsDelta nPlusOne = QueryStatsDelta.between(before, stats.snapshot());

        QueryStat lookup = nPlusOne.single("SELECT name FROM customers WHERE id = $1").orElseThrow();
        assertThat(lookup.calls()).isEqualTo(50);
        assertThat(lookup.rowsPerCall()).isEqualTo(1.0);   // N+1'in imzası: çok çağrı, çağrı başına 1 satır

        before = stats.snapshot();
        List<String> names = queries.namesBatched(customerIds);
        QueryStatsDelta batched = QueryStatsDelta.between(before, stats.snapshot());

        assertThat(names).hasSize(50);
        QueryStat any = batched.single("WHERE id = ANY($1)").orElseThrow();
        assertThat(any.calls()).isEqualTo(1);
        assertThat(any.rows()).isEqualTo(50);
    }

    @Test
    void inListesi_herUzunlukAyriQueryid_anyTekQueryid() {
        Map<Long, QueryStat> before = stats.snapshot();
        for (int n = 1; n <= 10; n++) {
            assertThat(queries.countOrdersInList(ids(1000, n))).isEqualTo(n);
            assertThat(queries.countOrdersAny(ids(1000, n))).isEqualTo(n);
        }
        QueryStatsDelta delta = QueryStatsDelta.between(before, stats.snapshot());

        // PG 17 ve öncesi: IN ($1), IN ($1, $2) ... -> 10 ayrı kayıt. (PG 18 sabit listelerini tek kayda indiriyor.)
        assertThat(delta.matching("FROM orders WHERE id IN (")).hasSize(10);
        assertThat(delta.matching("FROM orders WHERE id = ANY(")).hasSize(1);
        assertThat(delta.callsOf("FROM orders WHERE id = ANY(")).isEqualTo(10);
    }

    @Test
    void eksikIndexToplamSureSiralamasindaUsteCikar_indexSonrasiSayfaSayisiDuser() {
        jdbc.execute("DROP INDEX IF EXISTS orders_customer_created_idx");
        try {
            Map<Long, QueryStat> before = stats.snapshot();
            for (long c = 1; c <= 20; c++) {
                queries.lastOrderIds(c);
            }
            for (long c = 1; c <= 200; c++) {
                queries.namesBatched(List.of(c));   // çok çağrılan ama ucuz sorgu
            }
            QueryStatsDelta withoutIndex = QueryStatsDelta.between(before, stats.snapshot());

            QueryStat top = withoutIndex.byTotalTime().getFirst();
            assertThat(top.query()).contains("WHERE customer_id = $1");
            assertThat(top.blksPerCall()).isGreaterThan(1000);   // 200.000 satırlık tablo, her çağrıda baştan sona

            jdbc.execute("CREATE INDEX orders_customer_created_idx ON orders (customer_id, created_at DESC)");

            before = stats.snapshot();
            for (long c = 1; c <= 20; c++) {
                assertThat(queries.lastOrderIds(c)).hasSize(10);
            }
            QueryStat fixed = QueryStatsDelta.between(before, stats.snapshot())
                    .single("WHERE customer_id = $1").orElseThrow();

            // queryid index eklenince değişmez: aynı satırın sayaçları
            assertThat(fixed.queryId()).isEqualTo(top.queryId());
            assertThat(fixed.blksPerCall()).isLessThan(30);
        } finally {
            jdbc.execute("DROP INDEX IF EXISTS orders_customer_created_idx");
        }
    }

    @Test
    void autoExplain_planiVeParametreyiYakalar() {
        List<String> plans = autoExplain.explain(
                "SELECT id FROM orders WHERE customer_id = ? ORDER BY created_at DESC LIMIT 10", 4711L);

        assertThat(plans).hasSize(1);
        String plan = plans.getFirst();
        assertThat(plan).contains("Seq Scan on orders", "Rows Removed by Filter", "Buffers: shared");
        assertThat(plan).contains("Query Parameters: $1 = '4711'");   // PG 16+
    }

    @Test
    void topByTotalTime_buVeritabanininSorgulariniDoner() {
        queries.lastOrderIds(42);
        List<QueryStat> top = stats.topByTotalTime(5);
        assertThat(top).isNotEmpty().hasSizeLessThanOrEqualTo(5);
        assertThat(top).isSortedAccordingTo((a, b) -> Double.compare(b.totalExecMs(), a.totalExecMs()));
    }
}
